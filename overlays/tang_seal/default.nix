{
  clan-core,
  machineData,
}: final: prev: let
  template = import ../../modules/lib/template.nix;
in
  prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
    tang-seal = final.writeShellApplication {
      name = "tang-seal";
      runtimeEnv.SOPS_GPG_EXEC = final.lib.getExe final.gnupg_25_experimental;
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
