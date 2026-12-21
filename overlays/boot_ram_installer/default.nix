{
  machineData,
  ramInstaller,
}: final: prev: let
  template = import ../../modules/lib/template.nix;
  machinesJson = final.writeText "boot-ram-installer-machines.json" (
    builtins.toJSON (final.lib.mapAttrs (_: machine: machine.ip) machineData.machines)
  );
in
  prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
    ram-installer = ramInstaller;

    boot-ram-installer = final.writeShellApplication {
      name = "boot-ram-installer";
      runtimeInputs = with final; [
        coreutils
        gawk
        gnutar
        grub2
        jq
        openssh
      ];
      text = template ./boot.sh {
        machinesJson = "${machinesJson}";
        ramInstaller = "${ramInstaller}";
      };
    };
  }
