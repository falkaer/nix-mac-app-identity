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
}:

{
  bash = lib.getExe bash;
  scripts = ../scripts;
  # launchctl, sudo, id and codesign come from the system.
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
    ]
    + ":/usr/bin:/bin:/usr/sbin:/sbin";
}
