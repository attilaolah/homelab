{
  clan-core,
  machineData,
}: final: _prev: let
  template = import ../../modules/lib/template.nix;
in {
  tang-seal = final.writeShellApplication {
    name = "tang-seal";
    runtimeInputs =
      [clan-core.packages.${final.stdenv.hostPlatform.system}.clan-cli]
      ++ (with final; [
        coreutils
        gnugrep
        gnutar
        jose
        jq
      ]);
    text = template ./seal.sh {
      tangHostsEscaped = final.lib.escapeShellArgs (builtins.sort builtins.lessThan (machineData.tags.tang or []));
    };
  };
}
