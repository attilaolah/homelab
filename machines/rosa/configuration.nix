{
  imports = [../../modules/firmware.nix];

  boot.initrd.availableKernelModules = ["sky2"];

  firmware = {
    file = ./firmware.txt;
    wifi = true;
  };
}
