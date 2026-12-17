{
  lib,
  runCommand,
  indexer,
}:

{
  settings,
  roots,
  systemJobs,
  homes,
}:

let
  graphs = lib.imap0 (i: _: "graph${toString i}") roots;
in
runCommand "app-identity-plan.json"
  {
    exportReferencesGraph = lib.concatLists (
      lib.zipListsWith (name: root: [
        name
        root
      ]) graphs roots
    );
    indexConfig = builtins.toJSON {
      inherit
        settings
        systemJobs
        homes
        graphs
        ;
      inherit (builtins) storeDir;
    };
    passAsFile = [ "indexConfig" ];
  }
  ''
    ${indexer} "$indexConfigPath" > $out
  ''
