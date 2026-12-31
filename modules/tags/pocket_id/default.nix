{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inherit (config.networking) domain hostName;

  common = import ./common.nix;
  machineData = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  template = import (inputs.self + /modules/lib/template.nix);

  port = common.port;
  tlsPort = port + 1;
  tlsAddress = "127.0.0.1:${toString tlsPort}";
  socketDir = "/run/pocket-id";
  socketPath = "${socketDir}/pocket-id.sock";

  caddyHosts = machineData.tags.caddy or [];
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  maxmindFile = config.clan.core.vars.generators.maxmind.files."license-key";

  stunnelConf = pkgs.writeText "pocket-id-stunnel.conf" (
    ''
      foreground = yes
      pid =
      debug = notice

      [pocket-id]
      accept = ${tlsAddress}
      connect = ${socketPath}
      cert = ${pki.tls.crt}
      key = ${pki.tls.key}
      CAfile = ${caFile.path}
      verifyChain = yes
      sslVersionMin = TLSv1.3
    ''
    + lib.concatMapStrings (machine: ''
      checkHost = ${machine}.${config.homelab.node.domain}
    '')
    caddyHosts
  );
in {
  assertions = [
    {
      assertion = builtins.elem hostName (machineData.tags.acme_client or []);
      message = "The pocket_id tag requires this host to also be tagged with acme_client.";
    }
    {
      assertion = caFile.exists;
      message = "The pocket_id tag requires the shared ${pki.cluster.ca.gen} root CA certificate to exist.";
    }
    {
      assertion = caddyHosts != [];
      message = "The pocket_id tag requires at least one host tagged with caddy for mTLS client allowlisting.";
    }
  ];

  clan.core.vars.generators = {
    # Per-machine Pocket ID encryption key encrypted to this host via Clan SOPS.
    pocket-id = {
      files."encryption-key" = {
        secret = true;
        deploy = true;
      };
      runtimeInputs = with pkgs; [coreutils openssl];
      script = ''
        openssl rand -base64 32 | tr -d '\n' > "$out/encryption-key"
      '';
    };

    # Shared MaxMind license key for GeoLite2 City downloads; deployed only to hosts that reference it.
    maxmind = {
      share = true;
      prompts."license-key" = {
        type = "hidden";
        persist = true;
        description = "MaxMind license key for GeoLite2 City database downloads";
      };
      files."license-key" = {
        secret = true;
        deploy = true;
      };
    };
  };

  networking.firewall.extraInputRules =
    lib.concatMapStrings (machine: ''
      ip saddr ${machineData.machines.${machine}.ip} tcp dport ${toString port} accept
    '')
    caddyHosts
    + ''
      tcp dport ${toString port} drop
    '';

  environment.systemPackages = [config.services.pocket-id.package];

  services.pocket-id = {
    enable = true;
    credentials = {
      ENCRYPTION_KEY = config.clan.core.vars.generators.pocket-id.files."encryption-key".path;
      MAXMIND_LICENSE_KEY = maxmindFile.path;
    };
    settings = {
      APP_URL = "https://${common.subdomain}.${domain}";
      TRUST_PROXY = true;
      SYSTEMD_SOCKET = true;
      ANALYTICS_DISABLED = true;
      VERSION_CHECK_DISABLED = true;
    };
  };

  systemd = {
    sockets = {
      pocket-id = {
        description = "Private Unix socket for Pocket ID";
        wantedBy = ["sockets.target"];
        socketConfig = {
          ListenStream = [socketPath];
          DirectoryMode = "0755";
          SocketUser = config.services.pocket-id.user;
          SocketGroup = config.services.pocket-id.group;
          SocketMode = "0660";
          Accept = false;
        };
      };

      pocket-id-proxy = {
        description = "Socket activation for Pocket ID mTLS endpoint";
        wantedBy = ["sockets.target"];
        socketConfig = {
          ListenStream = ["${config.homelab.lan.ip4}:${toString port}"];
          FreeBind = true;
          Accept = false;
        };
      };
    };

    services = {
      pocket-id = {
        wantedBy = lib.mkForce [];
        requires = ["pocket-id.socket"];
        after = ["pocket-id.socket"];
        unitConfig.StopWhenUnneeded = true;
        serviceConfig = {
          Type = lib.mkForce "notify";
          Restart = lib.mkForce "on-failure";
        };
      };

      pocket-id-ensure-tls-cert = {
        description = "Ensure a usable internal TLS certificate exists for Pocket ID";
        after = ["issue-tls-certificate.service"];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe (pkgs.writeShellApplication {
            name = "ensure-pocket-id-tls-cert";
            runtimeInputs = with pkgs; [openssl systemd];
            text = template ./ensure_tls_cert.sh {
              tlsCert = pki.tls.crt;
              tlsKey = pki.tls.key;
            };
          });
        };
      };

      pocket-id-tls = {
        description = "mTLS terminator for Pocket ID";
        after = [
          "issue-tls-certificate.service"
          "pocket-id-ensure-tls-cert.service"
          "pocket-id.socket"
        ];
        wants = ["pocket-id-ensure-tls-cert.service"];
        requires = [
          "pocket-id.socket"
          "pocket-id.service"
        ];
        unitConfig.StopWhenUnneeded = true;

        serviceConfig = {
          Type = "simple";
          DynamicUser = true;
          SupplementaryGroups = [
            "tls"
            config.services.pocket-id.group
          ];
          ExecStart = "${lib.getExe pkgs.stunnel} ${stunnelConf}";
          ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
          Restart = "on-failure";
          RestartSec = "5s";

          # Hardening
          AmbientCapabilities = "";
          CapabilityBoundingSet = "";
          IPAddressDeny = "any";
          IPAddressAllow = ["127.0.0.1"];
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectSystem = "strict";
          ReadWritePaths = [socketDir];
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_UNIX"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          UMask = "0077";
        };
      };

      pocket-id-proxy = let
        after = [
          "pocket-id-tls.service"
          "pocket-id-proxy.socket"
        ];
      in {
        inherit after;
        description = "Socket-activated proxy to Pocket ID mTLS endpoint";
        wants = after;
        requires = after;

        serviceConfig = {
          Type = "notify";
          DynamicUser = true;
          NoNewPrivileges = true;
          PrivateTmp = true;
          ExecStartPre = lib.getExe (pkgs.writeShellApplication {
            name = "wait-pocket-id-tls";
            runtimeInputs = with pkgs; [coreutils netcat-openbsd];
            text = template ./wait_backend.sh {
              inherit tlsAddress;
              tlsPort = toString tlsPort;
            };
          });
          ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd --exit-idle-time=10min ${tlsAddress}";
        };
      };

      issue-tls-certificate.serviceConfig.ExecStartPost = [
        (lib.getExe (pkgs.writeShellApplication {
          name = "reload-pocket-id-tls";
          runtimeInputs = [pkgs.systemd];
          text = ''
            if systemctl is-active --quiet pocket-id-tls.service; then
              exec systemctl --no-block reload pocket-id-tls.service
            fi
          '';
        }))
      ];
    };
  };
}
