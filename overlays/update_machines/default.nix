{
  clan-core,
  machineData,
}: final: _prev: let
  template = import ../../modules/lib/template.nix;
  allMachines = builtins.attrNames machineData.machines;
  first = builtins.filter (m: builtins.hasAttr m machineData.machines) ["acer"];
  tpmRest = builtins.sort builtins.lessThan (
    builtins.filter (m: !(builtins.elem m first)) (machineData.tags.tang or [])
  );
  last = builtins.filter (m: builtins.hasAttr m machineData.machines) ["sida"];
  middle = builtins.sort builtins.lessThan (
    builtins.filter (m: !(builtins.elem m (first ++ tpmRest ++ last))) allMachines
  );
  orderedMachines = first ++ tpmRest ++ middle ++ last;
  machinesJson = final.writeText "update-machines.json" (
    builtins.toJSON (final.lib.mapAttrs (_: machine: machine.ip) machineData.machines)
  );
in {
  update-machines = final.writeShellApplication {
    name = "update-machines";
    runtimeEnv.SOPS_GPG_EXEC = final.lib.getExe final.gnupg_25_experimental;
    runtimeInputs =
      [clan-core.packages.${final.stdenv.hostPlatform.system}.clan-cli]
      ++ (with final; [
        coreutils
        gitMinimal
        jq
        openssh
      ])
      ++ final.lib.optionals final.stdenv.hostPlatform.isLinux [final.iputils];
    text = template ./update.sh {
      machinesJson = "${machinesJson}";
      orderedMachinesEscaped = final.lib.escapeShellArgs orderedMachines;
    };
  };
}
