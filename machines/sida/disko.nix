import ../../modules/disko.nix {
  device = "ata-Hitachi_HTS723232A7A364_E3834563C6RLRM";
  main = "095139d3bc674803b741949a820d0492";
  luks = true;
  pbkdfMemory = 262144;
}
