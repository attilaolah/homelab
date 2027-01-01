{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inherit (config.networking) hostName;

  machineData = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  template = import (inputs.self + /modules/lib/template.nix);

  pgPort = 5432;
  restApiPort = 8008;
  etcdClientPort = 2379;
  lanSubnet = "192.168.1.0/24";
  socketDir = "/run/postgresql";
  restApiUser = "patroni";
  etcdPatroniUser = "patroni";
  watchdogDevice = "/dev/watchdog_patroni";

  etcdHosts = machineData.tags.etcd or [];
  postgresHosts = machineData.tags.postgres or [];
  nodeDomain = config.homelab.node.domain;
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  pgVars = config.clan.core.vars.generators.postgres.files;
  patroniVars = config.clan.core.vars.generators.patroni.files;
  etcdVars = config.clan.core.vars.generators.etcd.files;

  # Wrapper that supplies the root-only Patroni REST API and etcd RBAC
  # credentials to patronictl without exposing them to unprivileged users in
  # group `tls`.
  patronictlWrapper = pkgs.writeShellApplication {
    name = "patronictl";
    text = template ./patronictl.sh {
      inherit restApiUser etcdPatroniUser;
      restApiPasswordFile = patroniVars."restapi-password".path;
      etcdPatroniPasswordFile = etcdVars."patroni-password".path;
      patroniBin = "${pkgs.patroni}/bin";
    };
  };

  # Prefer iris as primary and acer as secondary on leader election.
  failoverPriority =
    if hostName == "iris"
    then 100
    else 50;
in {
  assertions = [
    {
      assertion = builtins.elem hostName (machineData.tags.acme_client or []);
      message = "The postgres tag requires this host to also be tagged with acme_client.";
    }
    {
      assertion = caFile.exists;
      message = "The postgres tag requires the shared ${pki.cluster.ca.gen} root CA certificate to exist.";
    }
    {
      assertion = builtins.elem hostName etcdHosts;
      message = "The postgres tag requires this host to also be tagged with etcd.";
    }
    {
      assertion = etcdHosts != [];
      message = "The postgres tag requires at least one host tagged with etcd.";
    }
  ];

  # Shared only by postgres-tagged hosts (iris, acer); encrypted with Clan SOPS.
  clan.core.vars.generators = {
    postgres = {
      share = true;
      files = {
        "superuser-password" = {
          secret = true;
          deploy = true;
        };
        "replication-password" = {
          secret = true;
          deploy = true;
        };
      };
      runtimeInputs = with pkgs; [coreutils openssl];
      script = ''
        openssl rand -base64 32 | tr -d '\n' > "$out/superuser-password"
        openssl rand -base64 32 | tr -d '\n' > "$out/replication-password"
      '';
    };

    patroni = {
      share = true;
      files."restapi-password" = {
        secret = true;
        deploy = true;
      };
      runtimeInputs = with pkgs; [coreutils openssl];
      script = ''
        openssl rand -base64 32 | tr -d '\n' > "$out/restapi-password"
      '';
    };
  };

  networking.firewall.extraInputRules =
    ''
      ip saddr ${lanSubnet} tcp dport ${toString pgPort} accept
      tcp dport ${toString pgPort} drop
    ''
    + lib.concatMapStrings (machine: ''
      ip saddr ${machineData.machines.${machine}.ip} tcp dport ${toString restApiPort} accept
    '')
    postgresHosts
    + ''
      tcp dport ${toString restApiPort} drop
    '';

  services.patroni = {
    enable = true;
    postgresqlPackage = pkgs.postgresql_19;
    postgresqlPort = pgPort;
    inherit restApiPort;
    scope = "locker";
    name = hostName;
    nodeIp = config.homelab.lan.ip4;
    otherNodesIps = map (machine: machineData.machines.${machine}.ip) (
      builtins.filter (machine: machine != hostName) postgresHosts
    );
    # NixOS's softwareWatchdog option hardcodes /dev/watchdog, which aliases
    # /dev/watchdog0 (already held by systemd's hardware watchdog). Instead,
    # patroni-watchdog.service loads softdog after udev settles and exposes it
    # at /dev/watchdog_patroni.
    softwareWatchdog = false;

    environmentFiles = {
      PATRONI_SUPERUSER_PASSWORD = "/run/credentials/patroni.service/superuser-password";
      PATRONI_REPLICATION_PASSWORD = "/run/credentials/patroni.service/replication-password";
      PATRONI_REWIND_PASSWORD = "/run/credentials/patroni.service/superuser-password";
      PATRONI_RESTAPI_PASSWORD = "/run/credentials/patroni.service/restapi-password";
      PATRONI_ETCD3_PASSWORD = "/run/credentials/patroni.service/etcd-patroni-password";
    };

    settings = {
      restapi = {
        connect_address = lib.mkForce "${config.homelab.node.fqdn}:${toString restApiPort}";
        certfile = pki.tls.crt;
        keyfile = pki.tls.key;
        cafile = caFile.path;
        verify_client = "required";
      };

      ctl = {
        insecure = false;
        cacert = caFile.path;
        certfile = pki.tls.crt;
        keyfile = pki.tls.key;
      };

      etcd3 = {
        protocol = "https";
        hosts = map (machine: "${machine}.${nodeDomain}:${toString etcdClientPort}") etcdHosts;
        cacert = caFile.path;
        cert = pki.tls.crt;
        key = pki.tls.key;
      };

      bootstrap = {
        dcs = {
          ttl = 30;
          loop_wait = 10;
          retry_timeout = 10;
          synchronous_mode = true;
          synchronous_mode_strict = false;
          synchronous_node_count = 1;
          postgresql = {
            use_pg_rewind = true;
            use_slots = true;
            parameters = {
              password_encryption = "scram-sha-256";
              wal_level = "replica";
              wal_log_hints = "on";
              max_wal_senders = 5;
              max_replication_slots = 5;
              max_connections = 100;
            };
            pg_hba =
              [
                "local all all trust"
                "hostnossl all all all reject"
                "hostnossl replication all all reject"
              ]
              ++ map (machine: "hostssl replication replicator ${machineData.machines.${machine}.ip}/32 scram-sha-256 clientcert=verify-ca") postgresHosts
              ++ [
                "hostssl all all ${lanSubnet} scram-sha-256 clientcert=verify-ca"
              ];
          };
        };

        initdb = [
          {encoding = "UTF8";}
          "data-checksums"
        ];
      };

      postgresql = {
        connect_address = lib.mkForce "${config.homelab.node.fqdn}:${toString pgPort}";
        use_unix_socket = true;
        authentication = {
          superuser = {
            username = "postgres";
          };
          replication = {
            username = "replicator";
            sslmode = "verify-full";
            sslrootcert = caFile.path;
            sslcert = pki.tls.crt;
            sslkey = pki.tls.key;
          };
          rewind = {
            username = "postgres";
            sslmode = "verify-full";
            sslrootcert = caFile.path;
            sslcert = pki.tls.crt;
            sslkey = pki.tls.key;
          };
        };
        parameters = {
          unix_socket_directories = socketDir;
          unix_socket_permissions = "0770";
          ssl = "on";
          ssl_min_protocol_version = "TLSv1.3";
          ssl_ca_file = caFile.path;
          ssl_cert_file = pki.tls.crt;
          ssl_key_file = pki.tls.key;
        };
      };

      watchdog = {
        mode = "required";
        device = watchdogDevice;
        safety_margin = 5;
      };

      tags.failover_priority = failoverPriority;
    };
  };

  # Give Patroni its own softdog device node so it never contends with
  # systemd's hardware watchdog (/dev/watchdog0).
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="watchdog", ATTR{identity}=="Software Watchdog", OWNER="${config.services.patroni.user}", GROUP="${config.services.patroni.group}", MODE="0600", SYMLINK+="watchdog_patroni"
  '';

  environment.systemPackages = [
    (lib.hiPrio patronictlWrapper)
  ];

  systemd = {
    tmpfiles.rules = [
      "d ${socketDir} 0750 ${config.services.patroni.user} ${config.services.patroni.group} - -"
    ];

    services = {
      patroni-watchdog = {
        description = "Load dedicated software watchdog device for Patroni";
        after = ["systemd-udev-trigger.service"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          ${pkgs.systemd}/bin/udevadm settle
          ${pkgs.kmod}/bin/modprobe softdog
          ${pkgs.systemd}/bin/udevadm trigger --subsystem-match=watchdog --attr-match=identity="Software Watchdog" --action=change --settle
          test -c ${lib.escapeShellArg watchdogDevice}
        '';
      };

      patroni = {
        after = [
          "network-online.target"
          "issue-tls-certificate.service"
          "etcd.service"
          "patroni-watchdog.service"
          "systemd-tmpfiles-setup.service"
        ];
        wants = [
          "network-online.target"
          "etcd.service"
        ];
        requires = [
          "patroni-watchdog.service"
          "systemd-tmpfiles-setup.service"
        ];
        # Keep retrying at boot if the internal TLS certificate is not yet on disk.
        unitConfig.StartLimitIntervalSec = 0;

        environment = {
          PATRONI_RESTAPI_USERNAME = restApiUser;
          # Patroni 4.x only merges PATRONI_ETCD3_{USERNAME,PASSWORD} from the
          # environment when another PATRONI_ETCD3_* variable is also present.
          PATRONI_ETCD3_PROTOCOL = "https";
          PATRONI_ETCD3_USERNAME = etcdPatroniUser;
        };

        serviceConfig = {
          SupplementaryGroups = ["tls"];
          RestartSec = "10s";
          LoadCredential = [
            "superuser-password:${pgVars."superuser-password".path}"
            "replication-password:${pgVars."replication-password".path}"
            "restapi-password:${patroniVars."restapi-password".path}"
            "etcd-patroni-password:${etcdVars."patroni-password".path}"
          ];
        };
      };

      issue-tls-certificate.serviceConfig.ExecStartPost = [
        "${pkgs.systemd}/bin/systemctl --no-block try-reload-or-restart patroni.service"
      ];
    };
  };
}
