{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inventory = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  common = import ./common.nix;
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  caddyHosts = inventory.tags.caddy or [];
  caddyIps = map (host: inventory.machines.${host}.ip) caddyHosts;
  oidc = config.clan.core.vars.generators.homepage-oidc.files;
  authSecret = config.clan.core.vars.generators.homepage-auth.files.secret;
  startHomepage = pkgs.writeShellApplication {
    name = "start-homepage";
    text = builtins.readFile ./start_homepage.sh;
  };
  stunnelConf = pkgs.writeText "homepage-stunnel.conf" (
    ''
      foreground = yes
      pid =
      debug = notice

      [homepage]
      accept = ${config.homelab.lan.ip4}:${toString common.tlsPort}
      connect = 127.0.0.1:${toString common.port}
      cert = ${pki.tls.crt}
      key = ${pki.tls.key}
      CAfile = ${caFile.path}
      verifyChain = yes
      sslVersionMin = TLSv1.3
    ''
    + lib.concatMapStrings (host: ''
      checkHost = ${host}.${config.homelab.node.domain}
    '')
    caddyHosts
  );
in {
  assertions = [
    {
      assertion = builtins.elem config.networking.hostName (inventory.tags.acme_client or []);
      message = "The homepage tag requires this host to also be tagged with acme_client.";
    }
    {
      assertion = caFile.exists && caddyHosts != [];
      message = "Homepage mTLS requires the cluster CA and at least one Caddy host.";
    }
  ];

  clan.core.vars.generators = {
    homepage-auth = {
      files.secret = {
        secret = true;
        deploy = true;
      };
      runtimeInputs = with pkgs; [coreutils openssl];
      script = ''
        openssl rand -hex 32 | tr -d '\n' > "$out/secret"
      '';
    };
    homepage-oidc = {
      prompts = {
        client-id = {
          type = "hidden";
          persist = true;
          description = "Homepage Pocket ID client ID";
        };
        client-secret = {
          type = "hidden";
          persist = true;
          description = "Homepage Pocket ID client secret";
        };
      };
      files = {
        client-id = {
          secret = true;
          deploy = true;
        };
        client-secret = {
          secret = true;
          deploy = true;
        };
      };
    };
  };

  services.homepage-dashboard = {
    enable = true;
    listenPort = common.port;
    allowedHosts = config.networking.domain;
    settings.title = "Dornhaus";
  };

  networking.firewall.extraInputRules =
    lib.concatMapStrings (ip: ''
      ip saddr ${ip} tcp dport ${toString common.tlsPort} accept
    '')
    caddyIps
    + ''
      tcp dport ${toString common.tlsPort} drop
    '';

  systemd.services = {
    homepage-dashboard = {
      environment = {
        # The NixOS package runs the Next.js standalone server.
        HOSTNAME = "127.0.0.1";
        HOMEPAGE_AUTH_ENABLED = "true";
        HOMEPAGE_EXTERNAL_URL = "https://${config.networking.domain}";
        HOMEPAGE_OIDC_ISSUER = "https://auth.${config.networking.domain}";
        HOMEPAGE_OIDC_NAME = "Pocket ID";
      };
      serviceConfig = {
        LoadCredential = [
          "auth-secret:${authSecret.path}"
          "client-id:${oidc.client-id.path}"
          "client-secret:${oidc.client-secret.path}"
        ];
        ExecStart = lib.mkForce "${lib.getExe startHomepage} ${lib.getExe config.services.homepage-dashboard.package}";
      };
    };

    homepage-tls = {
      description = "mTLS terminator for Homepage";
      wantedBy = ["multi-user.target"];
      after = ["network-online.target" "issue-tls-certificate.service" "homepage-dashboard.service"];
      wants = ["network-online.target" "homepage-dashboard.service"];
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
      "${lib.getExe' pkgs.systemd "systemctl"} --no-block try-reload-or-restart homepage-tls.service"
    ];
  };
}
