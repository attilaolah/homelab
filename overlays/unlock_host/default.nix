{
  clan-core,
  machineData,
}: final: _prev: let
  template = import ../../modules/lib/template.nix;
  machinesJson = final.writeText "unlock-host-machines.json" (
    builtins.toJSON (final.lib.mapAttrs (_: machine: machine.ip) machineData.machines)
  );
in {
  unlock-host = final.writeShellApplication {
    name = "unlock-host";
    runtimeEnv.SOPS_GPG_EXEC = final.lib.getExe final.gnupg_25_experimental;
    runtimeInputs =
      [clan-core.packages.${final.stdenv.hostPlatform.system}.clan-cli]
      ++ (with final; [
        coreutils
        gitMinimal
        jq
        openssh
        (python315.withPackages (ps:
          with ps; [
            pexpect
          ]))
      ]);
    text = template ./unlock.sh {
      machinesJson = "${machinesJson}";
      unlockScript = "${./unlock.py}";
    };
  };
}
