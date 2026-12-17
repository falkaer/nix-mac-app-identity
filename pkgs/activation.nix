{
  lib,
  bash,
  coreutils,
  diffutils,
  findutils,
  gnugrep,
  gnused,
  jq,
  openssl,
  perl,
  rcodesign,
  rsync,
  sqlite,
}:

{
  bash = lib.getExe bash;
  scripts = ../scripts;
  # launchctl, sudo, id, dscl, codesign and csreq come from the system.
  path =
    # bash first: the scripts run each other with `bash`, and macOS's own
    # /bin/bash is 3.2, without mapfile or associative arrays.
    lib.makeBinPath [
      bash
      coreutils
      diffutils
      findutils
      gnugrep
      gnused
      jq
      openssl
      perl
      rcodesign
      rsync
      sqlite
    ]
    + ":/usr/bin:/bin:/usr/sbin:/sbin";
}
