# Changelog

User-affecting changes only: flake outputs, module options, helper function arguments, runtime behavior, and supported bundle structures. Internal implementation details, refactors, and test fixtures stay in `git log`; this file is where a user learns what moved between builds.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning follows CalVer (`YYYY.MM.DD`): each tagged release owns a dated section, and changes that have landed on `main` since the last tag accrue under Unreleased.

## [Unreleased]

### Changed

- **Signing key**: everything is now signed with a key you provision, set with `system.appIdentity.keyFile` (e.g. a sops-nix secret), under the designated requirement `identifier "<id>" and certificate leaf = H"<sha1>"`, instead of ad-hoc under `identifier "<id>"`, which any local process could satisfy. The key is read during activation, at `system.activationScripts.postActivation` order 1600, after sops-nix has installed its secrets, and never enters the store. Permissions have to be granted once more after switching.
- **Install location**: signed packages are installed outside the store, at `/usr/local/app-identity/<hash>-<name>`, a path of the same length as the store path so references can be rewritten in place. Each bundle is copied to `/Applications/Nix Signed Apps`, where Spotlight and the Dock find it at a path that does not change between versions.
- **nix-darwin module required**: the signing happens in the nix-darwin activation. The home-manager module only works within a nix-darwin configuration that imports the nix-darwin module, and asserts that it does.
- **`mkAppBundle`** returns the unsigned bundle; pass it to `lib.appIdentity.app`.
- **Output name length**: the 207-character limit on a package's store name is gone.

### Added

- **`lib.appIdentity.app`**: returns a package with its `.app` bundles given a stable identity, to use wherever the package would go. Its `bin/` points into the signed install, and its `installPath` leads there.
- **`lib.appIdentity.program`**: signs a bare executable to the fixed path `/usr/local/libexec/app-identity/<name>` and returns a path that runs it. Until the first signed copy exists, the path holds an unsigned copy, so whatever runs the program during the first activation finds it.
- **Declared permissions**: `app { package; permissions = [ ... ]; }` and `program name { source; permissions = [ ... ]; }` take TCC service names. After signing, the activation warns about every declared permission the signed copy does not have in the TCC databases, naming the bundle or path to grant it to, and says when it cannot read them. It never fails the activation.
- **Discovery through the closure**: using `app` or `program` anywhere in the system or its home-manager generations is what registers it. Every launchd job depending on one, however indirectly, is found the same way: a running one is restarted when what it runs changes, and a stopped one is started when an app it depends on is installed for the first time.

### Removed

- **`stabilizeApp`** and the `system.appIdentity.apps` and `targets.darwin.appIdentity.apps` options: use `lib.appIdentity.app` where the package is used.
- **The overlay's `stabilizeApp`**: the overlay provides `mkAppBundle` only.

## [2026.09.22]

### Added

- **`config.lib.appIdentity`**: the home-manager and nix-darwin modules now expose `stabilizeApp` and `mkAppBundle` as `config.lib.appIdentity`, so a module that owns a package option (e.g. `programs.kitty.package`) or a launchd agent can stabilize without calling `pkgs.callPackage inputs.nix-mac-app-identity { }` itself. Both routes build the same derivation. ([b06b60b](https://git.natsukium.com/natsukium/nix-mac-app-identity/commit/b06b60b4877d188290841d81fb369a3c236ceacf))

### Fixed

- **Wrapped executables (`makeBinaryWrapper`)**: applications wrapped with `makeBinaryWrapper` (such as `pkgs.flameshot` and `pkgs.kitty`) now retain their TCC permissions across rebuilds. Previously, `Contents/MacOS/<app>` was an entrypoint stub that executed an inner `.app-wrapped` binary pointing to the original Nix store path, leaving the actual running executable unsigned and tied to a volatile store path. All Mach-O binaries under `Contents/MacOS` are now signed with the bundle's designated requirement (`identifier "<bundle-id>"`). ([598399b](https://git.natsukium.com/natsukium/nix-mac-app-identity/commit/598399b6f0a70846dbf5ad0e0ef4701819019f79))
- **Internal store path references**: references to the source derivation's store path in bundle wrapper scripts, text files, and Mach-O binaries are rewritten to the stabilized output path before signing. This prevents stabilized binaries and wrappers from executing or referencing code in the original unstabilized store path. ([598399b](https://git.natsukium.com/natsukium/nix-mac-app-identity/commit/598399b6f0a70846dbf5ad0e0ef4701819019f79))
- **Duplicate binaries in `bin/`**: when a package provides a binary in `bin/` that duplicates one in `Contents/MacOS/`, it is replaced with a relative symlink into the bundle rather than remaining an independent copy, ensuring both share the bundle's stable identity. ([598399b](https://git.natsukium.com/natsukium/nix-mac-app-identity/commit/598399b6f0a70846dbf5ad0e0ef4701819019f79))

### Changed

- **Derivation output naming**: stabilized derivations now preserve the source package's store name (keeping paths equal in length for in-place Mach-O rewriting), with `pname` set to `<name>-stable-identity`. Standalone bundles generated by `mkAppBundle` are named `<App>.app`. ([598399b](https://git.natsukium.com/natsukium/nix-mac-app-identity/commit/598399b6f0a70846dbf5ad0e0ef4701819019f79))
- **Bundle validation**: bundles containing directory symlinks inside `Contents/MacOS`, symlinks into nested bundles, or filenames containing `:` or `@` are rejected at build time. Nested bundles (`.plugin`, `.framework`) retain their own bundle identifiers. ([598399b](https://git.natsukium.com/natsukium/nix-mac-app-identity/commit/598399b6f0a70846dbf5ad0e0ef4701819019f79))

## [2026.09.19]

### Added

- **`stabilizeApp`**: helper to stabilize macOS GUI applications (`.app`) built by Nix. Re-signs ad-hoc application bundles under a designated code requirement (`identifier "<bundle-id>"`) so macOS TCC permission grants (Accessibility, Input Monitoring, Microphone, etc.) persist across Nix rebuilds instead of invalidating on `cdhash` changes.
- **Vendor signature pass-through**: applications carrying an authentic Apple Developer ID signature are detected and passed through untouched, preserving their existing Team ID requirements.
- **`allowUnsupported` option**: passing `{ package = pkgs.foo; allowUnsupported = true; }` to `stabilizeApp` allows unsupported bundles (such as those containing shell scripts in `Contents/MacOS`) to emit a build warning and pass through untouched rather than failing the build.
- **`mkAppBundle`**: helper to wrap bare executables (daemons and CLI utilities) into a minimal `.app` bundle. Grants them a bundle identifier and Mach-O structure recognized by macOS TCC, while providing a CLI symlink under `$out/bin/<mainProgram>`. Applications are hidden from the Dock by default, with `showInDock = true` available for GUI applications.
- **Nix modules**:
  - `homeManagerModules.default`: Home Manager module (`targets.darwin.appIdentity.apps`) to automatically stabilize applications before copying or linking them to `/Applications`.
  - `darwinModules.default`: nix-darwin module (`system.appIdentity.apps`) for system-wide application stabilization.
- **Diagnostics (`flake apps`)**:
  - `tcc-watch`: live monitor that streams TCC decision events from the macOS unified log (`com.apple.TCC`) without requiring Full Disk Access.
  - `tcc-dump`: inspection tool to dump stored TCC grants and decode raw code requirement blobs into text (requires Full Disk Access).

[unreleased]: https://git.natsukium.com/natsukium/nix-mac-app-identity/compare/2026.09.22...HEAD
[2026.09.22]: https://git.natsukium.com/natsukium/nix-mac-app-identity/compare/2026.09.19...2026.09.22
[2026.09.19]: https://git.natsukium.com/natsukium/nix-mac-app-identity/releases/tag/2026.09.19
