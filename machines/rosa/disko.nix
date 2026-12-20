import ../../modules/disko.nix {
  device = "ata-WDC_WD3200BEVT-60ZCT1_WD-WXF0A5931095";
  main = "ed498af08e854cc781dbade211524a6b";
  luks = true;
  pbkdfMemory = 262144;
}
