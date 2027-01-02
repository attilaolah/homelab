{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inventory = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  port = 6379;
  stunnelConf = pkgs.writeText "valkey-stunnel.conf" ''
    foreground = yes
    pid =
    debug = notice

    [valkey]
    accept = ${config.homelab.lan.ip4}:${toString port}
    connect = 127.0.0.1:${toString port}
    cert = ${pki.tls.crt}
    key = ${pki.tls.key}
    CAfile = ${caFile.path}
    verifyChain = yes
    sslVersionMin = TLSv1.3
  '';
in {
  boot.initrd.availableKernelModules = ["sky2"];

  firmware = {
    file = ./firmware.txt;
    wifi = true;
  };

  machine = {
    laptop = true;
    watchdog = true;
  };

  assertions = [
    {
      assertion = builtins.elem config.networking.hostName (inventory.tags.acme_client or []);
      message = "Valkey mTLS requires rosa to have the acme_client tag.";
    }
    {
      assertion = caFile.exists;
      message = "Valkey mTLS requires the shared ${pki.cluster.ca.gen} root CA certificate to exist.";
    }
  ];

  # Plaintext is available only locally; remote clients must use mTLS.
  services.redis = {
    package = pkgs.valkey;
    vmOverCommit = false;
    servers.valkey = {
      enable = true;
      bind = "127.0.0.1";
      inherit port;
      openFirewall = false;
      appendOnly = true;
      appendFsync = "everysec";
    };
  };

  networking.firewall.extraInputRules = ''
    ip saddr ${inventory.lan.subnet} tcp dport ${toString port} accept
    tcp dport ${toString port} drop
  '';

  systemd.services = {
    valkey-tls = {
      description = "mTLS terminator for Valkey";
      wantedBy = ["multi-user.target"];
      after = ["network-online.target" "issue-tls-certificate.service" "redis-valkey.service"];
      wants = ["network-online.target" "issue-tls-certificate.service"];
      requires = ["redis-valkey.service"];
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
      "${lib.getExe' pkgs.systemd "systemctl"} --no-block try-reload-or-restart valkey-tls.service"
    ];
  };
}
