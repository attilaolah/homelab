{
  config,
  lib,
  pki,
  pkgs,
}: let
  pkcs11 = import ./pkcs11.nix {inherit lib pkgs;};

  tpm = pki.tpm.dir;
  crt = builtins.baseNameOf pki.tpm.ca.crt;
  key = builtins.baseNameOf pki.tpm.ca.key;
  commonName = "${config.networking.hostName}.node.${config.networking.domain}";
in {
  inherit commonName crt key pkcs11 pki tpm;

  # Shared Smallstep ACME endpoint settings.
  port = pki.acme.port;
  stepPath = pki.step.dir;

  opensslConf = pkgs.replaceVars ./templates/openssl.cnf.in {
    pkcs11Engine = "${pkgs.libp11}/lib/engines/pkcs11.so";
    pkcs11Module = pkcs11.modulePath;
  };
  simpleTpmPk11Conf = pkgs.writeText "simple_tpm_pk11.conf" "key ${tpm}/${key}\n";
}
