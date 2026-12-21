{
  boot.initrd.availableKernelModules = ["r8169"];

  firmware.file = ./firmware.txt;

  machine = {
    tpm = "1.2";
    watchdog = true;
  };
}
