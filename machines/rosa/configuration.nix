{
  boot.initrd.availableKernelModules = ["sky2"];

  firmware = {
    file = ./firmware.txt;
    wifi = true;
  };

  machine = {
    laptop = true;
    watchdog = true;
  };
}
