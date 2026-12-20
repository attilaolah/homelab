{
  imports = [../../modules/firmware.nix];

  boot.initrd.availableKernelModules = [
    "ax88179_178a"
    "xhci_pci"
  ];

  firmware = {
    file = ./firmware.txt;
    wifi = true;
  };
}
