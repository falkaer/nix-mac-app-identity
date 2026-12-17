{
  lib,
  pkgs,
  pkgsLinux,
  appIdentity,
  jq,
  runCommand,
  runCommandCC,
  writeText,
}:

let
  fixture = runCommandCC "test-module-pkg" { } ''
    app=$out/Applications/Demo.app
    mkdir -p "$app/Contents/MacOS"
    printf 'int main(void){return 0;}\n' > main.c
    cc -o "$app/Contents/MacOS/demo" main.c
    printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>demo</string><key>CFBundleIdentifier</key><string>com.example.demo</string></dict></plist>' \
      > "$app/Contents/Info.plist"
  '';
  demo = "${fixture}/Applications/Demo.app/Contents/MacOS/demo";

  prepared = appIdentity.prepareApp fixture;

  # Just enough of home-manager and nix-darwin for the modules to evaluate
  # against.
  commonOptions = {
    options = {
      lib = lib.mkOption {
        type = lib.types.attrsOf lib.types.attrs;
        default = { };
      };

      assertions = lib.mkOption {
        type = lib.types.listOf lib.types.unspecified;
        default = [ ];
      };

      programs.demo = lib.mkOption {
        type = lib.types.submodule {
          options.pkg = lib.mkOption { type = lib.types.package; };
        };
        default = { };
      };
    };
  };

  darwinOptions = {
    options = {
      system.path = lib.mkOption { type = lib.types.package; };

      system.build = lib.mkOption {
        type = lib.types.attrsOf lib.types.package;
        default = { };
      };

      system.primaryUser = lib.mkOption {
        type = lib.types.str;
        default = "alice";
      };

      system.activationScripts = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options.text = lib.mkOption {
              type = lib.types.lines;
              default = "";
            };
          }
        );
        default = { };
      };

      home-manager.users = lib.mkOption {
        type = lib.types.attrsOf lib.types.raw;
        default = { };
      };
    };
  };

  evalHost =
    {
      module,
      hostOptions ? { },
      packages ? pkgs,
      modules ? [ ],
      specialArgs ? { },
    }:
    (lib.evalModules {
      inherit specialArgs;
      modules = [
        module
        commonOptions
        hostOptions
        { _module.args.pkgs = packages; }
      ]
      ++ modules;
    }).config;

  evalHome = args: evalHost (args // { module = ../modules/home-manager.nix; });
  evalDarwin =
    args:
    evalHost (
      args
      // {
        module = ../modules/darwin.nix;
        hostOptions = darwinOptions;
      }
    );

  failedAssertions = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);

  check =
    name: condition:
    assert condition;
    runCommand name { } "touch $out";

  emptyDir = name: runCommand name { } "mkdir $out";

  home = evalHome {
    specialArgs.osConfig = {
      system.appIdentity.keyFile = "/run/secrets/app-identity";
    };
  };
  inherit (home.lib.appIdentity) app program;

  tool = program "tool" {
    source = demo;
    permissions = [ "kTCCServiceAccessibility" ];
  };

  # Laid out the way home-manager lays out a generation: the agents' plists
  # under LaunchAgents, each with its domain under LaunchAgentDomains.
  homeGeneration = runCommand "home-manager-generation" { } ''
    mkdir -p $out/LaunchAgents $out/LaunchAgentDomains $out/home-path/bin
    ln -s ${writeText "org.nix-community.home.itsycal.plist" "<string>${
      (app {
        package = fixture;
        permissions = [ "Calendar" ];
      }).installPath
    }/Applications/Demo.app/Contents/MacOS/demo</string>"} \
      $out/LaunchAgents/org.nix-community.home.itsycal.plist
    echo user > $out/LaunchAgentDomains/org.nix-community.home.itsycal.domain
    ln -s ${app fixture}/share $out/home-path/share
  '';

  # A daemon that reaches the program only through another package, the way the
  # nix daemon reaches nix through nix.package.
  wrapperPackage = runCommand "nix-wrapper" { } ''
    mkdir -p $out/bin
    ln -s ${tool} $out/bin/nix-daemon
  '';

  launchd = runCommand "launchd" { } ''
    mkdir -p $out/Library/LaunchAgents $out/Library/LaunchDaemons $out/user/Library/LaunchAgents
    ln -s ${writeText "org.nixos.direct.plist" "<string>${tool}</string>"} \
      $out/Library/LaunchDaemons/org.nixos.direct.plist
    ln -s ${writeText "org.nixos.indirect.plist" "<string>${wrapperPackage}/bin/nix-daemon</string>"} \
      $out/Library/LaunchDaemons/org.nixos.indirect.plist
    ln -s ${writeText "org.nixos.unrelated.plist" "<string>/usr/bin/true</string>"} \
      $out/Library/LaunchDaemons/org.nixos.unrelated.plist
    ln -s ${writeText "org.nixos.kanata.plist" "<string>/usr/bin/sudo</string><string>${program "tool" demo}</string>"} \
      $out/user/Library/LaunchAgents/org.nixos.kanata.plist
  '';

  darwin = evalDarwin {
    modules = [
      {
        system.appIdentity.keyFile = "/run/secrets/app-identity";
        system.path = runCommand "system-path" { } ''
          mkdir -p $out
          ln -s ${
            app {
              package = fixture;
              permissions = [ "SystemPolicyAllFiles" ];
            }
          }/share $out/share
        '';
        system.build = {
          inherit launchd;
          etc = emptyDir "etc";
          applications = emptyDir "applications";
        };
        home-manager.users.alice = {
          home.username = "alice";
          home.activationPackage = homeGeneration;
        };
        # Stands in for sops-nix, which installs its secrets at mkAfter.
        system.activationScripts.postActivation.text = lib.mkAfter "SECRETS-INSTALLED";
      }
    ];
  };

  standalone = evalHome { };

  linux = evalHome {
    packages = pkgsLinux;
  };

  merged = evalHome {
    modules = [
      {
        lib.sentinel = {
          marker = true;
        };
      }
    ];
  };

  submoduleConsumer = evalHome {
    modules = [
      (
        { config, ... }:
        {
          programs.demo.pkg = config.lib.appIdentity.app fixture;
        }
      )
    ];
  };

  postActivation = darwin.system.activationScripts.postActivation.text;
in
{
  lib-is-exposed = check "lib-is-exposed" (
    builtins.attrNames home.lib.appIdentity == [
      "app"
      "mkAppBundle"
      "program"
    ]
    &&
      builtins.attrNames darwin.lib.appIdentity == [
        "app"
        "mkAppBundle"
        "program"
      ]
  );

  hm-requires-the-darwin-module = check "hm-requires-the-darwin-module" (
    failedAssertions home == [ ]
    && lib.any (lib.hasInfix "nix-darwin module of nix-mac-app-identity is not") (
      failedAssertions standalone
    )
  );

  # Everything comes from the closure: the app used by both the system profile
  # and a home-manager agent is installed once, the program reached directly and
  # through another package is signed once, and every job that depends on either
  # is found, in its own domain, while a job depending on neither is not.
  plan-is-found-in-the-closure =
    runCommand "check-plan-is-found-in-the-closure"
      {
        nativeBuildInputs = [ jq ];
        expected = builtins.toJSON {
          key = "/run/secrets/app-identity";
          primaryUser = "alice";
          inherit (appIdentity) installRoot applications programRoot;
          # Declared at two uses of the same package, and at one of two uses of
          # the same program.
          apps = [
            {
              manifest = "${prepared.manifest}";
              dest = prepared.path;
              permissions = [
                "kTCCServiceCalendar"
                "kTCCServiceSystemPolicyAllFiles"
              ];
            }
          ];
          programs = [
            {
              name = "tool";
              source = demo;
              path = "${appIdentity.programRoot}/tool";
              permissions = [ "kTCCServiceAccessibility" ];
            }
          ];
          jobs = [
            {
              label = "org.nixos.direct";
              domain = "system";
              user = null;
              needs = [ "program:tool" ];
            }
            {
              label = "org.nixos.indirect";
              domain = "system";
              user = null;
              needs = [ "program:tool" ];
            }
            {
              label = "org.nixos.kanata";
              domain = "gui";
              user = "alice";
              needs = [ "program:tool" ];
            }
            {
              label = "org.nix-community.home.itsycal";
              domain = "user";
              user = "alice";
              needs = [ "app:${prepared.path}" ];
            }
          ];
        };
        passAsFile = [ "expected" ];
      }
      ''
        if ! diff <(jq -S . "$expectedPath") <(jq -S . ${darwin.system.appIdentity.plan}); then
          echo "the plan differs from the expected one above" >&2
          exit 1
        fi
        touch $out
      '';

  # Two different executables cannot share one fixed path, so the plan is not
  # built rather than one of them silently winning.
  plan-refuses-two-programs-of-one-name =
    let
      root = runCommand "two-programs" { } ''
        mkdir $out
        ln -s ${program "tool" demo} $out/a
        ln -s ${program "tool" "${fixture}/Applications/Demo.app/Contents/Info.plist"} $out/b
      '';
    in
    runCommand "check-plan-refuses-two-programs-of-one-name"
      {
        exportReferencesGraph = [
          "graph0"
          root
        ];
        indexConfig = builtins.toJSON {
          settings = { };
          systemJobs = [ ];
          homes = [ ];
          graphs = [ "graph0" ];
          inherit (builtins) storeDir;
        };
        passAsFile = [ "indexConfig" ];
      }
      ''
        if ${appIdentity.indexer} "$indexConfigPath" > plan.json 2> stderr.log; then
          echo "the plan was built, expected it to be refused" >&2
          exit 1
        fi
        grep -qF "two programs are named tool" stderr.log
        touch $out
      '';

  # The signing reads a key that sops-nix installs at mkAfter, so it has to come
  # after that; the unsigned copies of programs come before anything runs.
  activation-is-ordered-after-secrets = check "activation-is-ordered-after-secrets" (
    let
      secrets = lib.strings.match "(.*)SECRETS-INSTALLED(.*)" postActivation;
    in
    secrets != null
    && lib.hasInfix "/activate.sh" (lib.elemAt secrets 1)
    && !(lib.hasInfix "/activate.sh" (lib.elemAt secrets 0))
    && lib.hasInfix "/bootstrap.sh" darwin.system.activationScripts.preActivation.text
  );

  permission-names-are-checked = check "permission-names-are-checked" (
    !(builtins.tryEval
      (app {
        package = fixture;
        permissions = [ "Full Disk Access" ];
      }).drvPath
    ).success
    && !(builtins.tryEval (
      program "tool" {
        source = demo;
        permissions = [ "kTCCService" ];
      }
    )).success
  );

  # The install path comes from the manifest, so anything the manifest depends
  # on beyond the analysis re-signs every app when it changes.
  # Only the .drv is needed, not its build closure.
  manifest-depends-only-on-the-analysis =
    runCommand "check-manifest-depends-only-on-the-analysis" { }
      ''
        if grep -qF ${appIdentity.activation.scripts} ${builtins.unsafeDiscardOutputDependency prepared.manifest.drvPath}; then
          echo "the manifest depends on the activation scripts" >&2
          exit 1
        fi
        touch $out
      '';

  lib-merge = check "lib-merge" (merged.lib.sentinel.marker && merged.lib.appIdentity ? app);

  linux-eval = check "linux-eval" (
    builtins.attrNames linux.lib.appIdentity == [
      "app"
      "mkAppBundle"
      "program"
    ]
  );

  submodule-consumer = check "submodule-consumer" (
    submoduleConsumer.programs.demo.pkg.drvPath == prepared.stabilized.drvPath
  );
}
