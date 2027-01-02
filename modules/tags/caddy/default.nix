{
  config,
  inputs,
  lib,
  pkgs,
  utils,
  ...
}: let
  inherit (config.networking) domain hostName;

  # Reserved service address, outside the addresses assigned to individual hosts.
  vip = "192.168.1.43";

  inventory = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  pocketId = import (inputs.self + /modules/tags/pocket_id/common.nix);
  pocketIdHosts = inventory.tags.pocket_id or [];
  hasPocketId = pocketIdHosts != [];
  pocketIdHost = builtins.head pocketIdHosts;
  pocketIdFqdn = "${pocketIdHost}.${config.homelab.node.domain}";
  homepage = import (inputs.self + /modules/tags/homepage/common.nix);
  homepageHosts = inventory.tags.homepage or [];
  hasHomepage = homepageHosts != [];
  homepageFqdn = "${builtins.head homepageHosts}.${config.homelab.node.domain}";
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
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
  acmeTls = ''
    tls {
      issuer acme {
        dir https://acme-v02.api.letsencrypt.org/directory
        disable_http_challenge
        disable_tlsalpn_challenge
        dns cloudflare {file.{$CADDY_CREDENTIALS_DIRECTORY}/cloudflare}
        resolvers 1.1.1.1 1.0.0.1
      }
    }
  '';
in {
  assertions = [
    {
      assertion = builtins.length pocketIdHosts <= 1;
      message = "The pocket_id tag supports at most one host when using SQLite.";
    }
    {
      assertion = builtins.length homepageHosts <= 1;
      message = "The homepage tag supports at most one host.";
    }
    {
      assertion = (!(hasPocketId || hasHomepage)) || builtins.elem hostName (inventory.tags.acme_client or []);
      message = "Proxying services over mTLS requires caddy hosts to also be tagged with acme_client.";
    }
    {
      assertion = (!(hasPocketId || hasHomepage)) || caFile.exists;
      message = "Proxying services over mTLS requires the shared ${pki.cluster.ca.gen} root CA certificate to exist.";
    }
  ];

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
    enableReload = true;

    # Bind Caddy's admin endpoint to a local-only Unix socket (no TCP listener)
    # so short-lived mTLS client certificate renewals can reload without restarting.
    globalConfig = ''
      admin unix//run/caddy/admin.sock|0660
      grace_period 10s
    '';

    virtualHosts =
      {
        # Explicit HTTP catch-all keeps redirects on the VIP.
        "http://".extraConfig = ''
          bind ${vip}
          ${lib.optionalString hasPocketId ''
            @auth host ${pocketId.subdomain}.${domain}
            handle @auth {
              redir https://${pocketId.subdomain}.${domain}{uri} permanent
            }
          ''}
          handle {
            redir https://${domain}{uri} permanent
          }
        '';

        "${domain}".extraConfig = ''
          bind ${vip}
          ${acmeTls}
          ${
            if hasHomepage
            then ''
              reverse_proxy https://${homepageFqdn}:${toString homepage.tlsPort} {
                header_up Host {http.request.host}
                transport http {
                  tls_server_name ${homepageFqdn}
                  tls_trust_pool file ${caFile.path}
                  tls_client_auth ${pki.tls.crt} ${pki.tls.key}
                  tls_timeout 15s
                }
              }
            ''
            else ''
              respond "OK" 200
            ''
          }
        '';
      }
      // lib.optionalAttrs hasPocketId {
        "${pocketId.subdomain}.${domain}".extraConfig = ''
          bind ${vip}
          ${acmeTls}
          reverse_proxy https://${pocketIdFqdn}:${toString pocketId.port} {
            header_up Host {http.request.host}
            transport http {
              tls_server_name ${pocketIdFqdn}
              tls_trust_pool file ${caFile.path}
              tls_client_auth ${pki.tls.crt} ${pki.tls.key}
              tls_timeout 15s
            }
          }
        '';
      };
  };

  systemd.services = {
    # Keepalived must not begin health tracking until Caddy has completed its systemd startup. `ip_nonlocal_bind` above
    # makes this valid on the standby.
    caddy = {
      after = lib.optional (hasPocketId || hasHomepage) "issue-tls-certificate.service";
      wants = lib.optional (hasPocketId || hasHomepage) "issue-tls-certificate.service";
      before = ["keepalived.service"];
      requiredBy = ["keepalived.service"];
      serviceConfig = {
        RuntimeDirectory = "caddy";
        RuntimeDirectoryMode = "0750";
        SupplementaryGroups = lib.optional (hasPocketId || hasHomepage) "tls";
        # systemd reads the root-only SOPS secret before dropping privileges.
        LoadCredential = ["cloudflare:${cloudflareToken}"];
      };
      environment.CADDY_CREDENTIALS_DIRECTORY = "%d";
    };

    issue-tls-certificate = lib.mkIf (hasPocketId || hasHomepage) {
      serviceConfig.ExecStartPost = [
        (lib.getExe (pkgs.writeShellApplication {
          name = "reload-caddy-tls";
          runtimeInputs = [pkgs.systemd];
          text = builtins.readFile ./reload_caddy.sh;
        }))
      ];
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
