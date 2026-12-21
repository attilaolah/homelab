{
  config,
  inputs,
  lib,
  pkgs,
  utils,
  ...
}: let
  # Reserved service address, outside host addresses (.100+) and network equipment (.1-.2).
  # .54 mirrors the default NixOS Tang port :7654 (just as Caddy's .43 mirrors :443).
  vip = "192.168.1.54";
  port = 7654;
  vrid = 54;
  lanSubnet = "192.168.1.0/24";
  runtimeDir = "/run/tang";

  hostName = config.networking.hostName;
  inventory = import (inputs.self + /inventory/data.nix);
  template = import (inputs.self + /modules/lib/template.nix);

  # Ordered by lowest RAM first so lightweight nodes serve Tang while larger nodes stay idle.
  tangPeers = {
    hoya = {
      interface = "enp1s0";
      priority = 150;
      state = "MASTER";
    };
    inga = {
      interface = "enp1s0";
      priority = 140;
      state = "BACKUP";
    };
    iris = {
      interface = "eno1";
      priority = 120;
      state = "BACKUP";
    };
    acer = {
      interface = "enp0s20f0u3";
      priority = 100;
      state = "BACKUP";
    };
  };

  peer = tangPeers.${hostName};
  peerIps = map (name: inventory.machines.${name}.ip) (
    builtins.filter (name: name != hostName) (inventory.tags.tang or [])
  );

  keySealed = config.clan.core.vars.generators.tang.files."key.sealed".path;
  keysJwe = config.clan.core.vars.generators.tang.files."keys.jwe".path;

  tangUnseal = pkgs.writeShellApplication {
    name = "tang-unseal";
    runtimeInputs = with pkgs; [coreutils gnutar jose systemd tpm-tools util-linux];
    text = template ./tang_unseal.sh {
      inherit keySealed keysJwe runtimeDir;
    };
  };

  tangWipe = pkgs.writeShellApplication {
    name = "tang-wipe";
    runtimeInputs = with pkgs; [coreutils util-linux];
    text = template ./tang_wipe.sh {
      inherit runtimeDir;
    };
  };
in {
  assertions = [
    {
      assertion = config.machine.tpm == "1.2";
      message = "The tang tag requires machine.tpm = \"1.2\".";
    }
  ];

  # Cold shared Tang keypair: encrypted only to the operator admin key, never deployed to hosts.
  clan.core.vars.generators.tang-keys = {
    share = true;
    files = {
      "sig.jwk" = {
        secret = true;
        deploy = false;
      };
      "exc.jwk" = {
        secret = true;
        deploy = false;
      };
    };
    runtimeInputs = [pkgs.jose];
    script = ''
      jose jwk gen -i '{"alg":"ES512"}' > "$out/sig.jwk"
      jose jwk gen -i '{"alg":"ECMR"}' > "$out/exc.jwk"
    '';
  };

  # Per-machine TPM 1.2-sealed wrapping key + JWE-encrypted Tang keypair, populated by `tang-seal`.
  clan.core.vars.generators.tang.files = {
    "key.sealed" = {
      secret = true;
      deploy = true;
    };
    "keys.jwe" = {
      secret = true;
      deploy = true;
    };
  };

  networking.firewall.extraInputRules =
    ''
      ip saddr ${lanSubnet} tcp dport ${toString port} accept
    ''
    + lib.optionalString (peerIps != []) ''
      iifname "${peer.interface}" ip saddr { ${lib.concatStringsSep ", " peerIps} } ip protocol 112 accept
    '';

  users = {
    groups = {
      tang = {};
      keepalived_script = {};
    };
    users = {
      tang = {
        isSystemUser = true;
        group = "tang";
        shell = lib.getExe' pkgs.shadow "nologin";
      };
      keepalived_script = {
        isSystemUser = true;
        group = "keepalived_script";
        shell = lib.getExe' pkgs.shadow "nologin";
      };
    };
  };

  environment.systemPackages = [pkgs.tang];

  systemd = {
    tmpfiles.rules = [
      "d ${runtimeDir} 0750 root tang - -"
    ];

    sockets.tangd = {
      description = "Tang server socket";
      wantedBy = ["sockets.target"];
      socketConfig = {
        ListenStream = ["${vip}:${toString port}"];
        FreeBind = true;
        Accept = true;
        IPAddressDeny = "any";
        IPAddressAllow = [lanSubnet];
      };
    };

    timers.tang-wipe = {
      description = "Wipe unsealed Tang keys from RAM after inactivity";
      timerConfig = {
        OnActiveSec = "2min";
        AccuracySec = "10s";
      };
    };

    services = {
      tang-unseal = {
        description = "Unseal Tang keys into RAM via TPM 1.2";
        after = ["tcsd.service" "systemd-tmpfiles-setup.service"];
        requires = ["tcsd.service" "systemd-tmpfiles-setup.service"];
        serviceConfig = {
          Type = "oneshot";
          UMask = "0077";
          ExecStart = lib.getExe tangUnseal;
        };
      };

      tang-wipe = {
        description = "Remove unsealed Tang keys from RAM";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe tangWipe;
        };
      };

      "tangd@" = {
        description = "Tang server";
        after = ["tang-unseal.service"];
        requires = ["tang-unseal.service"];
        serviceConfig = {
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
          User = "tang";
          Group = "tang";
          UMask = "0077";
          CapabilityBoundingSet = [""];
          ExecStart = "${pkgs.tang}/libexec/tangd ${runtimeDir}";
          ReadOnlyPaths = [runtimeDir];
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          NoNewPrivileges = true;
          DeviceAllow = ["/dev/stdin"];
          RestrictAddressFamilies = ["AF_UNIX"];
          DevicePolicy = "strict";
          PrivateDevices = true;
          PrivateTmp = true;
          PrivateUsers = true;
          ProcSubset = "pid";
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          ProtectSystem = "strict";
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
            "~@resources"
          ];
          IPAddressDeny = "any";
          IPAddressAllow = [lanSubnet];
        };
      };

      keepalived = {
        description = "Keepalived VRRP for the Tang virtual IP";
        after = ["network-online.target" "tangd.socket" "tcsd.service"];
        requires = ["tangd.socket" "tcsd.service"];
        wants = ["network-online.target"];
        wantedBy = ["multi-user.target"];

        serviceConfig = {
          Type = "simple";
          RuntimeDirectory = "keepalived";
          RuntimeDirectoryMode = "0750";
          Environment = import (inputs.self + /modules/lib/systemd.nix) {inherit lib utils;} {
            HOST_IP = inventory.machines.${hostName}.ip;
            TANG_VRRP_HEALTH_CHECK = lib.getExe (pkgs.writeShellApplication {
              name = "tang-vrrp-health";
              runtimeInputs = [pkgs.systemd];
              text = ''
                systemctl is-active --quiet tangd.socket && systemctl is-active --quiet tcsd.service
              '';
            });
            VIRTUAL_IP = vip;
            VIRTUAL_ROUTER_ID = vrid;
            VRRP_PRIORITY = peer.priority;
            VRRP_STATE = peer.state;
          };
          ExecStartPre = lib.getExe (pkgs.callPackage ./vrrp_config_gen.nix {});
          ExecStart = "${lib.getExe pkgs.keepalived} --dont-fork --use-file /run/keepalived/keepalived.conf";
          Restart = "on-failure";
          RestartSec = "5s";
        };
      };
    };
  };
}
