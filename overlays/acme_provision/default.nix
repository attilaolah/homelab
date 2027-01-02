{
  clan-core,
  domain,
  machineData,
}: final: prev: let
  pki = import ../../modules/lib/pki.nix;
  template = import ../../modules/lib/template.nix;
  machinesJson = final.writeText "acme-provision-machines.json" (
    builtins.toJSON (final.lib.mapAttrs (_: machine: machine.ip) machineData.machines)
  );
in
  prev.lib.optionalAttrs prev.stdenv.hostPlatform.isLinux {
    acme-provision = final.writeShellApplication {
      name = "acme-provision";
      runtimeEnv.SOPS_GPG_EXEC = final.lib.getExe final.gnupg_25_experimental;
      runtimeInputs =
        [clan-core.packages.${final.stdenv.hostPlatform.system}.clan-cli]
        ++ (with final; [
          coreutils
          gitMinimal
          jq
          openssh
        ]);
      text = template ./provision.sh {
        acmeDirectory = pki.acme.dir;
        acmeHostsEscaped = final.lib.escapeShellArgs (builtins.sort builtins.lessThan (machineData.tags.acme or []));
        acmePort = toString pki.acme.port;
        backupAccount = builtins.readFile ./backup_account.sh;
        issueCertificate = builtins.readFile ./issue_certificate.sh;
        machinesJson = "${machinesJson}";
        nodeDomain = "${machineData.node.subdomain}.${domain}";
        restoreAccount = builtins.readFile ./restore_account.sh;
        stepPath = pki.step.dir;
      };
    };
  }
