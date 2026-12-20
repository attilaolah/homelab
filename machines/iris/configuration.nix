{
  imports = [../../modules/firmware.nix];

  boot.initrd.availableKernelModules = ["e1000e"];

  firmware.file = ./firmware.txt;
}
