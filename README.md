# nix-mac-app-identity

macOS applications and daemons built by Nix lack a stable code signing
identity. Every rebuild produces a different binary hash or store path, causing
macOS to revoke granted permissions (Accessibility, Input Monitoring, etc.).

This project gives those programs an identity that does not change, signed with
a key only you hold, so permissions survive rebuilds and no other code can
claim them.

## The Problem

macOS records TCC permission grants against an application's code signing
requirement. Nix breaks this in two ways:

- **GUI Applications (`.app`)**: Applications built or patched by nixpkgs are
  ad-hoc signed. Without a Developer ID certificate to name a team, macOS binds
  the grant to the binary's code directory hash (`cdhash`):

  ```
  Microphone  com.pais.handy  bundle id  allowed  cdhash H"493fd2e49bb233214468453036785ce8c79d14b9"
  ```

  Any rebuild changes that hash, invalidating the grant.

- **Bare Executables (daemons, CLI tools)**: Executables outside a bundle lack
  a bundle identifier, so macOS tracks them by absolute path. In Nix, that path
  lives in `/nix/store/...` and moves on every rebuild. Additionally,
  `makeWrapper` scripts make `bash` the responsible process, breaking grants
  whenever nixpkgs updates `bash`.

A requirement that names only the bundle identifier would survive rebuilds, but
any local process can ad-hoc sign its own bundle under that identifier and
inherit the grant. The requirement has to name something only you can produce:
a signature by your own key.

## Usage

Add the input to your `flake.nix`:

```nix
inputs.nix-mac-app-identity.url = "github:falkaer/nix-mac-app-identity";
```

### The signing key

Everything is signed with one key, read during activation from a file you
provision, e.g. with sops-nix. The file is a PEM holding the private key and a
self-signed certificate for it with the code signing extended key usage, for
example made with:

```console
$ openssl req -x509 -newkey rsa:2048 -nodes -days 36500 \
    -subj "/CN=nix-mac-app-identity" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout key.pem -out cert.pem
$ cat key.pem cert.pem
```

The key never enters the Nix store: a build can be submitted by any local user
and could read it there.

### Modules

The signing happens in the nix-darwin activation, so the nix-darwin module is
required. The home-manager module exposes the same helpers to home-manager
configurations managed by nix-darwin.

```nix
# nix-darwin
{ config, ... }:
{
  imports = [ inputs.nix-mac-app-identity.darwinModules.default ];
  system.appIdentity.keyFile = config.sops.secrets."app-identity".path;
}

# home-manager
{
  imports = [ inputs.nix-mac-app-identity.homeManagerModules.default ];
}
```

The signing step runs at `system.activationScripts.postActivation` order 1600,
after sops-nix has installed its secrets (1500), both on a switch and on the
first activation.

### Applications

`config.lib.appIdentity.app` takes a package and returns it with its `.app`
bundles given a stable identity. Use it wherever the package would go:

```nix
{ config, lib, pkgs, ... }:
{
  programs.kitty.package = config.lib.appIdentity.app pkgs.kitty;

  home.packages = [ (config.lib.appIdentity.app pkgs.handy) ];

  launchd.agents.itsycal.config.Program =
    lib.getExe (config.lib.appIdentity.app pkgs.itsycal);
}
```

Use it _instead of_ the plain package: a second, unsigned copy would give macOS
two bundles with one identifier to choose between.

The returned package's `bin/` points into the signed install, and it carries no
`.app`. Each bundle is copied to `/Applications/Nix Signed Apps/<App>.app`,
where Spotlight and the Dock find it at a path that does not change between
versions. For a bundle without a program in `bin/`, the returned package's
`installPath` leads to the signed install:

```nix
"${(config.lib.appIdentity.app pkgs.itsycal).installPath}/Applications/Itsycal.app/Contents/MacOS/Itsycal"
```

`app` fails the build on a package it cannot give a stable identity: one whose
`Contents/MacOS` holds something other than a Mach-O, and one that carries no
`.app` at all. To install such a package as it is, pass an attribute set
instead:

```nix
config.lib.appIdentity.app {
  package = pkgs.firefox;
  allowUnsupported = true;
}
```

The build then warns and leaves the bundle unsigned, rather than silently
producing a package whose permissions will not survive a rebuild.

### Bare Executables

`config.lib.appIdentity.program` takes a name and an executable, and returns a
path that runs a signed copy of it at the fixed path
`/usr/local/libexec/app-identity/<name>`. macOS records a permission granted to
a bare executable against that path.

```nix
{ config, lib, pkgs, ... }:
{
  launchd.user.agents.kanata.serviceConfig.ProgramArguments = [
    "/usr/bin/sudo"
    (config.lib.appIdentity.program "kanata" (lib.getExe pkgs.kanata))
    "--cfg"
    "${./keyboard.kbd}"
  ];

  nix.package = pkgs.symlinkJoin {
    inherit (pkgs.lix) pname version;
    paths = map (output: pkgs.lix.${output}) pkgs.lix.meta.outputsToInstall;
    postBuild = ''
      for program in $out/bin/*; do
        ln -sf ${config.lib.appIdentity.program "nix" (lib.getExe pkgs.lix)} "$program"
      done
    '';
  };
}
```

The name is the signing identifier and names the file, so two different
executables cannot share one: a configuration that tries fails to build.

Until a signed copy exists, the fixed path holds an unsigned copy, so whatever
runs the program during the first activation, before the key is provisioned
(the nix daemon, above), finds it. No permission can have been granted to a
path that did not exist.

### Declaring Permissions

Both helpers take the permissions a program needs, as TCC service names with or
without the `kTCCService` prefix (`SystemPolicyAllFiles` is Full Disk Access,
`ListenEvent` is Input Monitoring):

```nix
programs.kitty.package = config.lib.appIdentity.app {
  package = pkgs.kitty;
  permissions = [ "SystemPolicyAllFiles" ];
};

config.lib.appIdentity.program "kanata" {
  source = lib.getExe pkgs.kanata;
  permissions = [ "Accessibility" "ListenEvent" ];
}
```

After signing, the activation looks each one up in the system's and the
primary user's TCC databases, and warns about every one the signed copy does
not have, with what to grant it to:

```
warning: app-identity: kitty.app does not have SystemPolicyAllFiles; grant it to /Applications/Nix Signed Apps/kitty.app
```

A grant counts only when it was made under a requirement the signed copy
satisfies, so one made before switching to this identity, or before replacing
the key, is reported missing. Reading the databases needs Full Disk Access for
the process running the switch; without it, the activation says the declared
permissions are unchecked.

Both the system's and the user's database are asked, and a grant in either
counts: which one holds a service has moved between releases. The per-user
database is in `~/Library` up to macOS 26; macOS 27 moved it into a protected
system container, reported to be readable only from Recovery. There,
Accessibility, Input Monitoring, Screen Recording, Full Disk Access and
Developer Tools are still decided by the system database, and any other
service not granted in it is reported unchecked.

Nothing is said when nothing declares a permission,
and the check never fails the activation. Permissions granted through an MDM
profile are not stored in these databases, so they are reported missing.

### Wrapping an Executable in a Bundle

`config.lib.appIdentity.mkAppBundle` wraps an executable in a minimal `.app`,
for a program that should be identified by a bundle identifier rather than by
its path:

```nix
config.lib.appIdentity.app (config.lib.appIdentity.mkAppBundle {
  package = pkgs.skhd;
  identifier = "com.koekeishiya.skhd";
})
```

`name`, `version`, and `mainProgram` default to the package's metadata; pass
any explicitly to override. For an unmanaged binary, pass `executable` and
`name` instead of `package`. Bundled applications are hidden from the Dock.
Pass `showInDock = true` for one that belongs there.

## How It Works

### Finding What to Sign

Using `app` or `program` is what registers it: each returns a store path
carrying `nix-support/app-identity.json`. At build time, the nix-darwin module
indexes the closure of everything the system makes live (the system profile,
`/etc`, the launchd plists, the applications, and every home-manager
generation) for those markers, and records for every launchd job which of them
its plist depends on, however indirectly. The nix daemon's plist names
`nix.package`, which links to `program "nix"`, so the daemon is found to depend
on it.

### Activation

1. Before anything else, every program whose fixed path does not exist gets an
   unsigned copy there.
2. After the key is provisioned, every package used through `app` is copied to
   `/usr/local/app-identity/<hash>-<name>`, references to its store path are
   rewritten to that path, and its bundles are signed. Every program is signed
   to its fixed path. Both are checked with `codesign --verify -R`.
3. Each bundle is copied to `/Applications/Nix Signed Apps`.
4. Every declared permission is checked, as described above.
5. A launchd job that depends on anything installed or signed anew is
   restarted if it is running. A stopped one is started only when an app it
   depends on was installed for the first time: its plist was loaded before the
   install existed, so it failed to start. A job that ran and finished, such as
   a one-shot at boot, is left alone.

Anything already installed from the same package with the same certificate is
skipped, so a switch that changes nothing signs nothing and restarts nothing. A
new key re-signs everything. An install is removed once the package it came
from has been garbage collected, so a process of an older generation can keep
running from it until then.

### Designated Requirements

Everything is signed under a designated requirement naming the identifier and
your certificate:

```
designated => identifier "com.pais.handy" and certificate leaf = H"<sha1>"
```

No code signed with any other key satisfies it, and rebuilds keep satisfying
it.

Every Mach-O under `Contents/MacOS` is signed under that same requirement, not
just the bundle's main executable. A `makeBinaryWrapper` stub execs a hidden
sibling (`.handy-wrapped`), and the kernel holds _that_ process, so a helper
left with its own file-name identifier would lose the grant on every rebuild.
Nested bundles (`.plugin`, `.framework`) keep the identifier of their own
`Info.plist`.

### Vendor Signatures

Bundles carrying an authentic Apple Developer ID signature are passed through
untouched; their requirement already names a stable Team ID.

### Path Rewriting & Deduplication

- The install path has exactly the length of the package's store path: the
  hash in `<hash>-<name>` fills what `/usr/local/app-identity` leaves. References
  to the store path are rewritten to it in place: in wrapper scripts and other
  text files, and in Mach-O binaries inside the bundle, which the signer
  rebuilds afterwards. A stub execs the signed sibling in the install, not the
  unsigned one in the store.
- Binaries outside the bundle pointing back to the store path abort the build,
  because they could execute into unsigned code and nothing re-signs them after
  a rewrite. So do Mach-Os sitting where a signer seals without signing
  (`Info.plist`, `PkgInfo`, `_MASReceipt`, `_CodeSignature`), where a rewrite
  would leave a signature the bytes no longer match. Binary files that are not
  Mach-O (archives, databases, compiled resources) are left as they are.
- Duplicate binaries in `bin/` matching `Contents/MacOS/` become relative links
  into the bundle, preventing them from carrying separate identities.

### Bundle Inspection (`mkAppBundle`)

`mkAppBundle` verifies the target is a Mach-O binary, sees through
`makeWrapper` scripts (failing if environment variables cannot be preserved in
a bundle), and rejects binaries loading libraries via `@executable_path` or
`@loader_path`.

## Diagnostics

```console
# Watch real-time TCC decisions from the unified log (no Full Disk Access needed)
$ nix run github:falkaer/nix-mac-app-identity#tcc-watch -- --last 5m handy
2026-09-18 10:08:22.202832  [457.621] accessor identifier=handy
                                    binary=/usr/local/app-identity/...-handy-0.9.6/Applications/Handy.app/Contents/MacOS/handy
2026-09-18 10:08:22.206933  [457.621] subject  com.pais.handy

# Dump stored TCC grants and requirements (requires Full Disk Access)
$ nix run github:falkaer/nix-mac-app-identity#tcc-dump -- handy
Microphone  com.pais.handy  bundle id  allowed  identifier "com.pais.handy" and certificate leaf = H"..."
```

## Limitations

- Bundles containing shell wrapper scripts in `Contents/MacOS` (e.g., Firefox),
  unpacked extended attributes as files (`:com.apple.provenance`), or
  restricted entitlements cannot be sealed; a `makeBinaryWrapper` stub is a
  Mach-O and is supported. Pass `allowUnsupported = true` to bypass unsupported
  bundles with a warning where possible.
- A permission granted to an application reaches everything that application
  runs, however it is signed.
- An application whose main executable execs a sibling runs from the install,
  whose path changes with every version: a Dock item kept from the running
  application points at the old one after an update. One dragged from
  `/Applications/Nix Signed Apps` does not.
- A use of `app` or `program` that only the activation script names is not
  found: the activation script cannot be part of the closure it is built from.
- Switching an application to this identity, or replacing the key, changes its
  code requirement, requiring permissions to be granted once more.

## Development

```console
$ nix fmt
$ nix flake check
```

## License

Apache-2.0
