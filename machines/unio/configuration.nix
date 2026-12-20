{
  imports = [../../modules/firmware.nix];

  boot.initrd.availableKernelModules = ["tg3"];

  firmware.file = ./firmware.txt;
}
