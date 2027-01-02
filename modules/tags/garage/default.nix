{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  machineData = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  secrets = config.clan.core.vars.generators.garage.files;
  port = 3900;
  stunnelConf = pkgs.writeText "garage-stunnel.conf" ''
    foreground = yes
    pid =
    debug = notice

    [garage-s3]
    accept = ${config.homelab.lan.ip4}:${toString port}
    connect = 127.0.0.1:13900
    cert = ${pki.tls.crt}
    key = ${pki.tls.key}
    CAfile = ${caFile.path}
    verifyChain = yes
    sslVersionMin = TLSv1.3
  '';
in {
  assertions = [
    {
      assertion = builtins.elem config.networking.hostName (machineData.tags.acme_client or []);
      message = "The garage tag requires this host to also be tagged with acme_client.";
    }
    {
      assertion = caFile.exists;
      message = "The garage tag requires the shared ${pki.cluster.ca.gen} root CA certificate to exist.";
    }
  ];

  clan.core.vars.generators.garage = {
    files = {
      rpc-secret = {
        secret = true;
        deploy = true;
      };
      admin-token = {
        secret = true;
        deploy = true;
      };
    };
    runtimeInputs = with pkgs; [coreutils openssl];
    script = ''
      openssl rand -hex 32 | tr -d '\n' > "$out/rpc-secret"
      openssl rand -base64 32 | tr -d '\n' > "$out/admin-token"
    '';
  };

  # Only the trusted LAN can reach the TLS listener; all other sources are dropped.
  networking.firewall.extraInputRules = ''
    ip saddr 192.168.1.0/24 tcp dport ${toString port} accept
    tcp dport ${toString port} drop
  '';

  services.garage = {
    enable = true;
    package = pkgs.garage_2;
    # The service reads private runtime copies; the root CLI uses Clan's files.
    extraEnvironment = {
      GARAGE_RPC_SECRET_FILE = "/run/garage-secrets/rpc-secret";
      GARAGE_ADMIN_TOKEN_FILE = "/run/garage-secrets/admin-token";
    };
    settings = {
      replication_factor = 1;
      rpc_bind_addr = "127.0.0.1:3901";
      rpc_public_addr = "127.0.0.1:3901";
      rpc_secret_file = secrets.rpc-secret.path;
      s3_api = {
        api_bind_addr = "127.0.0.1:13900";
        s3_region = "garage";
        public_endpoint = "https://${config.homelab.node.fqdn}:${toString port}";
        public_endpoint_path_style = true;
      };
      admin = {
        api_bind_addr = "127.0.0.1:3903";
        admin_token_file = secrets.admin-token.path;
      };
    };
  };

  systemd.services = {
    garage = {
      serviceConfig = {
        LoadCredential = [
          "rpc-secret:${secrets.rpc-secret.path}"
          "admin-token:${secrets.admin-token.path}"
        ];
        RuntimeDirectory = "garage-secrets";
        RuntimeDirectoryMode = "0700";
      };
      # systemd credentials may use ACLs that make their mode appear group-readable,
      # which Garage rejects. Copy them as the service user into its private directory.
      preStart = ''
        install -m 0600 "$CREDENTIALS_DIRECTORY/rpc-secret" "$RUNTIME_DIRECTORY/rpc-secret"
        install -m 0600 "$CREDENTIALS_DIRECTORY/admin-token" "$RUNTIME_DIRECTORY/admin-token"
      '';
    };
    garage-tls = {
      description = "mTLS terminator for Garage S3";
      wantedBy = ["multi-user.target"];
      after = ["network-online.target" "issue-tls-certificate.service" "garage.service"];
      wants = ["network-online.target" "garage.service"];
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        SupplementaryGroups = ["tls"];
        ExecStart = "${lib.getExe pkgs.stunnel} ${stunnelConf}";
        ExecReload = "${lib.getExe' pkgs.coreutils "kill"} -HUP $MAINPID";
        Restart = "on-failure";
        RestartSec = "10s";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        RestrictAddressFamilies = ["AF_INET"];
        UMask = "0077";
      };
    };
    issue-tls-certificate.serviceConfig.ExecStartPost = [
      "${lib.getExe' pkgs.systemd "systemctl"} --no-block try-reload-or-restart garage-tls.service"
    ];
  };
}
