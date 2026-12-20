import ../../modules/disko.nix {
  device = "ata-16GB_SATA_Flash_Drive_B0614428000700000271";
  main = "996c9b1570134a7184ea0d3333e9e464";
  luks = true;
  pbkdfMemory = 524288;
}
