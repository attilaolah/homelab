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

  port = common.port;
  listenAddress = "${config.homelab.lan.ip4}:${toString port}";
  socketDir = "/run/pocket-id";
  socketPath = "${socketDir}/pocket-id.sock";

  caddyHosts = machineData.tags.caddy or [];
  caddyIps = map (machine: machineData.machines.${machine}.ip) caddyHosts;
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  maxmindFile = config.clan.core.vars.generators.maxmind.files."license-key";

  stunnelConf = pkgs.writeText "pocket-id-stunnel.conf" (
    ''
      foreground = yes
      pid =
      debug = notice

      [pocket-id]
      accept = ${listenAddress}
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
    lib.concatMapStrings (ip: ''
      ip saddr ${ip} tcp dport ${toString port} accept
    '')
    caddyIps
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
      UNIX_SOCKET = socketPath;
      UNIX_SOCKET_MODE = "0660";
      ANALYTICS_DISABLED = true;
      VERSION_CHECK_DISABLED = true;
    };
  };

  systemd = {
    tmpfiles.rules = [
      "d ${socketDir} 0755 ${config.services.pocket-id.user} ${config.services.pocket-id.group} - -"
    ];

    services = {
      pocket-id = {
        after = ["systemd-tmpfiles-setup.service"];
        requires = ["systemd-tmpfiles-setup.service"];
        serviceConfig = {
          Type = lib.mkForce "notify";
          ReadWritePaths = [socketDir];
        };
      };

      pocket-id-tls = {
        description = "mTLS terminator for Pocket ID";
        wantedBy = ["multi-user.target"];
        after = [
          "network-online.target"
          "issue-tls-certificate.service"
          "pocket-id.service"
        ];
        wants = [
          "network-online.target"
          "pocket-id.service"
        ];
        # Keep retrying if the internal TLS certificate is not yet on disk at boot.
        unitConfig.StartLimitIntervalSec = 0;

        serviceConfig = {
          Type = "simple";
          DynamicUser = true;
          SupplementaryGroups = [
            "tls"
            config.services.pocket-id.group
          ];
          ExecStart = "${lib.getExe pkgs.stunnel} ${stunnelConf}";
          ExecReload = "${lib.getExe' pkgs.coreutils "kill"} -HUP $MAINPID";
          Restart = "on-failure";
          RestartSec = "10s";

          # Hardening
          AmbientCapabilities = "";
          CapabilityBoundingSet = "";
          IPAddressDeny = "any";
          IPAddressAllow = caddyIps;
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

      issue-tls-certificate.serviceConfig.ExecStartPost = [
        "${lib.getExe' pkgs.systemd "systemctl"} --no-block try-reload-or-restart pocket-id-tls.service"
      ];
    };
  };
}
