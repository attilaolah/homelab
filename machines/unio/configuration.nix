{
  imports = [../../modules/firmware.nix];

  boot.initrd.availableKernelModules = [
    "broadcom"
    "tg3"
  ];

  firmware.file = ./firmware.txt;
}
