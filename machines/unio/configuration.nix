{
  imports = [../../modules/firmware.nix];

  boot = {
    extraModprobeConfig = "softdep tg3 pre: broadcom";
    initrd.availableKernelModules = [
      "broadcom"
      "tg3"
    ];
  };

  firmware.file = ./firmware.txt;
}
