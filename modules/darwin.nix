{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib) mkOption types;
  cfg = config.system.appIdentity;
  # Imported here rather than taken from pkgs so that the module works without
  # the overlay applied.
  appIdentity = import ../default.nix { inherit pkgs; };
  homes = lib.attrValues (config.home-manager.users or { });
in
{
  options.system.appIdentity = {
    keyFile = mkOption {
      type = types.str;
      example = lib.literalExpression ''config.sops.secrets."app-identity".path'';
      description = ''
        PEM file holding the private key and the self-signed code-signing
        certificate everything is signed with, e.g. a sops-nix secret. It is
        read only during activation, as root, after the
        `system.activationScripts.postActivation` steps ordered before 1600
        (sops-nix installs its secrets at 1500), and is never copied into the
        store.

        The requirement every signature carries names this certificate, so no
        code signed with any other key satisfies it. Replacing the key re-signs
        everything on the next activation, and permissions have to be granted
        again once.
      '';
    };

    plan = mkOption {
      type = types.package;
      internal = true;
      readOnly = true;
      description = ''
        What the activation installs, signs and restarts: every use of
        `lib.appIdentity.app` and `lib.appIdentity.program` in the closure of
        the system and of its home-manager generations, and every launchd job
        that depends on one.
      '';
      default = appIdentity.plan {
        settings = {
          key = cfg.keyFile;
          inherit (appIdentity) installRoot applications programRoot;
          inherit (config.system) primaryUser;
        };
        roots = [
          config.system.path
          config.system.build.etc
          config.system.build.launchd
          config.system.build.applications
        ]
        ++ map (home: home.home.activationPackage) homes;
        systemJobs = [
          {
            dir = "${config.system.build.launchd}/Library/LaunchDaemons";
            domain = "system";
            user = null;
          }
          {
            dir = "${config.system.build.launchd}/Library/LaunchAgents";
            domain = "gui";
            user = config.system.primaryUser;
          }
          {
            dir = "${config.system.build.launchd}/user/Library/LaunchAgents";
            domain = "gui";
            user = config.system.primaryUser;
          }
        ];
        homes = map (home: {
          user = home.home.username;
          generation = home.home.activationPackage;
        }) homes;
      };
    };
  };

  config = {
    lib.appIdentity = {
      inherit (appIdentity) app program mkAppBundle;
    };

    system.activationScripts.preActivation.text = ''
      PATH=${appIdentity.activation.path} ${appIdentity.activation.bash} \
        ${appIdentity.activation.scripts}/bootstrap.sh ${cfg.plan}
    '';

    # After sops-nix (1500) has installed its secrets, both on a switch and on
    # the first activation.
    system.activationScripts.postActivation.text = lib.mkOrder 1600 ''
      PATH=${appIdentity.activation.path} ${appIdentity.activation.bash} \
        ${appIdentity.activation.scripts}/activate.sh ${cfg.plan}
    '';
  };
}
