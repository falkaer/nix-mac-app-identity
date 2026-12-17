args@{
  lib,
  pkgs,
  ...
}:

let
  # Passed by home-manager's nix-darwin module; absent in a standalone setup.
  osConfig = args.osConfig or null;
  # Imported here rather than taken from pkgs so that the module works without
  # the overlay applied.
  appIdentity = import ../default.nix { inherit pkgs; };
in
{
  config = {
    lib.appIdentity = {
      inherit (appIdentity) app program mkAppBundle;
    };

    # The signing happens in the nix-darwin activation, which finds what to sign
    # in this configuration's generation.
    assertions = [
      {
        assertion = lib.hasAttrByPath [ "system" "appIdentity" "keyFile" ] (
          if osConfig == null then { } else osConfig
        );
        message = ''
          lib.appIdentity is signed during the nix-darwin activation, but the
          nix-darwin module of nix-mac-app-identity is not imported into the
          system configuration this home configuration belongs to.
        '';
      }
    ];
  };
}
