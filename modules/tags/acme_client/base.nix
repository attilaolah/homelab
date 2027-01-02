{deployAccount}: {
  config,
  inputs,
  lib,
  pkgs,
  utils,
  ...
}: let
  pki = import (inputs.self + /modules/lib/pki.nix);
  machineData = import (inputs.self + /inventory/data.nix);

  acmeHosts = builtins.sort builtins.lessThan (builtins.attrNames config.homelab.acme.hosts);
  commonName = config.homelab.node.fqdn;
  state = pki.acme.dir;
  isAcmeServer = builtins.elem config.networking.hostName (machineData.tags.acme or []);
in {
  options.homelab.acme.additionalDnsNames = lib.mkOption {
    type = lib.types.listOf (lib.types.strMatching "[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?");
    default = [];
    description = "Additional DNS names to include in the host TLS certificate.";
  };

  config = lib.mkMerge [
    (lib.mkIf (builtins.elem config.networking.hostName (machineData.tags.valkey or [])) {
      homelab.acme.additionalDnsNames = ["valkey.svc"];
    })

    (lib.mkIf deployAccount {
      clan.core.vars.generators.acme-accounts = {
        files =
          lib.listToAttrs
          (lib.flatten (map (acmeHost: [
              {
                name = "${acmeHost}-account.json";
                value = {
                  secret = true;
                  deploy = true;
                };
              }
              {
                name = "${acmeHost}-account.key";
                value = {
                  secret = true;
                  deploy = true;
                };
              }
            ])
            acmeHosts));
        script =
          lib.concatMapStringsSep "\n" (acmeHost: ''
            touch "$out/${acmeHost}-account.json" "$out/${acmeHost}-account.key"
          '')
          acmeHosts;
      };
    })

    {
      networking.firewall.extraInputRules =
        lib.concatMapStringsSep "\n" (machine: ''
          ip saddr ${machineData.machines.${machine}.ip} tcp dport 443 accept
        '')
        (machineData.tags.acme or []);

      systemd = {
        tmpfiles.rules = [
          "d ${state} 0700 root root - -"
        ];

        services.issue-tls-certificate = let
          after =
            [
              "network-online.target"
              "systemd-tmpfiles-setup.service"
            ]
            ++ lib.optional isAcmeServer "step-ca-proxy.socket";
        in {
          inherit after;
          description = "Issue short-lived TLS certificate from ACME";
          wants = after;
          wantedBy = lib.optional deployAccount "multi-user.target";

          serviceConfig = {
            Type = "oneshot";
            UMask = "0077";
            PrivateTmp = true;
            Environment =
              (import (inputs.self + /modules/lib/systemd.nix) {inherit lib utils;} {
                ACME_HOSTS = lib.concatStringsSep " " acmeHosts;
                ACME_DOMAIN = config.homelab.node.domain;
                ACME_PORT = pki.acme.port;
                ACME_ACCOUNT = "root@${commonName}";
                ACME_COMMON_NAME = commonName;
                ACME_ADDITIONAL_DNS_NAMES = lib.concatStringsSep " " config.homelab.acme.additionalDnsNames;
                ACME_LAN_IP = config.homelab.lan.ip4;
                ACME_STATE = state;
                ACME_TLS = pki.tls.dir;
                ACME_TLS_CERTIFICATE = pki.tls.crt;
                ACME_TLS_KEY = pki.tls.key;
                DEPLOY_ACCOUNT =
                  if deployAccount
                  then "1"
                  else "0";
              })
              ++ lib.optionals deployAccount (lib.flatten (map (acmeHost: [
                  "ACME_ACCOUNT_JSON_${acmeHost}=${config.clan.core.vars.generators.acme-accounts.files."${acmeHost}-account.json".path}"
                  "ACME_ACCOUNT_KEY_${acmeHost}=${config.clan.core.vars.generators.acme-accounts.files."${acmeHost}-account.key".path}"
                ])
                acmeHosts));
            ExecStart = lib.getExe (pkgs.writeShellApplication {
              name = "issue-tls-certificate";
              runtimeInputs = with pkgs; [coreutils lego];
              text = builtins.readFile ./issue_tls_certificate.sh;
            });
          };
        };

        timers = lib.mkIf deployAccount {
          issue-tls-certificate = {
            description = "Refresh short-lived TLS certificate";
            wantedBy = ["timers.target"];
            timerConfig = {
              OnBootSec = "5min";
              OnUnitActiveSec = "2d";
              RandomizedDelaySec = "1h";
              Persistent = true;
            };
          };
        };
      };
    }
  ];
}
