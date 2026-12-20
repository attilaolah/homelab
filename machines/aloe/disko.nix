import ../../modules/disko.nix {
  device = "ata-8GB_SATA_Flash_Drive_4E15075A05B800015799";
  main = "010349ed7e9d40b29182c69652220f56";
  luks = true;
  pbkdfMemory = 262144;
}
