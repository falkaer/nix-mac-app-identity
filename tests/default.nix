{
  lib,
  activation,
  cctools,
  jq,
  libplist,
  libxml2,
  makeBinaryWrapper,
  mkAppBundle,
  openssl,
  perl,
  prepareApp,
  rcodesign,
  rsync,
  runCommand,
  runCommandCC,
  shellcheck,
  sqlite,
  writeScript,
}:

let
  analyzeTools = [
    jq
    libplist.bin
    libxml2.bin
    perl
    rcodesign
    rsync
  ];
  installTools = analyzeTools ++ [ openssl ];
  inherit (activation) scripts;

  # Not secret: test identities, each a key and its self-signed code-signing
  # certificate.
  identity = ./identity.pem;
  otherIdentity = ./other-identity.pem;

  storePrefixLength = lib.stringLength builtins.storeDir + 34;

  infoPlist =
    {
      executable,
      identifier ? null,
      packageType ? null,
    }:
    lib.concatStrings (
      [
        ''<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>''
        "<key>CFBundleExecutable</key><string>${executable}</string>"
      ]
      ++ lib.optional (identifier != null) "<key>CFBundleIdentifier</key><string>${identifier}</string>"
      ++ lib.optional (
        packageType != null
      ) "<key>CFBundlePackageType</key><string>${packageType}</string>"
      ++ [ "</dict></plist>" ]
    );

  # Shaped like the packages this signs: one bundle under Applications holding a
  # real Mach-O. `marker` changes the executable's bytes without touching
  # anything the requirement is supposed to name. Every switch below adds one
  # shape a real bundle can have, so a check can name the one it is about.
  mkPkg =
    {
      name,
      identifier ? null,
      marker ? 0,
      selfReference ? false,
      escapingBinary ? false,
      scriptExecutable ? false,
      duplicateInBin ? false,
      binaryPlist ? false,
      identifierNamesSource ? false,
      binaryWrapper ? false,
      nestedHelper ? false,
      binaryResource ? false,
      nestedBundle ? false,
      nestedPkgInfo ? false,
      linkIntoNestedBundle ? false,
      brokenBundle ? false,
      emptyIdentifierBundle ? false,
      shallowFramework ? false,
      rootBundle ? false,
      rootBundleLink ? false,
      nakedPlist ? false,
      nonStringPackageType ? false,
      colonName ? false,
      dotDotExecutable ? false,
      linkedHelper ? false,
      linkedDirectory ? false,
      danglingLink ? false,
      dsStoreResource ? false,
      dsStoreMacOS ? false,
      masReceipt ? false,
      locversion ? false,
      groupedApp ? false,
      teamSigned ? null,
    }:
    let
      needsHelper = lib.any (x: x) [
        nestedHelper
        nestedBundle
        nestedPkgInfo
        brokenBundle
        emptyIdentifierBundle
        shallowFramework
        rootBundle
        nakedPlist
        nonStringPackageType
        colonName
        dotDotExecutable
        linkedHelper
        dsStoreResource
        dsStoreMacOS
        masReceipt
        locversion
        groupedApp
        (teamSigned == "helper")
      ];
    in
    runCommandCC "test-pkg-${name}"
      {
        nativeBuildInputs =
          lib.optional binaryPlist libplist.bin
          ++ lib.optional binaryWrapper makeBinaryWrapper
          ++ lib.optional (teamSigned != null) rcodesign;
      }
      ''
        app=$out/Applications/${name}.app
        mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

        ${
          if scriptExecutable then
            ''
              printf '#!/bin/sh\nexit 0\n' > "$app/Contents/MacOS/${name}"
              chmod +x "$app/Contents/MacOS/${name}"
            ''
          else
            ''
              printf 'const char *p = "%s";\nint main(void){return p[0] * 0 + %d;}\n' \
                "${if selfReference then "$out" else "none"}" ${toString marker} > main.c
              cc -o "$app/Contents/MacOS/${name}" main.c
            ''
        }

        printf '%s\n' ${
          lib.concatMapStringsSep " " (line: "'${line}'") (
            [
              ''<?xml version="1.0" encoding="UTF-8"?>''
              ''<plist version="1.0">''
              "<dict>"
              "  <key>CFBundleExecutable</key><string>${name}</string>"
            ]
            ++ lib.optional (identifier != null) "  <key>CFBundleIdentifier</key><string>${identifier}</string>"
            ++ [
              "  <key>CFBundleName</key><string>${name}</string>"
              "  <key>CFBundlePackageType</key><string>APPL</string>"
              "</dict>"
              "</plist>"
            ]
          )
        } > "$app/Contents/Info.plist"

        ${lib.optionalString identifierNamesSource ''
          sed -i "s|@SOURCE@|$out|" "$app/Contents/Info.plist"
        ''}

        ${lib.optionalString binaryPlist ''
          plistutil -i "$app/Contents/Info.plist" -f bin -o Info.bin
          mv Info.bin "$app/Contents/Info.plist"
        ''}

        ${lib.optionalString needsHelper ''
          printf 'const char *p = "%s";\nint main(void){return p[0] * 0;}\n' "$out" > helper.c
          cc -o helper helper.c
        ''}

        ${lib.optionalString nestedHelper ''
          mkdir -p "$app/Contents/MacOS/helpers"
          cp helper "$app/Contents/MacOS/helpers/tool"
        ''}

        ${lib.optionalString dotDotExecutable ''
          cp helper "$app/Contents/MacOS/..dotdot"
        ''}

        ${lib.optionalString linkedHelper ''
          cp helper "$app/Contents/Resources/realhelper"
          ln -s ../Resources/realhelper "$app/Contents/MacOS/linked"
        ''}

        ${lib.optionalString linkedDirectory ''
          ln -s ../Resources "$app/Contents/MacOS/linkdir"
        ''}

        ${lib.optionalString danglingLink ''
          ln -s missing/target "$app/Contents/MacOS/broken"
        ''}

        ${lib.optionalString colonName ''
          cp helper "$app/Contents/MacOS/a:b"
        ''}

        ${lib.optionalString binaryResource ''
          printf 'PK\0\0%s\0\0stored' "$out/Applications" > "$app/Contents/Resources/blob.bin"
        ''}

        ${lib.optionalString nestedBundle ''
          plug=$app/Contents/MacOS/Extra.plugin
          mkdir -p "$plug/Contents/MacOS"
          cp helper "$plug/Contents/MacOS/Extra"
          printf '%s' '${
            infoPlist {
              executable = "Extra";
              identifier = "com.example.plugin";
            }
          }' > "$plug/Contents/Info.plist"
        ''}

        ${lib.optionalString nestedPkgInfo ''
          cp helper "$app/Contents/MacOS/Extra.plugin/Contents/PkgInfo"
        ''}

        ${lib.optionalString linkIntoNestedBundle ''
          ln -s Extra.plugin/Contents/MacOS/Extra "$app/Contents/MacOS/toplugin"
        ''}

        ${lib.optionalString brokenBundle ''
          broken=$app/Contents/MacOS/Broken.bundle
          mkdir -p "$broken/Contents/MacOS"
          cp helper "$broken/Contents/MacOS/Broken"
          printf 'not a plist' > "$broken/Contents/Info.plist"
        ''}

        ${lib.optionalString emptyIdentifierBundle ''
          empty=$app/Contents/MacOS/Empty.plugin
          mkdir -p "$empty/Contents/MacOS"
          cp helper "$empty/Contents/MacOS/Empty"
          printf '%s' '${
            infoPlist {
              executable = "Empty";
              identifier = "";
            }
          }' > "$empty/Contents/Info.plist"
        ''}

        ${lib.optionalString shallowFramework ''
          framework=$app/Contents/MacOS/Shallow.framework
          mkdir -p "$framework/Contents"
          cp helper "$framework/Contents/Shallow"
          printf '%s' '${
            infoPlist {
              executable = "Contents/Shallow";
              identifier = "com.example.shallow";
              packageType = "FMWK";
            }
          }' > "$framework/Info.plist"
        ''}

        ${lib.optionalString rootBundle ''
          root=$app/Root.plugin
          mkdir -p "$root/Contents/MacOS"
          cp helper "$root/Contents/MacOS/Root"
          cp helper "$root/Contents/PkgInfo"
          printf '%s' '${
            infoPlist {
              executable = "Root";
              identifier = "com.example.root";
            }
          }' > "$root/Contents/Info.plist"
        ''}

        ${lib.optionalString rootBundleLink ''
          ln -s ../../Root.plugin/Contents/MacOS/Root "$app/Contents/MacOS/toroot"
        ''}

        ${lib.optionalString nakedPlist ''
          printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict></dict></plist>' \
            > "$app/Contents/MacOS/helpers/Info.plist"
        ''}

        ${lib.optionalString nonStringPackageType ''
          printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundlePackageType</key><true/><key>CFBundleName</key><string>helpers</string></dict></plist>' \
            > "$app/Contents/MacOS/helpers/Info.plist"
        ''}

        ${lib.optionalString dsStoreResource ''
          cp helper "$app/Contents/Resources/.DS_Store"
        ''}

        ${lib.optionalString dsStoreMacOS ''
          cp helper "$app/Contents/MacOS/.DS_Store"
        ''}

        ${lib.optionalString masReceipt ''
          mkdir -p "$app/Contents/_MASReceipt"
          cp helper "$app/Contents/_MASReceipt/receipt"
        ''}

        ${lib.optionalString locversion ''
          mkdir -p "$app/Contents/en.lproj"
          cp helper "$app/Contents/en.lproj/locversion.plist"
        ''}

        ${lib.optionalString groupedApp ''
          other=$out/Applications/group/Other.app
          mkdir -p "$other/Contents/MacOS"
          cp helper "$other/Contents/MacOS/Other"
          printf '%s' '${
            infoPlist {
              executable = "Other";
              identifier = "com.example.other";
            }
          }' > "$other/Contents/Info.plist"
        ''}

        ${lib.optionalString duplicateInBin ''
          mkdir -p $out/bin
          cp "$app/Contents/MacOS/${name}" "$out/bin/${name}"
        ''}

        ${lib.optionalString escapingBinary ''
          mkdir -p $out/bin
          printf 'const char *p = "%s";\nint main(void){return p[0] * 0;}\n' "$out" > escape.c
          cc -o $out/bin/escape escape.c
        ''}

        ${lib.optionalString binaryWrapper ''
          wrapProgram "$app/Contents/MacOS/${name}" --set MARKER 1
        ''}

        ${lib.optionalString (teamSigned != null) ''
          rcodesign sign --timestamp-url none --signing-time 2026-01-01T00:00:00Z \
            --pem-file ${./team.pem} --team-name TEAMID1234 \
            ${
              if teamSigned == "main" then
                ''"$app/Contents/MacOS/${name}"''
              else
                ''"$app/Contents/MacOS/helpers/tool"''
            }
        ''}
      '';

  # The signed install of a package. The check's own output is the install
  # path: named like the package, it has the same length as the package's store
  # path, which is what an install path has to have.
  install =
    {
      arg,
      key ? identity,
    }:
    let
      package = if lib.isDerivation arg then arg else arg.package;
    in
    runCommand
      (builtins.unsafeDiscardStringContext (builtins.substring storePrefixLength (-1) package.outPath))
      {
        nativeBuildInputs = installTools;
      }
      ''
        bash ${scripts}/install.sh ${(prepareApp arg).manifest}/manifest.json ${key} "$out" "$PWD"
      '';

  # Asserts the requirement a reader would see for one file, so every check that
  # names a Mach-O inside a bundle says the same thing about it.
  requiresIdentity = ''
    source ${scripts}/requirement.sh
    certHash=$(certificateHash ${identity})
    requiresIdentity() {
      local got want
      got=$(designatedOf "$1")
      want=$(requirementText "$2" "$certHash")
      if [ "$got" != "$want" ]; then
        echo "expected $1 to be signed under: $want" >&2
        echo "but it decoded to: $got" >&2
        exit 1
      fi
    }
  '';

  codeIdentifier = ''
    codeIdentifier() {
      rcodesign print-signature-info "$1" | sed -n "s/^ *identifier: //p" | head -1
    }
  '';

  checkTools = [
    openssl
    rcodesign
  ];

  # A refusal has no passing form to build, so it is driven from a check that
  # runs the script itself and requires both a failure and the stated reasons: a
  # refusal raised for a different reason is its own regression.
  refusesToStabilize =
    {
      name,
      reason,
      pkg,
      outName ? "work",
    }:
    runCommand "check-stabilize-refuses-${name}"
      {
        nativeBuildInputs = analyzeTools;
      }
      ''
        if bash ${scripts}/analyze.sh ${pkg} "$PWD/${outName}" "$PWD/manifest.json" > stdout.log 2> stderr.log; then
          echo "the analysis succeeded, expected it to be refused" >&2
          exit 1
        fi
        for want in ${lib.escapeShellArgs (lib.toList reason)}; do
          if ! grep -qF "$want" stderr.log; then
            echo "refused, but not for $want:" >&2
            cat stderr.log >&2
            exit 1
          fi
        done
        touch $out
      '';

  # The identifier's length decides how much padding the requirement blob needs,
  # and a blob that miscounts it does not survive being parsed back.
  paddingCase =
    suffix:
    let
      name = "Pad${lib.toUpper suffix}";
      identifier = "com.example.${suffix}";
      installed = install {
        arg = mkPkg {
          inherit name identifier;
        };
      };
    in
    runCommand "check-requirement-names-${identifier}"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        ${requiresIdentity}
        requiresIdentity "${installed}/Applications/${name}.app" "${identifier}"
        touch $out
      '';

  # A refusal has no passing form to build either, so it runs the script the same
  # way, against an executable a bundle cannot honestly carry.
  refusesToBundle =
    {
      name,
      reason,
      executable,
    }:
    runCommand "check-bundle-refuses-${name}"
      {
        inherit executable;
        appName = "Refused";
        identifier = "com.example.refused";
        nativeBuildInputs = [ cctools ];
      }
      ''
        if bash ${../scripts/mk-bundle.sh} "$PWD/bundle" > stdout.log 2> stderr.log; then
          echo "the bundle was built, expected it to be refused" >&2
          exit 1
        fi
        if ! grep -qF ${lib.escapeShellArg reason} stderr.log; then
          echo "refused, but not for ${reason}:" >&2
          cat stderr.log >&2
          exit 1
        fi
        touch $out
      '';

  daemon = runCommandCC "test-daemon-1.2" { meta.mainProgram = "daemon"; } ''
    mkdir -p $out/bin
    printf 'int main(void){return 0;}\n' > main.c
    cc -o $out/bin/daemon main.c
  '';

  # One bundle carrying every shape that has to end up under the app's own
  # identity: the makeBinaryWrapper stub and its target, a helper in a
  # subdirectory, a dot-dot name, a link out to Resources, and a nested bundle
  # that keeps its own.
  wrappedPkg = mkPkg {
    name = "Wrapped";
    identifier = "com.example.wrapped";
    binaryWrapper = true;
    nestedHelper = true;
    nestedBundle = true;
    dotDotExecutable = true;
    linkedHelper = true;
  };
  wrappedInstalled = install { arg = wrappedPkg; };

  longName = "test-pkg-" + lib.concatStrings (lib.replicate 66 "abc");
  longNamePkg =
    runCommand longName
      {
        outputs = [
          "out"
          "bin"
        ];
      }
      ''
        mkdir -p "$out/Applications" "$bin"
      '';

  # A package with no reference to its own store path, so a check can lay out a
  # copy of it anywhere.
  plainPkg = mkPkg {
    name = "Demo";
    identifier = "com.example.demo";
  };
in
{
  shellcheck =
    runCommand "check-shellcheck"
      {
        nativeBuildInputs = [ shellcheck ];
      }
      ''
        cd ${../scripts}
        shellcheck -x *.sh
        touch $out
      '';

  requirement-names-the-identifier-len1 = paddingCase "a";
  requirement-names-the-identifier-len2 = paddingCase "ab";
  requirement-names-the-identifier-len3 = paddingCase "abc";
  requirement-names-the-identifier-len0 = paddingCase "abcd";

  identifier-is-read-from-a-binary-plist =
    let
      name = "Binary";
      identifier = "com.example.binary";
      pkg = mkPkg {
        inherit name identifier;
        binaryPlist = true;
      };
      installed = install { arg = pkg; };
    in
    runCommand "check-identifier-is-read-from-a-binary-plist"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        # Guards the fixture: read out of an XML plist this check proves nothing.
        if [ "$(head -c8 "${pkg}/Applications/${name}.app/Contents/Info.plist")" != bplist00 ]; then
          echo "the fixture Info.plist is not in the binary format" >&2
          exit 1
        fi

        ${requiresIdentity}
        requiresIdentity "${installed}/Applications/${name}.app" "${identifier}"
        touch $out
      '';

  requirement-survives-a-content-change =
    let
      pkg =
        marker:
        mkPkg {
          name = "Stable";
          identifier = "com.example.stable";
          inherit marker;
        };
      a = install { arg = pkg 0; };
      b = install { arg = pkg 1; };
    in
    runCommand "check-requirement-survives-a-content-change"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        ${requiresIdentity}
        exe=Contents/MacOS/Stable
        if cmp -s "${a}/Applications/Stable.app/$exe" "${b}/Applications/Stable.app/$exe"; then
          echo "the two builds are byte-identical, so this proves nothing" >&2
          exit 1
        fi

        # Comparing the two against each other is not enough: a build that wrote
        # no designated requirement at all gives two empty strings that match.
        for app in "${a}" "${b}"; do
          requiresIdentity "$app/Applications/Stable.app" com.example.stable
        done
        touch $out
      '';

  requirement-names-the-certificate =
    let
      pkg = mkPkg {
        name = "Keyed";
        identifier = "com.example.keyed";
      };
      mine = install { arg = pkg; };
      other = install {
        arg = pkg;
        key = otherIdentity;
      };
    in
    runCommand "check-requirement-names-the-certificate"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        source ${scripts}/requirement.sh
        mineHash=$(certificateHash ${identity})
        otherHash=$(certificateHash ${otherIdentity})
        if [ "$mineHash" = "$otherHash" ]; then
          echo "the two test identities share a certificate, so this proves nothing" >&2
          exit 1
        fi
        # The same bundle signed with another key has to come out under a
        # requirement naming that key's certificate, not the first one's.
        got=$(designatedOf "${mine}/Applications/Keyed.app")
        if [ "$got" != "$(requirementText com.example.keyed "$mineHash")" ]; then
          echo "signed with the test identity, the requirement decoded to: $got" >&2
          exit 1
        fi
        got=$(designatedOf "${other}/Applications/Keyed.app")
        if [ "$got" != "$(requirementText com.example.keyed "$otherHash")" ]; then
          echo "signed with the other identity, the requirement decoded to: $got" >&2
          exit 1
        fi
        touch $out
      '';

  # Asks macOS's own verifier, which is what decides whether a grant matches:
  # rcodesign decoding the requirement it wrote back to text does not prove the
  # platform reads it the same way.
  platform-checks-the-requirement =
    runCommand "check-platform-checks-the-requirement"
      {
        nativeBuildInputs = checkTools;
        __impureHostDeps = [ "/usr/bin/codesign" ];
      }
      ''
        source ${scripts}/requirement.sh
        app="${wrappedInstalled}/Applications/Wrapped.app"
        mine=$(requirementText com.example.wrapped "$(certificateHash ${identity})")
        other=$(requirementText com.example.wrapped "$(certificateHash ${otherIdentity})")
        /usr/bin/codesign --verify --strict -R="$mine" "$app"
        /usr/bin/codesign --verify --strict -R="$mine" "$app/Contents/MacOS/.Wrapped-wrapped"
        /usr/bin/codesign --verify --strict -R="$mine" "$app/Contents/MacOS/helpers/tool"
        if /usr/bin/codesign --verify --strict -R="$other" "$app" 2>/dev/null; then
          echo "the bundle satisfies a requirement naming another certificate" >&2
          exit 1
        fi
        touch $out
      '';

  wrapped-executable-is-signed-under-the-identifier =
    runCommand "check-wrapped-executable-is-signed-under-the-identifier"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        src="${wrappedPkg}/Applications/Wrapped.app"
        app="${wrappedInstalled}/Applications/Wrapped.app"

        # Guards the fixture: without a wrapper stub execing a hidden sibling,
        # nothing here is the case the check is about.
        if [ ! -f "$src/Contents/MacOS/.Wrapped-wrapped" ]; then
          echo "the fixture carries no wrapped executable behind a makeBinaryWrapper stub" >&2
          exit 1
        fi

        ${requiresIdentity}
        ${codeIdentifier}
        requiresIdentity "$app/Contents/MacOS/.Wrapped-wrapped" com.example.wrapped

        # Unscoped, rcodesign names a nested Mach-O after its own file, which is
        # what the wrapped executable was identified by before it was given a scope.
        got=$(codeIdentifier "$app/Contents/MacOS/.Wrapped-wrapped")
        if [ "$got" != com.example.wrapped ]; then
          echo "expected the wrapped executable to be signed as com.example.wrapped, got: $got" >&2
          exit 1
        fi

        if grep -rlaF "${wrappedPkg}" "${wrappedInstalled}"; then
          echo "the files above still name the unsigned source, so the stub execs into it" >&2
          exit 1
        fi
        if ! grep -qaF "$app/Contents/MacOS/.Wrapped-wrapped" "$app/Contents/MacOS/Wrapped"; then
          echo "the stub does not name the installed .Wrapped-wrapped" >&2
          exit 1
        fi

        "$app/Contents/MacOS/Wrapped"
        touch $out
      '';

  nested-helper-is-signed-under-the-identifier =
    runCommand "check-nested-helper-is-signed-under-the-identifier"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        app="${wrappedInstalled}/Applications/Wrapped.app"
        ${requiresIdentity}
        requiresIdentity "$app/Contents/MacOS/helpers/tool" com.example.wrapped
        grep -qaF "${wrappedInstalled}" "$app/Contents/MacOS/helpers/tool"
        "$app/Contents/MacOS/helpers/tool"
        touch $out
      '';

  dot-dot-and-linked-helpers-are-signed-under-the-identifier =
    runCommand "check-dot-dot-and-linked-helpers-are-signed-under-the-identifier"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        app="${wrappedInstalled}/Applications/Wrapped.app"
        ${requiresIdentity}
        requiresIdentity "$app/Contents/MacOS/..dotdot" com.example.wrapped
        requiresIdentity "$app/Contents/Resources/realhelper" com.example.wrapped
        "$app/Contents/MacOS/linked"
        touch $out
      '';

  nested-bundle-keeps-its-own-identifier =
    runCommand "check-nested-bundle-keeps-its-own-identifier"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        ${codeIdentifier}
        got=$(codeIdentifier "${wrappedInstalled}/Applications/Wrapped.app/Contents/MacOS/Extra.plugin/Contents/MacOS/Extra")
        if [ "$got" != com.example.plugin ]; then
          echo "a nested bundle is signed by rcodesign under its own identifier," >&2
          echo "but Extra came out as: $got" >&2
          exit 1
        fi
        touch $out
      '';

  binary-resource-is-left-alone =
    let
      pkg = mkPkg {
        name = "Resourced";
        identifier = "com.example.resourced";
        binaryResource = true;
      };
      installed = install { arg = pkg; };
    in
    runCommand "check-binary-resource-is-left-alone" { } ''
      # A format with its own checksums is corrupted by a byte rewrite and the
      # outer seal cannot repair it, so it has to come through untouched.
      cmp "${installed}/Applications/Resourced.app/Contents/Resources/blob.bin" \
          "${pkg}/Applications/Resourced.app/Contents/Resources/blob.bin"
      touch $out
    '';

  empty-identifier-bundle-is-left-to-rcodesign =
    let
      installed = install {
        arg = mkPkg {
          name = "Hosting";
          identifier = "com.example.hosting";
          emptyIdentifierBundle = true;
        };
      };
    in
    runCommand "check-empty-identifier-bundle-is-left-to-rcodesign"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        app="${installed}/Applications/Hosting.app"
        ${requiresIdentity}
        ${codeIdentifier}
        requiresIdentity "$app/Contents/MacOS/Hosting" com.example.hosting

        # An empty CFBundleIdentifier is still one to rcodesign, so the
        # directory is a nested bundle it signs rather than a tree to scope.
        got=$(codeIdentifier "$app/Contents/MacOS/Empty.plugin/Contents/MacOS/Empty")
        if [ "$got" != "'''" ]; then
          echo "expected rcodesign to sign Empty under an empty identifier, got: $got" >&2
          exit 1
        fi
        touch $out
      '';

  shallow-framework-is-left-to-rcodesign =
    let
      installed = install {
        arg = mkPkg {
          name = "Framed";
          identifier = "com.example.framed";
          binaryWrapper = true;
          shallowFramework = true;
        };
      };
    in
    runCommand "check-shallow-framework-is-left-to-rcodesign"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        ${requiresIdentity}
        requiresIdentity "${installed}/Applications/Framed.app/Contents/MacOS/.Framed-wrapped" com.example.framed
        touch $out
      '';

  vendor-signature-is-judged-by-the-main-executable =
    let
      installed = install {
        arg = mkPkg {
          name = "Mixed";
          identifier = "com.example.mixed";
          binaryWrapper = true;
          nestedHelper = true;
          teamSigned = "helper";
        };
      };
    in
    runCommand "check-vendor-signature-is-judged-by-the-main-executable"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        # A helper carrying someone else's team signature must not make the app
        # look vendor-signed and leave its wrapper at a cdhash requirement.
        ${requiresIdentity}
        requiresIdentity "${installed}/Applications/Mixed.app/Contents/MacOS/.Mixed-wrapped" com.example.mixed
        touch $out
      '';

  vendor-signed-app-is-left-untouched =
    let
      pkg = mkPkg {
        name = "Vendored";
        identifier = "com.example.vendored";
        selfReference = true;
        teamSigned = "main";
      };
      installed = install { arg = pkg; };
    in
    runCommand "check-vendor-signed-app-is-left-untouched" { } ''
      src="${pkg}/Applications/Vendored.app"
      app="${installed}/Applications/Vendored.app"
      cd "$app/Contents/MacOS"
      find . -type f -print0 | while IFS= read -r -d "" f; do
        cmp "$f" "$src/Contents/MacOS/$f"
      done
      # The bytes under a vendor signature have to stay the ones it was made
      # over, so even a self-reference is kept rather than repointed.
      grep -qaF "${pkg}" "$app/Contents/MacOS/Vendored"
      touch $out
    '';

  script-in-macos-is-left-alone-when-unsupported-is-allowed =
    let
      pkg = mkPkg {
        name = "Scripted";
        identifier = "com.example.scripted";
        scriptExecutable = true;
        selfReference = true;
        nestedHelper = true;
      };
      installed = install {
        arg = {
          package = pkg;
          allowUnsupported = true;
        };
      };
    in
    runCommand "check-script-in-macos-is-left-alone" { } ''
      src="${pkg}/Applications/Scripted.app"
      app="${installed}/Applications/Scripted.app"
      if [ -e "$app/Contents/_CodeSignature" ]; then
        echo "a bundle whose Contents/MacOS holds a script cannot be sealed by any" >&2
        echo "signer, so it must come through untouched rather than half-signed" >&2
        exit 1
      fi
      cd "$app/Contents/MacOS"
      find . -type f -print0 | while IFS= read -r -d "" f; do
        cmp "$f" "$src/Contents/MacOS/$f"
      done
      touch $out
    '';

  identifier-less-script-bundle-is-passed-through =
    let
      pkg = mkPkg {
        name = "Anonscript";
        scriptExecutable = true;
      };
      installed = install {
        arg = {
          package = pkg;
          allowUnsupported = true;
        };
      };
    in
    runCommand "check-identifier-less-script-bundle-is-passed-through" { } ''
      app="${installed}/Applications/Anonscript.app"
      # The identifier is only required of a bundle that gets signed, so a
      # passed-through one must not be refused for missing it.
      if [ -e "$app/Contents/_CodeSignature" ]; then
        echo "expected the bundle to come through unsigned" >&2
        exit 1
      fi
      cmp "$app/Contents/MacOS/Anonscript" \
          "${pkg}/Applications/Anonscript.app/Contents/MacOS/Anonscript"
      touch $out
    '';

  unresolvable-link-is-passed-through-when-unsupported-is-allowed =
    let
      installed = install {
        arg = {
          package = mkPkg {
            name = "Dangling";
            identifier = "com.example.dangling";
            danglingLink = true;
          };
          allowUnsupported = true;
        };
      };
    in
    runCommand "check-unresolvable-link-is-passed-through" { } ''
      app="${installed}/Applications/Dangling.app"
      if [ -e "$app/Contents/_CodeSignature" ]; then
        echo "expected the bundle to come through unsigned" >&2
        exit 1
      fi
      if [ "$(readlink "$app/Contents/MacOS/broken")" != missing/target ]; then
        echo "the link was not kept as it was" >&2
        exit 1
      fi
      touch $out
    '';

  duplicate-bin-entry-becomes-a-link =
    let
      pkg = mkPkg {
        name = "Duped";
        identifier = "com.example.duped";
        duplicateInBin = true;
      };
      installed = install { arg = pkg; };
      prepared = prepareApp pkg;
    in
    runCommand "check-duplicate-bin-entry-becomes-a-link" { } ''
      link="${installed}/bin/Duped"
      if [ ! -L "$link" ]; then
        echo "bin/Duped stayed a copy; a second copy of the bundle executable is" >&2
        echo "identified by its own path, so the grant would not reach it" >&2
        exit 1
      fi
      target=$(readlink "$link")
      want=../Applications/Duped.app/Contents/MacOS/Duped
      if [ "$target" != "$want" ]; then
        echo "bin/Duped links to $target, expected $want" >&2
        exit 1
      fi
      # What a profile gets runs the signed install.
      if [ "$(readlink "${prepared.stabilized}/bin/Duped")" != "${prepared.path}/bin/Duped" ]; then
        echo "the profile's bin/Duped does not point into the install" >&2
        exit 1
      fi
      if [ -e "${prepared.stabilized}/Applications" ]; then
        echo "the profile's package carries an unsigned .app" >&2
        exit 1
      fi
      touch $out
    '';

  self-referencing-duplicate-is-not-an-escape =
    let
      installed = install {
        arg = mkPkg {
          name = "Selfref";
          identifier = "com.example.selfref";
          selfReference = true;
          duplicateInBin = true;
        };
      };
    in
    runCommand "check-self-referencing-duplicate-is-not-an-escape" { } ''
      # A duplicate binary in bin/ pointing to the old store path becomes a symlink,
      # so it should not be treated as an illegal escape reference.
      link="${installed}/bin/Selfref"
      if [ ! -L "$link" ]; then
        echo "bin/Selfref stayed a copy" >&2
        exit 1
      fi
      touch $out
    '';

  # The longest store path a derivation can have still gets an install path of
  # its own length.
  install-path-matches-the-store-path-in-length =
    let
      cases =
        map
          (package: {
            inherit package;
            inherit (prepareApp package) path;
          })
          [
            plainPkg
            longNamePkg
            longNamePkg.bin
          ];
    in
    assert lib.assertMsg (lib.stringLength longNamePkg.bin.outPath == 255)
      "the fixture's bin output is ${toString (lib.stringLength longNamePkg.bin.outPath)} characters, not the longest store path";
    assert lib.all (case: lib.stringLength case.path == lib.stringLength case.package.outPath) cases;
    runCommand "check-install-path-matches-the-store-path-in-length" { } "touch $out";

  install-refuses-a-path-of-another-length =
    runCommand "check-install-refuses-a-path-of-another-length"
      {
        nativeBuildInputs = installTools;
      }
      ''
        if bash ${scripts}/install.sh ${(prepareApp plainPkg).manifest}/manifest.json ${identity} \
            "$PWD/short" "$PWD" > stdout.log 2> stderr.log; then
          echo "the install succeeded, expected it to be refused" >&2
          exit 1
        fi
        grep -qF "differ in length" stderr.log
        touch $out
      '';

  stabilize-refuses-an-escaping-binary = refusesToStabilize {
    name = "an-escaping-binary";
    reason = "name this package's own store path from outside the bundle";
    pkg = mkPkg {
      name = "Escape";
      identifier = "com.example.escape";
      escapingBinary = true;
    };
  };

  stabilize-refuses-a-bundle-without-an-identifier = refusesToStabilize {
    name = "a-bundle-without-an-identifier";
    reason = "has no readable CFBundleIdentifier";
    pkg = mkPkg { name = "Anon"; };
  };

  stabilize-refuses-an-identifier-that-names-the-source = refusesToStabilize {
    name = "an-identifier-that-names-the-source";
    reason = "CFBundleIdentifier names";
    pkg = mkPkg {
      name = "Selfid";
      identifier = "com.example.@SOURCE@";
      identifierNamesSource = true;
    };
  };

  stabilize-refuses-a-script-in-macos = refusesToStabilize {
    name = "a-script-in-macos";
    reason = "Contents/MacOS holds files that are not Mach-O";
    pkg = mkPkg {
      name = "Scripted";
      identifier = "com.example.scripted";
      scriptExecutable = true;
    };
  };

  stabilize-refuses-a-package-without-an-app = refusesToStabilize {
    name = "a-package-without-an-app";
    reason = "has no .app under Applications";
    pkg = daemon;
  };

  stabilize-refuses-a-broken-nested-bundle = refusesToStabilize {
    name = "a-broken-nested-bundle";
    reason = "not Mach-O: Broken.bundle/Contents/Info.plist";
    pkg = mkPkg {
      name = "Brokenhost";
      identifier = "com.example.brokenhost";
      brokenBundle = true;
    };
  };

  stabilize-refuses-a-naked-plist-under-macos = refusesToStabilize {
    name = "a-naked-plist-under-macos";
    reason = "not Mach-O: helpers/Info.plist";
    pkg = mkPkg {
      name = "Naked";
      identifier = "com.example.naked";
      nestedHelper = true;
      nakedPlist = true;
    };
  };

  stabilize-refuses-a-non-string-package-type-under-macos = refusesToStabilize {
    name = "a-non-string-package-type-under-macos";
    reason = "not Mach-O: helpers/Info.plist";
    pkg = mkPkg {
      name = "Mistyped";
      identifier = "com.example.mistyped";
      nestedHelper = true;
      nonStringPackageType = true;
    };
  };

  stabilize-refuses-a-link-into-a-nested-bundle = refusesToStabilize {
    name = "a-link-into-a-nested-bundle";
    reason = "not Mach-O: toplugin";
    pkg = mkPkg {
      name = "Linkplug";
      identifier = "com.example.linkplug";
      nestedBundle = true;
      linkIntoNestedBundle = true;
    };
  };

  stabilize-refuses-a-link-into-a-root-bundle = refusesToStabilize {
    name = "a-link-into-a-root-bundle";
    reason = "not Mach-O: toroot";
    pkg = mkPkg {
      name = "Linkroot";
      identifier = "com.example.linkroot";
      rootBundle = true;
      rootBundleLink = true;
    };
  };

  stabilize-refuses-a-directory-link-under-macos = refusesToStabilize {
    name = "a-directory-link-under-macos";
    reason = "not Mach-O: linkdir";
    pkg = mkPkg {
      name = "Dirlink";
      identifier = "com.example.dirlink";
      linkedDirectory = true;
    };
  };

  stabilize-refuses-an-unresolvable-link = refusesToStabilize {
    name = "an-unresolvable-link";
    reason = "not Mach-O: broken";
    pkg = mkPkg {
      name = "Dangling";
      identifier = "com.example.dangling";
      danglingLink = true;
    };
  };

  stabilize-refuses-a-colon-in-an-executable-name = refusesToStabilize {
    name = "a-colon-in-an-executable-name";
    reason = "not Mach-O: a:b";
    pkg = mkPkg {
      name = "Coloned";
      identifier = "com.example.coloned";
      colonName = true;
    };
  };

  stabilize-refuses-a-mach-o-the-signer-would-not-resign = refusesToStabilize {
    name = "a-mach-o-the-signer-would-not-resign";
    reason = [
      "seals without signing"
      "Contents/Resources/.DS_Store"
    ];
    pkg = mkPkg {
      name = "Dsstore";
      identifier = "com.example.dsstore";
      dsStoreResource = true;
    };
  };

  stabilize-refuses-a-ds-store-mach-o-under-macos = refusesToStabilize {
    name = "a-ds-store-mach-o-under-macos";
    reason = "not Mach-O: .DS_Store";
    pkg = mkPkg {
      name = "Dsmacos";
      identifier = "com.example.dsmacos";
      dsStoreMacOS = true;
    };
  };

  stabilize-refuses-a-mach-o-under-mas-receipt = refusesToStabilize {
    name = "a-mach-o-under-mas-receipt";
    reason = [
      "seals without signing"
      "Contents/_MASReceipt/receipt"
    ];
    pkg = mkPkg {
      name = "Receipted";
      identifier = "com.example.receipted";
      masReceipt = true;
    };
  };

  # The copy the analysis works on ends in .app here, so the bundle a sealed
  # path is measured against cannot be the first ".app/" in it.
  stabilize-refuses-sealed-only-under-a-dot-app-out = refusesToStabilize {
    name = "sealed-only-under-a-dot-app-out";
    outName = "stabilized.app";
    reason = [
      "seals without signing"
      "Contents/_MASReceipt/receipt"
    ];
    pkg = mkPkg {
      name = "Receipted";
      identifier = "com.example.receipted";
      masReceipt = true;
    };
  };

  stabilize-refuses-a-nested-pkginfo-mach-o = refusesToStabilize {
    name = "a-nested-pkginfo-mach-o";
    reason = [
      "seals without signing"
      "Extra.plugin/Contents/PkgInfo"
    ];
    pkg = mkPkg {
      name = "Pkginfo";
      identifier = "com.example.pkginfo";
      nestedBundle = true;
      nestedPkgInfo = true;
    };
  };

  stabilize-refuses-a-root-bundle-pkginfo-mach-o = refusesToStabilize {
    name = "a-root-bundle-pkginfo-mach-o";
    reason = [
      "seals without signing"
      "Root.plugin/Contents/PkgInfo"
    ];
    pkg = mkPkg {
      name = "Rootplug";
      identifier = "com.example.rootplug";
      rootBundle = true;
    };
  };

  stabilize-refuses-a-locversion-mach-o = refusesToStabilize {
    name = "a-locversion-mach-o";
    reason = [
      "seals without signing"
      "Contents/en.lproj/locversion.plist"
    ];
    pkg = mkPkg {
      name = "Locversion";
      identifier = "com.example.locversion";
      locversion = true;
    };
  };

  stabilize-refuses-a-mach-o-in-an-app-below-a-subdirectory = refusesToStabilize {
    name = "a-mach-o-in-an-app-below-a-subdirectory";
    reason = [
      "from outside the bundle"
      "group/Other.app/Contents/MacOS/Other"
    ];
    pkg = mkPkg {
      name = "Grouped";
      identifier = "com.example.grouped";
      groupedApp = true;
    };
  };

  bundle-from-a-package-is-resolvable-with-get-exe =
    let
      bundled = mkAppBundle {
        package = daemon;
        identifier = "com.example.daemon";
      };
      prepared = prepareApp bundled;
    in
    runCommand "check-bundle-from-a-package-is-resolvable-with-get-exe" { } ''
      if [ "${lib.getExe prepared.stabilized}" != "${prepared.stabilized}/bin/daemon" ]; then
        echo "lib.getExe resolved to ${lib.getExe prepared.stabilized}, expected ${prepared.stabilized}/bin/daemon" >&2
        exit 1
      fi
      if [ "$(readlink "${lib.getExe prepared.stabilized}")" != "${prepared.path}/bin/daemon" ]; then
        echo "the profile's bin/daemon does not point into the install" >&2
        exit 1
      fi
      grep -q '<key>CFBundleShortVersionString</key><string>${lib.getVersion daemon}</string>' \
        "${bundled}/Applications/test-daemon.app/Contents/Info.plist"
      touch $out
    '';

  bundle-is-signed-under-its-identifier =
    let
      installed = install {
        arg = mkAppBundle {
          name = "Daemon";
          identifier = "com.example.daemon";
          executable = "${daemon}/bin/daemon";
          mainProgram = "daemon";
        };
      };
    in
    runCommand "check-bundle-is-signed-under-its-identifier"
      {
        nativeBuildInputs = checkTools;
      }
      ''
        ${requiresIdentity}
        requiresIdentity "${installed}/Applications/Daemon.app" com.example.daemon

        if [ "$(readlink "${installed}/bin/daemon")" != ../Applications/Daemon.app/Contents/MacOS/Daemon ]; then
          echo "bin/daemon does not link into the bundle" >&2
          exit 1
        fi
        "${installed}/bin/daemon"
        touch $out
      '';

  wrapper-is-seen-through-to-its-executable =
    let
      bundled = mkAppBundle {
        name = "Wrapped";
        identifier = "com.example.wrapped";
        executable = writeScript "daemon-wrapper" ''
          #!/bin/sh
          exec -a "$0" "${daemon}/bin/daemon" "$@"
        '';
      };
    in
    runCommand "check-wrapper-is-seen-through-to-its-executable" { } ''
      # A wrapper script sealed as the bundle's main executable would make nix's
      # bash the responsible process, at a store path that moves whenever nixpkgs
      # bumps bash.
      cmp "${bundled}/Applications/Wrapped.app/Contents/MacOS/Wrapped" "${daemon}/bin/daemon"
      touch $out
    '';

  bundle-refuses-a-wrapper-carrying-an-environment = refusesToBundle {
    name = "a-wrapper-carrying-an-environment";
    reason = "sets up an environment that a bundle cannot carry";
    executable = writeScript "wrapper-with-environment" ''
      #!/bin/sh
      export SOME_SETTING=1
      exec -a "$0" "${daemon}/bin/daemon" "$@"
    '';
  };

  bundle-refuses-an-opaque-script = refusesToBundle {
    name = "an-opaque-script";
    reason = "is a script this cannot see through";
    executable = writeScript "opaque-script" ''
      #!/bin/sh
      echo not a wrapper this can see through
    '';
  };

  # The bundle is a new store path, so a load path resolved against the
  # executable's own location points somewhere else once it is copied in.
  bundle-refuses-a-relative-load-path = refusesToBundle {
    name = "a-relative-load-path";
    reason = "loads libraries relative to its own location";
    executable =
      runCommandCC "test-relative-load-path" { } ''
        mkdir -p $out/bin
        printf 'int main(void){return 0;}\n' > main.c
        cc -o $out/bin/relative main.c -Wl,-rpath,@loader_path/../lib
      ''
      + "/bin/relative";
  };

  program-is-signed-under-its-name =
    runCommand "check-program-is-signed-under-its-name"
      {
        nativeBuildInputs = installTools;
      }
      ''
        ${requiresIdentity}
        bash ${scripts}/sign-program.sh daemon ${daemon}/bin/daemon ${identity} "$PWD/libexec/daemon"
        requiresIdentity "$PWD/libexec/daemon" daemon
        if [ "$(stat -c %a "$PWD/libexec/daemon")" != 555 ]; then
          echo "the signed program is writable" >&2
          exit 1
        fi
        "$PWD/libexec/daemon"
        touch $out
      '';

  program-refuses-a-script =
    runCommand "check-program-refuses-a-script"
      {
        nativeBuildInputs = installTools;
      }
      ''
        printf '#!/bin/sh\nexit 0\n' > script
        if bash ${scripts}/sign-program.sh script "$PWD/script" ${identity} "$PWD/libexec/script" 2> stderr.log; then
          echo "a script was signed, expected it to be refused" >&2
          exit 1
        fi
        grep -qF "is not a Mach-O executable" stderr.log
        touch $out
      '';

  # Grants made under the signed copy's requirement count, in either database;
  # a missing row, a denied one, or one recorded under another certificate is
  # warned about with what to grant. Reading the databases needs Full Disk
  # Access, which is only mentioned when something declared a permission.
  activation-warns-about-missing-permissions =
    let
      pkg = mkPkg {
        name = "Keyed";
        identifier = "com.example.keyed";
      };
      installed = install { arg = pkg; };
    in
    runCommand "check-activation-warns-about-missing-permissions"
      {
        nativeBuildInputs = installTools ++ [ sqlite ];
        __impureHostDeps = [
          "/usr/bin/codesign"
          "/usr/bin/csreq"
        ];
      }
      ''
        source ${scripts}/requirement.sh
        top=$PWD
        mkdir apps
        cp -R ${installed}/Applications/Keyed.app apps/
        bash ${scripts}/sign-program.sh tool ${daemon}/bin/daemon ${identity} "$top/libexec/tool" > /dev/null

        emitRequirement com.example.keyed app.req "$(certificateHash ${identity})"
        emitRequirement com.example.keyed stale.req "$(certificateHash ${otherIdentity})"
        emitRequirement tool tool.req "$(certificateHash ${identity})"
        schema='create table access (service text, client text, client_type integer, auth_value integer, csreq blob);'
        # Either database can hold any service, and a grant in either counts:
        # ScreenCapture here is granted only in the user's, Camera only in the
        # system's.
        sqlite3 system.db "$schema
          insert into access values ('kTCCServiceSystemPolicyAllFiles', 'com.example.keyed', 0, 2, readfile('app.req'));
          insert into access values ('kTCCServiceAccessibility', 'com.example.keyed', 0, 2, readfile('stale.req'));
          insert into access values ('kTCCServiceAccessibility', '$top/libexec/tool', 1, 0, readfile('tool.req'));
          insert into access values ('kTCCServiceListenEvent', '$top/libexec/tool', 1, 2, readfile('tool.req'));
          insert into access values ('kTCCServiceCamera', 'com.example.keyed', 0, 2, readfile('app.req'));"
        sqlite3 user.db "$schema
          insert into access values ('kTCCServiceCalendar', 'com.example.keyed', 0, 2, readfile('app.req'));
          insert into access values ('kTCCServiceScreenCapture', 'com.example.keyed', 0, 2, readfile('app.req'));"
        export TCC_SYSTEM_DB=$top/system.db TCC_USER_DB=$top/user.db

        plan() {
          jq -n --arg top "$top" --arg manifest ${(prepareApp pkg).manifest} \
            --arg source ${daemon}/bin/daemon --argjson declared "$1" '
            {
              applications: "\($top)/apps",
              apps: [{manifest: $manifest, dest: "unused", permissions: (if $declared then [
                "kTCCServiceSystemPolicyAllFiles", "kTCCServiceAccessibility", "kTCCServiceScreenCapture",
                "kTCCServiceCalendar", "kTCCServiceCamera", "kTCCServiceMicrophone"
              ] else [] end)}],
              programs: [{name: "tool", source: $source, path: "\($top)/libexec/tool", permissions: (if $declared then [
                "kTCCServiceListenEvent", "kTCCServiceAccessibility"
              ] else [] end)}]
            }' > plan.json
        }
        check() {
          PATH=${activation.path} ${activation.bash} ${scripts}/permissions.sh plan.json 2> warnings.log
          sort warnings.log > got
          sort > want
          if ! diff want got; then
            echo "$1: the warnings differ from the expected ones above" >&2
            exit 1
          fi
        }

        plan true
        check "both readable" <<EOF
        warning: app-identity: Keyed.app does not have Accessibility; grant it to $top/apps/Keyed.app
        warning: app-identity: Keyed.app does not have Microphone; grant it to $top/apps/Keyed.app
        warning: app-identity: tool does not have Accessibility; grant it to $top/libexec/tool
        EOF

        # macOS 27: the per-user database is gone from the user's Library. The
        # system database still decides the services it holds; anything else
        # not granted there is unchecked.
        mv user.db user.db.away
        check "no user database" <<EOF
        warning: app-identity: Keyed.app does not have Accessibility; grant it to $top/apps/Keyed.app
        warning: app-identity: Keyed.app does not have ScreenCapture; grant it to $top/apps/Keyed.app
        warning: app-identity: tool does not have Accessibility; grant it to $top/libexec/tool
        warning: app-identity: macOS 27 moved the per-user TCC database where it cannot be read, so these are unchecked: Calendar for Keyed.app, Microphone for Keyed.app
        EOF
        mv user.db.away user.db

        chmod 000 user.db
        check "user database unreadable" <<EOF
        warning: app-identity: Keyed.app does not have Accessibility; grant it to $top/apps/Keyed.app
        warning: app-identity: Keyed.app does not have ScreenCapture; grant it to $top/apps/Keyed.app
        warning: app-identity: tool does not have Accessibility; grant it to $top/libexec/tool
        warning: app-identity: cannot read the TCC database, so these are unchecked: Calendar for Keyed.app, Microphone for Keyed.app;
        warning: app-identity: the process running the switch needs Full Disk Access to check them
        EOF
        chmod 644 user.db

        chmod 000 system.db
        check "system database unreadable" <<EOF
        warning: app-identity: cannot read the TCC database, so these are unchecked: SystemPolicyAllFiles for Keyed.app, Accessibility for Keyed.app, ScreenCapture for Keyed.app, Calendar for Keyed.app, Camera for Keyed.app, Microphone for Keyed.app, ListenEvent for tool, Accessibility for tool;
        warning: app-identity: the process running the switch needs Full Disk Access to check them
        EOF
        chmod 644 system.db

        plan false
        check "nothing declared" < /dev/null
        touch $out
      '';

  # Drives the activation the nix-darwin module runs, against directories of its
  # own. The package is laid out at a source path as long as the install path,
  # since a store path of a length that fits a check's directories is not one a
  # check can create.
  activation-installs-copies-and-restarts =
    runCommand "check-activation-installs-copies-and-restarts"
      {
        nativeBuildInputs = installTools;
      }
      ''
        ${requiresIdentity}
        set -euo pipefail
        top=$PWD
        mkdir -p "$top/s" "$top/r"
        src="$top/s/aaaa-Demo"
        dest="$top/r/bbbb-Demo"
        cp -R ${plainPkg} "$src"
        chmod -R u+w "$src"
        mkdir manifest
        bash ${scripts}/analyze.sh "$src" "$top/work" manifest/manifest.json > /dev/null

        mkdir state
        cp ${./launchctl-stub.sh} launchctl
        chmod +x launchctl
        export STUB_DIR=$top
        export LAUNCHCTL=$top/launchctl SUDO=sudo CODESIGN=
        user=$(id -un)
        uid=$(id -u)

        plan() {
          jq -n --arg key "$1" --arg top "$top" --arg dest "$dest" --arg user "$user" \
            --arg source ${daemon}/bin/daemon --argjson empty "''${2:-false}" '
            {
              key: $key,
              installRoot: "\($top)/r",
              applications: "\($top)/apps",
              programRoot: "\($top)/libexec",
              apps: (if $empty then [] else [{
                manifest: "\($top)/manifest",
                dest: $dest
              }] end),
              programs: (if $empty then [] else [{
                name: "tool",
                source: $source,
                path: "\($top)/libexec/tool"
              }] end),
              jobs: (if $empty then [] else [
                {label: "test.agent", domain: "gui", user: $user, needs: ["app:\($dest)"]},
                {label: "test.home.agent", domain: "user", user: $user, needs: ["app:\($dest)", "program:other"]},
                {label: "test.daemon", domain: "system", user: null, needs: ["program:tool"]},
                {label: "test.oneshot", domain: "system", user: null, needs: ["program:tool"]},
                {label: "test.unloaded", domain: "gui", user: $user, needs: ["app:\($dest)"]},
                {label: "test.unrelated", domain: "system", user: null, needs: ["program:other"]}
              ] end)
            }' > plan.json
        }
        activate() {
          : > launchctl.log
          PATH=${activation.path} ${activation.bash} ${scripts}/activate.sh plan.json > activate.log 2>&1
        }

        plan ${identity}
        # Before the key exists, a program gets an unsigned copy at its path.
        PATH=${activation.path} ${activation.bash} ${scripts}/bootstrap.sh plan.json > /dev/null
        cmp "$top/libexec/tool" ${daemon}/bin/daemon

        # As launchd has them once the generation's plists are loaded: the agent
        # pointing into the app failed to start, since the install did not exist
        # yet; the others started; the one-shot ran and finished.
        echo stopped > state/test.agent
        echo running > state/test.home.agent
        echo running > state/test.daemon
        echo stopped > state/test.oneshot
        echo running > state/test.unrelated
        activate
        requiresIdentity "$dest/Applications/Demo.app" com.example.demo
        requiresIdentity "$top/apps/Demo.app" com.example.demo
        requiresIdentity "$top/libexec/tool" tool
        # One line per thing signed, naming the path to grant permissions to,
        # and nothing else.
        if [ "$(cat activate.log)" != "app-identity: signing $top/apps/Demo.app
        app-identity: signing $top/libexec/tool" ]; then
          echo "the activation printed more than the one line:" >&2
          cat activate.log >&2
          exit 1
        fi
        # In its own domain, a running job that depends on something installed
        # anew is restarted, and a stopped one is started only when an app it
        # depends on was installed for the first time.
        grep -qxF "kickstart gui/$uid/test.agent" <(sed 's/.* -- [^ ]* //' launchctl.log)
        grep -qF "kickstart -k user/$uid/test.home.agent" launchctl.log
        grep -qxF "kickstart -k system/test.daemon" launchctl.log
        if grep -q "kickstart.*test\.\(oneshot\|unrelated\|unloaded\)" launchctl.log; then
          echo "a job that does not need it was started or restarted:" >&2
          cat launchctl.log >&2
          exit 1
        fi

        # Nothing changed, so nothing is signed or restarted.
        activate
        if grep -q kickstart launchctl.log || [ -s activate.log ]; then
          echo "an activation that changed nothing did work:" >&2
          cat activate.log launchctl.log >&2
          exit 1
        fi

        # A new key re-signs everything and restarts what runs it, but starts
        # nothing: the install existed all along.
        echo running > state/test.agent
        echo stopped > state/test.home.agent
        plan ${otherIdentity}
        activate
        got=$(designatedOf "$top/apps/Demo.app")
        if [ "$got" != "$(requirementText com.example.demo "$(certificateHash ${otherIdentity})")" ]; then
          echo "after the key changed, the copy decoded to: $got" >&2
          exit 1
        fi
        got=$(designatedOf "$top/libexec/tool")
        if [ "$got" != "$(requirementText tool "$(certificateHash ${otherIdentity})")" ]; then
          echo "after the key changed, the program decoded to: $got" >&2
          exit 1
        fi
        grep -qF "kickstart -k gui/$uid/test.agent" launchctl.log
        grep -qxF "kickstart -k system/test.daemon" launchctl.log
        if grep -q "kickstart.*test\.\(home\.agent\|oneshot\|unrelated\|unloaded\)" launchctl.log; then
          echo "a stopped job was started for a re-signed install:" >&2
          cat launchctl.log >&2
          exit 1
        fi

        # Taken out of the configuration: the copy and the program go, the
        # install stays while its manifest exists.
        plan ${otherIdentity} true
        activate
        if [ -e "$top/apps/Demo.app" ] || [ -e "$top/libexec/tool" ]; then
          echo "what was removed from the plan is still installed" >&2
          exit 1
        fi
        [ -d "$dest" ]
        rm -rf manifest
        activate
        if [ -e "$dest" ]; then
          echo "the install outlived its manifest" >&2
          exit 1
        fi

        # Without the key, activation fails rather than leaving things unsigned.
        plan "$top/missing.pem"
        if PATH=${activation.path} ${activation.bash} ${scripts}/activate.sh plan.json 2> stderr.log; then
          echo "the activation succeeded without a key" >&2
          exit 1
        fi
        grep -qF "missing or unreadable" stderr.log
        touch $out
      '';
}
