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
    lib.makeBinPath [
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
