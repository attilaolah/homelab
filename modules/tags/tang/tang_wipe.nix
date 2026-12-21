{
  coreutils,
  util-linux,
  writeShellApplication,
  runtimeDir,
  template,
}:
writeShellApplication {
  name = "tang-wipe";
  runtimeInputs = [coreutils util-linux];
  text = template ./tang_wipe.sh {
    inherit runtimeDir;
  };
}
