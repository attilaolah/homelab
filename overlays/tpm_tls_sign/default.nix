{
  clan-core,
  intermediateCaExt,
  machineData,
}: final: prev: let
  pki = import ../../modules/lib/pki.nix;
  template = import ../../modules/lib/template.nix;
  # This is used only by the explicit signing command, not by a vars generator.
  extensions = final.writeText "intermediate_ca.ext" (template intermediateCaExt {
    lanNetwork = machineData.lan.address 0;
  });
  machinesJson = final.writeText "tpm-tls-sign-machines.json" (
    builtins.toJSON (final.lib.mapAttrs (_: machine: machine.ip) machineData.machines)
  );
in
  prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
    tpm-tls-sign = final.writeShellApplication {
      name = "tpm-tls-sign";
      runtimeEnv.SOPS_GPG_EXEC = final.lib.getExe final.gnupg_25_experimental;
      runtimeInputs =
        [clan-core.packages.${final.stdenv.hostPlatform.system}.clan-cli]
        ++ (with final; [
          coreutils
          gitMinimal
          jq
          openssh
          openssl
        ]);
      text = template ./sign.sh {
        clusterCaCertificateFile = pki.cluster.ca.crt;
        clusterCaGenerator = pki.cluster.ca.gen;
        clusterCaKeyFile = pki.cluster.ca.key;
        intermediateCaExt = "${extensions}";
        machinesJson = "${machinesJson}";
        tpmCaCertificateFile = builtins.baseNameOf pki.tpm.ca.crt;
        tpmCaCsr = pki.tpm.ca.csr;
        tpmCaCsrFile = builtins.baseNameOf pki.tpm.ca.csr;
        tpmCaKey = pki.tpm.ca.key;
        tpmCaKeyFile = builtins.baseNameOf pki.tpm.ca.key;
        tpmCaSerialFile = "ca.srl";
        tpmGenerator = "tpm";
      };
    };
  }
