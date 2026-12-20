{
  imports = [../../modules/firmware.nix];

  boot.initrd.availableKernelModules = ["r8169"];

  firmware.file = ./firmware.txt;
}
