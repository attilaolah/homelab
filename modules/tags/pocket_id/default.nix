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
  socket = rec {
    dir = "/run/pocket-id";
    path = "${dir}/pocket-id.sock";
  };

  caddy = rec {
    hosts = machineData.tags.caddy or [];
    ips = map (machine: machineData.machines.${machine}.ip) hosts;
  };
  postgres = rec {
    hosts = machineData.tags.postgres or [];
    addresses = lib.concatMapStringsSep "," (machine: "${machine}.${config.homelab.node.domain}:5432") hosts;
    passFile = "/run/pocket-id-db/pgpass";
    uri = "postgresql://pocket_id@${addresses}/pocket_id?target_session_attrs=read-write&sslmode=verify-full&sslrootcert=${caFile.path}&sslcert=${pki.tls.crt}&sslkey=${pki.tls.key}";
    makePassFile = pkgs.writeShellScript "pocket-id-pgpass" (builtins.readFile ./write_pgpass.sh);
  };
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  maxmindFile = config.clan.core.vars.generators.maxmind.files."license-key";
  s3Files = config.clan.core.vars.generators.pocket-id-s3.files;

  stunnelConf = pkgs.writeText "pocket-id-stunnel.conf" (
    ''
      foreground = yes
      pid =
      debug = notice

      [pocket-id]
      accept = ${listenAddress}
      connect = ${socket.path}
      cert = ${pki.tls.crt}
      key = ${pki.tls.key}
      CAfile = ${caFile.path}
      verifyChain = yes
      sslVersionMin = TLSv1.3
    ''
    + lib.concatMapStrings (machine: ''
      checkHost = ${machine}.${config.homelab.node.domain}
    '')
    caddy.hosts
  );
in {
  config = {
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
        assertion = caddy.hosts != [];
        message = "The pocket_id tag requires at least one host tagged with caddy for mTLS client allowlisting.";
      }
      {
        assertion = postgres.hosts != [];
        message = "Pocket ID PostgreSQL requires at least one postgres host.";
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

      # Separate from the encryption key: regenerating it invalidates the database login.
      pocket-id-postgres = {
        share = true;
        files = {
          password = {
            secret = true;
            deploy = true;
          };
        };
        runtimeInputs = with pkgs; [coreutils openssl];
        script = ''
          openssl rand -hex 32 | tr -d '\n' > "$out/password"
        '';
      };

      # Garage creates the key pair; import it rather than generating unrelated values.
      pocket-id-s3 = {
        prompts = {
          access-key-id = {
            type = "hidden";
            persist = true;
            description = "Garage access key ID";
          };
          secret-key = {
            type = "hidden";
            persist = true;
            description = "Garage secret access key";
          };
        };
        files = {
          access-key-id = {
            secret = true;
            deploy = true;
          };
          secret-key = {
            secret = true;
            deploy = true;
          };
        };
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
      caddy.ips
      + ''
        tcp dport ${toString port} drop
      '';

    environment.systemPackages = [config.services.pocket-id.package];

    services.pocket-id = {
      enable = true;
      credentials = {
        ENCRYPTION_KEY = config.clan.core.vars.generators.pocket-id.files."encryption-key".path;
        MAXMIND_LICENSE_KEY = maxmindFile.path;
        S3_ACCESS_KEY_ID = s3Files.access-key-id.path;
        S3_SECRET_ACCESS_KEY = s3Files.secret-key.path;
      };
      settings = {
        APP_URL = "https://${common.subdomain}.${domain}";
        TRUST_PROXY = true;
        UNIX_SOCKET = socket.path;
        UNIX_SOCKET_MODE = "0660";
        ANALYTICS_DISABLED = true;
        VERSION_CHECK_DISABLED = true;
        DB_CONNECTION_STRING = postgres.uri;
        FILE_BACKEND = "s3";
        S3_BUCKET = "pocket-id";
        S3_REGION = "garage";
        S3_ENDPOINT = "https://sida.node.dorn.haus:3900";
        S3_FORCE_PATH_STYLE = true;
      };
    };

    systemd = {
      tmpfiles.rules = [
        "d ${socket.dir} 0755 ${config.services.pocket-id.user} ${config.services.pocket-id.group} - -"
      ];

      services = {
        pocket-id = {
          after = ["systemd-tmpfiles-setup.service" "network-online.target" "issue-tls-certificate.service"];
          wants = ["network-online.target"];
          # Do not pull in the oneshot issuer on each start: its renewal hook
          # restarts this service, and an ACME outage must not block a usable certificate.
          requires = ["systemd-tmpfiles-setup.service"];
          environment = {PGPASSFILE = postgres.passFile;};
          serviceConfig = {
            Type = lib.mkForce "notify";
            ReadWritePaths = [socket.dir];
            SupplementaryGroups = ["tls"];
            RuntimeDirectory = "pocket-id-db";
            RuntimeDirectoryMode = "0700";
            LoadCredential = ["postgres-password:${config.clan.core.vars.generators.pocket-id-postgres.files.password.path}"];
            ExecStartPre = "${postgres.makePassFile} ${postgres.passFile}";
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
            IPAddressAllow = caddy.ips;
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
            ReadWritePaths = [socket.dir];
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
          (lib.getExe (pkgs.writeShellApplication {
            name = "restart-pocket-id-tls-client";
            runtimeInputs = [pkgs.systemd];
            text = builtins.readFile ./restart_pocket_id.sh;
          }))
        ];
      };
    };
  };
}
