{ pkgs }:

let
  # Not indexed by Spotlight, so the installed packages' bundles do not show up
  # next to the copies in `applications`.
  installRoot = "/usr/local/app-identity";
  programRoot = "/usr/local/libexec/app-identity";
  permissionsOf = import ./pkgs/permissions.nix { inherit (pkgs) lib; };
  prepareApp = pkgs.callPackage ./pkgs/prepare-app.nix { inherit installRoot permissionsOf; };
  indexer = pkgs.writers.writePython3 "app-identity-index" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./scripts/index.py);
in
{
  inherit
    installRoot
    programRoot
    prepareApp
    indexer
    ;
  applications = "/Applications/Nix Signed Apps";

  # The package with its .app bundles given a stable identity once installed:
  # use it wherever the package would go.
  app = arg: (prepareApp arg).stabilized;
  # A path that runs the signed copy of an executable at a fixed path.
  program = pkgs.callPackage ./pkgs/program.nix { inherit programRoot permissionsOf; };
  mkAppBundle = pkgs.callPackage ./pkgs/app-bundle.nix { };

  plan = pkgs.callPackage ./pkgs/plan.nix { inherit indexer; };
  activation = pkgs.callPackage ./pkgs/activation.nix { };
}
