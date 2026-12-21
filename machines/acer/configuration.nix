{
  boot.initrd.availableKernelModules = [
    "asix"
    "ax88179_178a"
    "ax88796b"
    "xhci_pci"
  ];

  firmware = {
    file = ./firmware.txt;
    wifi = true;
  };

  machine = {
    laptop = true;
    tpm = "1.2";
    watchdog = true;
  };
}
