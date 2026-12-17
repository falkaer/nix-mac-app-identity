{
  lib,
  runCommand,
  programRoot,
  permissionsOf,
}:

# arg is the executable, or { source; permissions; } to also have activation
# warn about the permissions it lacks.
name: arg:

let
  args = if builtins.isAttrs arg && arg ? source then arg else { source = arg; };
  inherit (args) source;
  permissions = permissionsOf (args.permissions or [ ]);
  path = "${programRoot}/${name}";
  marker =
    runCommand "app-identity-program-${name}"
      {
        identity = builtins.toJSON {
          program = {
            inherit name path permissions;
            source = "${source}";
          };
        };
      }
      ''
        mkdir -p $out/bin $out/nix-support
        ln -s ${lib.escapeShellArg path} $out/bin/${lib.escapeShellArg name}
        printf '%s' "$identity" > $out/nix-support/app-identity.json
      '';
in
assert lib.assertMsg (
  builtins.match "[A-Za-z0-9][A-Za-z0-9._-]*" name != null
) "app-identity: ${name} cannot be a program name, it names the file and the signing identifier";
# A link to the fixed path, through the store, so whatever names it keeps the
# source alive and is found to depend on it. Running it runs the signed copy at
# the fixed path, which is the path macOS records a permission against.
"${marker}/bin/${name}"
