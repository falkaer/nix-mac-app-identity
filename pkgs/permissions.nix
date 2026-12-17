{ lib }:

# TCC services, as macOS names them with or without the kTCCService prefix:
# "SystemPolicyAllFiles" (Full Disk Access), "Accessibility", "ListenEvent"
# (Input Monitoring), "ScreenCapture", "Calendar", "Microphone", ...
permissions:

map (
  permission:
  let
    service = lib.removePrefix "kTCCService" permission;
  in
  assert lib.assertMsg (
    builtins.match "[A-Za-z]+" service != null
  ) "app-identity: ${permission} is not the name of a TCC service";
  "kTCCService${service}"
) permissions
