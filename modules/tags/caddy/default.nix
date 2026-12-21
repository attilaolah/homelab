{
  config,
  inputs,
  lib,
  pkgs,
  utils,
  ...
}: let
  # Reserved service address, outside the addresses assigned to individual hosts.
  vip = "192.168.1.43";

  hostName = config.networking.hostName;
  inventory = import (inputs.self + /inventory/data.nix);
  caddyPeers = {
    aria = {
      interface = "enp4s0";
      peer = "ilex";
    };
    ilex = {
      interface = "enp1s0";
      peer = "aria";
    };
  };
  peer = caddyPeers.${hostName};
  peerIp = inventory.machines.${peer.peer}.ip;
  isPrimary = hostName == "ilex";
  cloudflareToken = config.clan.core.vars.generators.caddy-cloudflare.files.cloudflare.path;
in {
  # Shared only by the Caddy-tagged hosts; Clan encrypts and deploys it with SOPS.
  clan.core.vars.generators.caddy-cloudflare = {
    share = true;
    prompts.cloudflare = {
      type = "hidden";
      persist = true;
      description = "Cloudflare API token for dorn.haus DNS challenges";
    };
    files.cloudflare = {
      secret = true;
      deploy = true;
    };
  };

  # Allow the standby to open the floating-address listener before it owns the address.
  # This lets it listen before VRRP assigns it; a certificate may still be missing.
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  networking.firewall = {
    allowedTCPPorts = [80 443];
    allowedUDPPorts = [443];
    extraInputRules = ''
      iifname "${peer.interface}" ip saddr ${peerIp} ip protocol 112 accept
    '';
  };

  users = {
    groups.keepalived_script = {};
    users.keepalived_script = {
      isSystemUser = true;
      group = "keepalived_script";
      shell = lib.getExe' pkgs.shadow "nologin";
    };
  };

  services.caddy = {
    enable = true;
    package = pkgs.caddy.withPlugins {
      plugins = ["github.com/caddy-dns/cloudflare@v0.2.4"];
      hash = "sha256-rpvV/CHi6aqTqJbMtoSDuOUIENkhOdXwbOiXtOkJEmw=";
    };
    enableReload = false; # Reload requires the disabled admin endpoint.
    acmeCA = "https://acme-staging-v02.api.letsencrypt.org/directory";

    # Do not leave Caddy's local admin endpoint listening alongside the VIP.
    globalConfig = "admin off";

    virtualHosts = {
      # Explicit HTTP catch-all keeps redirects on the VIP.
      "http://".extraConfig = ''
        bind ${vip}

        handle {
          redir https://dorn.haus{uri} permanent
        }
      '';

      "dorn.haus".extraConfig = ''
        bind ${vip}
        tls {
          issuer acme {
            dir https://acme-staging-v02.api.letsencrypt.org/directory
            disable_http_challenge
            disable_tlsalpn_challenge
            dns cloudflare {file.{$CADDY_CREDENTIALS_DIRECTORY}/cloudflare}
            resolvers 1.1.1.1 1.0.0.1
          }
        }
        respond "OK" 200
      '';
    };
  };

  systemd.services = {
    # Keepalived must not begin health tracking until Caddy has completed its systemd startup. `ip_nonlocal_bind` above
    # makes this valid on the standby.
    caddy = {
      before = ["keepalived.service"];
      requiredBy = ["keepalived.service"];
      # systemd reads the root-only SOPS secret before dropping privileges.
      serviceConfig.LoadCredential = ["cloudflare:${cloudflareToken}"];
      environment.CADDY_CREDENTIALS_DIRECTORY = "%d";
    };

    keepalived = {
      description = "Keepalived VRRP for the Caddy virtual IP";
      after = ["network-online.target" "caddy.service"];
      requires = ["caddy.service"];
      wants = ["network-online.target"];
      wantedBy = ["multi-user.target"];

      serviceConfig = {
        Type = "simple";
        RuntimeDirectory = "keepalived";
        RuntimeDirectoryMode = "0750";
        Environment = import (inputs.self + /modules/lib/systemd.nix) {inherit lib utils;} {
          CADDY_VRRP_HEALTH_CHECK = lib.getExe (pkgs.writeShellApplication {
            name = "caddy-vrrp-health";
            runtimeInputs = [pkgs.systemd];
            text = ''
              exec systemctl is-active --quiet caddy.service
            '';
          });
          HOST_IP = inventory.machines.${hostName}.ip;
          VRRP_PRIORITY =
            if isPrimary
            then 150
            else 100;
          VRRP_STATE =
            if isPrimary
            then "MASTER"
            else "BACKUP";
          VIRTUAL_IP = vip;
        };
        ExecStartPre = lib.getExe (pkgs.callPackage ./vrrp_config_gen.nix {});
        ExecStart = "${lib.getExe pkgs.keepalived} --dont-fork --use-file /run/keepalived/keepalived.conf";
        Restart = "on-failure";
        RestartSec = "5s";
      };
    };
  };
}
