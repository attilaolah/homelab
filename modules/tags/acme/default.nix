{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  pki = import (inputs.self + /modules/lib/pki.nix);
  common = import ./common.nix {inherit config lib pkgs pki;};
  machineData = import (inputs.self + /inventory/data.nix);
  template = import (inputs.self + /modules/lib/template.nix);

  inherit (config.clan.core.vars.generators.tpm) files;
  dbPath = "${common.stepPath}/db";
  backendAddress = "127.0.0.1:${toString (common.port + 1)}";
in {
  assertions = [
    {
      assertion = config.machine.tpm == "1.2";
      message = "The acme tag requires machine.tpm = \"1.2\".";
    }
  ];

  clan.core.vars.generators.tpm.files = {
    "${common.key}" = {
      secret = true;
      deploy = true;
    };
    "${common.crt}" = {
      secret = false;
      deploy = false;
    };
  };

  networking.firewall.extraInputRules =
    lib.concatMapStrings (machine: ''
      ip saddr ${machineData.machines.${machine}.ip} tcp dport ${toString common.port} accept
    '')
    (lib.unique (
      (machineData.tags.acme or [])
      ++ (machineData.tags.acme_client or [])
      ++ (machineData.tags.acme_client_bootstrap or [])
    ))
    + ''
      tcp dport ${toString common.port} drop
    '';

  systemd = {
    tmpfiles.rules =
      [
        "d ${common.tpm} 0700 root root - -"
        "L+ ${common.tpm}/${common.key} - - - - ${files.${common.key}.path}"
        "r ${pki.tpm.ca.csr}"
        "d ${common.stepPath} 0700 root root - -"
        "d ${dbPath} 0700 root root - -"
      ]
      ++ lib.optional files.${common.crt}.exists
      "L+ ${common.tpm}/${common.crt} - - - - ${files.${common.crt}.path}";

    services = {
      step-ca-acme = let
        after = [
          "tcsd.service"
          "systemd-tmpfiles-setup.service"
        ];
      in {
        inherit after;
        description = "Step CA ACME service";
        wants = after;
        path = with pkgs; [step-ca step-cli step-kms-plugin];
        unitConfig.StopWhenUnneeded = true;

        environment = {
          HOME = common.tpm;
          SIMPLE_TPM_PK11_CONFIG = common.simpleTpmPk11Conf;
          STEPPATH = common.stepPath;
        };

        serviceConfig = {
          Type = "simple";
          StateDirectory = "step-ca";
          StateDirectoryMode = "0700";
          ExecStart = "${lib.getExe pkgs.step-ca} ${
            (pkgs.formats.json {}).generate "step-ca.json" {
              root = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt}.path;
              crt = "${common.tpm}/${common.crt}";
              key = common.pkcs11.key;
              address = backendAddress;
              dnsNames = [
                common.commonName
                config.homelab.lan.ip4
              ];
              logger.format = "text";
              db = {
                type = "badgerv2";
                dataSource = dbPath;
              };
              authority.provisioners = [
                {
                  type = "ACME";
                  name = "internal";
                  # Omit CN so step-ca issues RFC 5280 SAN-only certificates
                  # (empty Subject + critical SAN).
                  forceCN = false;
                  requireEAB = true;
                  claims = {
                    defaultTLSCertDuration = "192h";
                    maxTLSCertDuration = "192h";
                  };
                }
              ];
              kms = {
                type = "pkcs11";
                uri = common.pkcs11.kms;
              };
            }
          }";
          Restart = "on-failure";
          RestartSec = "10s";
        };
      };

      step-ca-proxy = let
        after = [
          "step-ca-acme.service"
          "step-ca-proxy.socket"
        ];
      in {
        inherit after;
        description = "Socket-activated proxy to Step CA ACME backend";
        wants = after;
        requires = after;

        serviceConfig = {
          Type = "notify";
          ExecStartPre = lib.getExe (pkgs.writeShellApplication {
            name = "wait-step-ca-backend";
            runtimeInputs = with pkgs; [coreutils netcat-openbsd];
            text = template ./wait_backend.sh {
              inherit backendAddress;
              backendPort = toString (common.port + 1);
            };
          });
          ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd --exit-idle-time=2min ${backendAddress}";
        };
      };
    };

    sockets.step-ca-proxy = {
      description = "Socket activation for Step CA ACME endpoint";
      wantedBy = ["sockets.target"];
      listenStreams = [(toString common.port)];
      socketConfig.Accept = false;
    };
  };

  environment.systemPackages = [
    inputs.acme-eab.packages.${pkgs.stdenv.hostPlatform.system}.acme-eab
  ];
}
