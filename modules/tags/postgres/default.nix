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

  pgPort = 5432;
  restApiPort = 8008;
  etcdClientPort = 2379;
  lanSubnet = machineData.lan.subnet;
  socketDir = "/run/postgresql";
  restApiUser = "patroni";
  etcdPatroniUser = "patroni";
  watchdogDevice = "/dev/watchdog_patroni";

  etcdHosts = machineData.tags.etcd or [];
  postgresHosts = machineData.tags.postgres or [];
  postgresPeers = builtins.filter (machine: machine != hostName) postgresHosts;
  peerIps = map (machine: machineData.machines.${machine}.ip) postgresPeers;
  lanInterfaces = {
    iris = "eno1";
    acer = "enp0s20f0u3";
  };
  lanInterface = lanInterfaces.${hostName} or "";
  vip = machineData.lan.vips.postgres;
  nodeDomain = config.homelab.node.domain;
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  pgVars = config.clan.core.vars.generators.postgres.files;
  patroniVars = config.clan.core.vars.generators.patroni.files;
  etcdVars = config.clan.core.vars.generators.etcd.files;

  # Prefer iris as primary and acer as secondary on leader election.
  failoverPriority =
    if hostName == "iris"
    then 100
    else 50;

  vipHealth = pkgs.writeShellApplication {
    name = "postgres-vip-health";
    runtimeInputs = [pkgs.curl];
    text = ''
      status=$(curl --silent --show-error --noproxy '*' --connect-timeout 1 --max-time 2 --resolve ${lib.escapeShellArg "${config.homelab.node.fqdn}:${toString restApiPort}:${config.homelab.lan.ip4}"} --cacert ${lib.escapeShellArg caFile.path} --cert ${lib.escapeShellArg pki.tls.crt} --key ${lib.escapeShellArg pki.tls.key} --output /dev/null --write-out '%{http_code}' ${lib.escapeShellArg "https://${config.homelab.node.fqdn}:${toString restApiPort}/primary"})
      test "$status" = 200
    '';
  };
  vipConfig = ''
    global_defs {
      enable_script_security
      script_user root
    }
    vrrp_script postgres_primary {
      script "${lib.getExe vipHealth}"
      interval 2
      timeout 3
      fall 1
      rise 1
      weight 0
      init_fail
    }
    vrrp_instance POSTGRES {
      state BACKUP
      interface ${lanInterface}
      virtual_router_id 32
      priority ${toString failoverPriority}
      advert_int 1
      unicast_src_ip ${config.homelab.lan.ip4}
      unicast_peer {
        ${lib.concatStringsSep "\n    " peerIps}
      }
      virtual_ipaddress {
        ${vip}/24 dev ${lanInterface}
      }
      track_script {
        postgres_primary
      }
    }
  '';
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
    {
      assertion = builtins.length postgresHosts == 2;
      message = "The PostgreSQL VIP requires exactly two postgres hosts.";
    }
    {
      assertion = builtins.all (machine: builtins.hasAttr machine lanInterfaces) postgresHosts;
      message = "The PostgreSQL VIP requires an explicit LAN interface mapping for every postgres host.";
    }
  ];

  # Shared only by postgres-tagged hosts (iris, acer); encrypted with Clan SOPS.
  clan.core.vars.generators = {
    postgres = {
      share = true;
      files = {
        superuser-password = {
          secret = true;
          deploy = true;
        };
        replication-password = {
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
      files.restapi-password = {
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
    ''
    + ''
      iifname "${lanInterface}" ip saddr { ${lib.concatStringsSep ", " peerIps} } ip protocol 112 accept
    '';

  environment.etc."postgres-vip/keepalived.conf".text = vipConfig;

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

    environmentFiles =
      lib.mapAttrs' (name: cred: {
        name = "PATRONI_${name}_PASSWORD";
        value = "/run/credentials/patroni.service/${cred}-password";
      }) {
        SUPERUSER = "superuser";
        REPLICATION = "replication";
        REWIND = "superuser";
        RESTAPI = "restapi";
        ETCD3 = "etcd-patroni";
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
  services.udev.extraRules = lib.concatStringsSep ", " [
    ''ACTION=="add|change"''
    ''SUBSYSTEM=="watchdog"''
    ''ATTR{identity}=="Software Watchdog"''
    ''OWNER="${config.services.patroni.user}"''
    ''GROUP="${config.services.patroni.group}"''
    ''MODE="0600"''
    ''SYMLINK+="watchdog_patroni"''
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
          ExecStart = lib.getExe (pkgs.writeShellApplication {
            name = "patroni-watchdog";
            runtimeInputs = with pkgs; [kmod systemd];
            text = ''
              udevadm settle
              modprobe softdog
              udevadm trigger --subsystem-match=watchdog --attr-match=identity="Software Watchdog" --action=change --settle
              test -c ${lib.escapeShellArg watchdogDevice}
            '';
          });
        };
      };

      postgres-vip = {
        description = "Patroni primary PostgreSQL virtual IP";
        after = ["network-online.target" "patroni.service"];
        wants = ["network-online.target"];
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          Type = "simple";
          RuntimeDirectory = "postgres-vip";
          RuntimeDirectoryMode = "0750";
          # Refuse to start if keepalived rejects (and would disable) the health script.
          ExecStartPre = "${lib.getExe pkgs.keepalived} --config-test --use-file /etc/postgres-vip/keepalived.conf";
          ExecStart = "${lib.getExe pkgs.keepalived} --vrrp --dont-fork --use-file /etc/postgres-vip/keepalived.conf --pid /run/postgres-vip/keepalived.pid --vrrp_pid /run/postgres-vip/vrrp.pid";
          Restart = "on-failure";
          RestartSec = "5s";
        };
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
            "superuser-password:${pgVars.superuser-password.path}"
            "replication-password:${pgVars.replication-password.path}"
            "restapi-password:${patroniVars.restapi-password.path}"
            "etcd-patroni-password:${etcdVars.patroni-password.path}"
          ];
        };
      };

      issue-tls-certificate.serviceConfig.ExecStartPost = [
        "${lib.getExe' pkgs.systemd "systemctl"} --no-block try-reload-or-restart patroni.service"
      ];
    };
  };
}
