{
  coreutils,
  systemd,
  util-linux,
  writeShellApplication,
  runtimeDir,
  template,
}:
writeShellApplication {
  name = "tang-wipe";
  runtimeInputs = [coreutils systemd util-linux];
  text = template ./tang_wipe.sh {
    inherit runtimeDir;
  };
}
