{
  clan-core,
  machineData,
}: final: prev: let
  template = import ../../modules/lib/template.nix;
  tangHosts = builtins.sort builtins.lessThan (machineData.tags.tang or []);
in
  prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
    clevis-bind = final.writeShellApplication {
      name = "clevis-bind";
      runtimeInputs =
        [clan-core.packages.${final.stdenv.hostPlatform.system}.clan-cli]
        ++ (with final; [
          coreutils
          jose
        ]);
      text = template ./bind.sh {
        machinesEscaped = final.lib.escapeShellArgs (builtins.sort builtins.lessThan (builtins.attrNames machineData.machines));
        tangHost = final.lib.escapeShellArg (builtins.head tangHosts);
        tangUrl = final.lib.escapeShellArg "http://192.168.1.54:7654";
      };
    };
  }
