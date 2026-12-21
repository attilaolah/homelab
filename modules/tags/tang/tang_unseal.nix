{
  coreutils,
  gnutar,
  jose,
  systemd,
  tpm-tools,
  util-linux,
  writeShellApplication,
  keySealed,
  keysJwe,
  runtimeDir,
  template,
}:
writeShellApplication {
  name = "tang-unseal";
  runtimeInputs = [coreutils gnutar jose systemd tpm-tools util-linux];
  text = template ./tang_unseal.sh {
    inherit keySealed keysJwe runtimeDir;
  };
}
