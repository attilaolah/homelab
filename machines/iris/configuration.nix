{
  boot.initrd.availableKernelModules = ["e1000e"];

  firmware.file = ./firmware.txt;

  machine = {
    tpm = "1.2";
    watchdog = true;
  };
}
