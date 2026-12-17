{
  lib,
  jq,
  libplist,
  libxml2,
  perl,
  rcodesign,
  rsync,
  runCommand,
  installRoot,
  permissionsOf,
}:

arg:

let
  args = if lib.isDerivation arg then { package = arg; } else arg;
  inherit (args) package;
  allowUnsupported = args.allowUnsupported or false;
  # Checked during activation, which warns about any its bundles lack.
  permissions = permissionsOf (args.permissions or [ ]);

  source = package.outPath;
  # /nix/store/<32-character hash>-
  storePrefixLength = lib.stringLength builtins.storeDir + 34;
  sourceName = builtins.substring storePrefixLength (-1) source;
  # The install path is <installRoot>/<hash>-<name>: the hash fills whatever
  # the root leaves of the store prefix, so the two paths have the same length
  # and every reference to the store path can be rewritten in place.
  hashLength = storePrefixLength - lib.stringLength installRoot - 2;

  manifest =
    runCommand "app-identity-manifest"
      {
        allowUnsupported = lib.optionalString allowUnsupported "1";
        nativeBuildInputs = [
          jq
          libplist.bin
          libxml2.bin
          perl
          rcodesign
          rsync
        ];
      }
      ''
        mkdir $out
        bash ${../scripts}/analyze.sh ${package} "$PWD/work" $out/manifest.json
      '';

  # Taken from the manifest's own store path, so a change to the package or to
  # how it is analyzed installs to a new path, while a process started from the
  # previous one keeps running from it.
  path = "${installRoot}/${
    builtins.substring (lib.stringLength builtins.storeDir + 1) hashLength manifest.outPath
  }-${sourceName}";

  # What gets installed into a profile: the executables in bin/ point into the
  # signed install, so running one from PATH runs the signed copy. The .app
  # bundles are left out; the installed copies are what Spotlight and the Dock
  # are given. nix-support/app-identity.json is how the nix-darwin module finds
  # it in a system's closure, wherever it is used.
  stabilizedPackage =
    runCommand "${lib.getName package}-stable-identity"
      {
        pname = "${lib.getName package}-stable-identity";
        version = lib.getVersion package;
        meta = builtins.removeAttrs (package.meta or { }) [ "outputsToInstall" ];
        passthru = (package.passthru or { }) // {
          unstabilized = package;
        };
        identity = builtins.toJSON {
          app = {
            manifest = "${manifest}";
            dest = path;
            inherit permissions;
          };
        };
      }
      ''
        mkdir -p $out/nix-support $out/share/app-identity
        for entry in ${package}/*; do
          base=$(basename "$entry")
          case $base in
          Applications | nix-support) ;;
          bin)
            mkdir $out/bin
            for program in "$entry"/*; do
              ln -s ${lib.escapeShellArg path}/bin/"$(basename "$program")" $out/bin/
            done
            ;;
          share)
            for shared in "$entry"/*; do
              ln -s "$shared" "$out/share/$(basename "$shared")"
            done
            ;;
          *) ln -s "$entry" "$out/$base" ;;
          esac
        done
        ln -s ${lib.escapeShellArg path} $out/share/app-identity/${lib.escapeShellArg sourceName}
        printf '%s' "$identity" > $out/nix-support/app-identity.json
      '';

  # Through the store rather than the bare path, so whatever names it keeps the
  # package alive and is found to depend on it.
  stabilized = stabilizedPackage // {
    installPath = "${stabilizedPackage}/share/app-identity/${sourceName}";
  };
in
assert lib.assertMsg (hashLength >= 12)
  "app-identity: the install root ${installRoot} leaves only ${toString hashLength} characters for the hash";
assert lib.assertMsg (
  lib.stringLength path == lib.stringLength source
) "app-identity: ${path} is not as long as ${source}";
{
  inherit manifest path stabilized;
}
