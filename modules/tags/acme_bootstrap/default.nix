{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  pki = import (inputs.self + /modules/lib/pki.nix);
  common = import ../acme/common.nix {inherit config lib pkgs pki;};
  template = import (inputs.self + /modules/lib/template.nix);
in {
  assertions = [
    {
      assertion = config.machine.tpm == "1.2";
      message = "The acme_bootstrap tag requires machine.tpm = \"1.2\".";
    }
  ];

  systemd.tmpfiles.rules = [
    "d ${common.tpm} 0700 root root - -"
  ];

  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "tpm-tls-bootstrap";
      runtimeInputs = with pkgs; [coreutils openssl simple-tpm-pk11];
      text = template ./tpm_tls_bootstrap.sh {
        inherit (common) commonName;
        opensslConf = "${common.opensslConf}";
        pkcs11OpenSslUri = common.pkcs11.openSslUri;
        simpleTpmPk11Conf = "${common.simpleTpmPk11Conf}";
        tpmCaCsr = pki.tpm.ca.csr;
        tpmCaKey = pki.tpm.ca.key;
        tpmDirectory = common.tpm;
      };
    })
  ];
}
