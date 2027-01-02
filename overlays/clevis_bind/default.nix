{
  clan-core,
  machineData,
}: final: prev: let
  template = import ../../modules/lib/template.nix;
  tangHosts = builtins.sort builtins.lessThan (machineData.tags.tang or []);
  machinesJson = final.writeText "clevis-bind-machines.json" (
    builtins.toJSON (final.lib.mapAttrs (_: machine: machine.ip) machineData.machines)
  );
in
  prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
    clevis-bind = final.writeShellApplication {
      name = "clevis-bind";
      runtimeEnv.SOPS_GPG_EXEC = final.lib.getExe final.gnupg_25_experimental;
      runtimeInputs =
        [clan-core.packages.${final.stdenv.hostPlatform.system}.clan-cli]
        ++ (with final; [
          coreutils
          jose
          jq
          openssh
        ]);
      text = template ./bind.sh {
        machinesJson = "${machinesJson}";
        tangHost = final.lib.escapeShellArg (builtins.head tangHosts);
        tangUrl = final.lib.escapeShellArg "http://${machineData.lan.vips.tang}:7654";
      };
    };
  }
