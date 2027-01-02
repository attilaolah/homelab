{
  lib,
  pkgs,
  config,
  inputs,
  ...
}: let
  machineData = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  template = import (inputs.self + /modules/lib/template.nix);

  crt = pki.cluster.ca.crt;
  key = pki.cluster.ca.key;
  cagen = pki.cluster.ca.gen;

  nodeDomain = "${machineData.node.subdomain}.${config.networking.domain}";
  acmeHosts = builtins.listToAttrs (map (machine: lib.nameValuePair machine machine) (machineData.tags.acme or []));
  lanHosts =
    lib.mapAttrs'
    (name: machine: lib.nameValuePair machine.ip [name "${name}.${nodeDomain}"])
    machineData.machines;
  disabled.enable = lib.mkForce false;
  serviceDns = pkgs.writeText "svc.dns-delegate" ''
    [Delegate]
    DNS=${lib.concatMapStringsSep " " (host: machineData.machines.${host}.ip) machineData.tags.dns}
    Domains=~svc
    DefaultRoute=no
  '';
in {
  imports = [
    (inputs.self + /modules/firmware.nix)
    (inputs.self + /modules/machine.nix)
    ./luks.nix
    ./tailscale.nix
  ];

  options.homelab = {
    lan.ip4 = lib.mkOption {
      type = lib.types.str;
      description = "Primary LAN IPv4 address for this machine.";
    };
    node = {
      domain = lib.mkOption {
        type = lib.types.str;
        description = "DNS domain for cluster nodes (e.g. node.dorn.haus).";
      };
      fqdn = lib.mkOption {
        type = lib.types.str;
        description = "Fully qualified node hostname for this machine.";
      };
    };
    acme.hosts = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      description = "ACME endpoint hostnames mapped to machine names.";
    };
  };

  config = {
    homelab = {
      acme.hosts = acmeHosts;
      lan.ip4 = machineData.machines.${config.networking.hostName}.ip;
      node = {
        domain = nodeDomain;
        fqdn = "${config.networking.hostName}.${nodeDomain}";
      };
    };

    clan.core.vars.generators.${cagen} = {
      share = true;
      files.${key} = {
        secret = true;
        deploy = false;
      };
      files.${crt} = {
        secret = false;
        deploy = false;
      };
      runtimeInputs = [pkgs.openssl];
      script = template ./tls_ca_generate.sh {
        certificateFile = crt;
        domain = config.networking.domain;
        keyFile = key;
      };
    };

    security.pki.certificateFiles =
      lib.optional config.clan.core.vars.generators.${cagen}.files.${crt}.exists
      config.clan.core.vars.generators.${cagen}.files.${crt}.path;

    users.groups.tls = {};

    systemd.tmpfiles.rules = [
      "d ${pki.dir} 0755 root root - -"
      "d ${pki.tls.dir} 0750 root tls - -"
    ];
    # An independent resolved scope leaves DHCP and Tailscale DNS untouched.
    environment.etc."systemd/dns-delegate.d/svc.dns-delegate".source = serviceDns;
    systemd.services.systemd-resolved.restartTriggers = [serviceDns];
    networking = {
      hosts =
        lanHosts
        # Keep the node TLS identity on its inventory LAN address.
        // {"127.0.0.2" = lib.mkForce [config.networking.hostName];};
      nftables = {
        enable = true;
        tables.homelab = {
          family = "inet";
          content = ''
            chain input {
              type filter hook input priority filter - 1; policy accept;
              ip saddr ${machineData.lan.router} drop
            }
          '';
        };
      };
      firewall.backend = "nftables";
    };

    # Reduce closure/store size.
    documentation.enable = false;

    boot = {
      # Follow the latest stable kernel.
      kernelPackages = pkgs.linuxPackages_latest;
      # Keep only a small number of bootable generations.
      # Some nodes have too small disks, limiting how many kernel images + module sets can be kept.
      loader.grub.configurationLimit = 3;
    };

    # Periodically reclaim and deduplicate store space.
    nix = {
      gc = {
        automatic = true;
        dates = "daily";
        options = "--delete-older-than 8d";
      };
      settings.auto-optimise-store = true;
    };
    # Avoid pinning nixpkgs source into system closure via global flake registry/NIX_PATH.
    nixpkgs.flake = {
      setFlakeRegistry = false;
      setNixPath = false;
    };

    # Trim locale data to a single UTF-8 locale.
    i18n = let
      coding = "UTF-8";
      defaultLocale = "en_US.${coding}";
    in {
      inherit defaultLocale;
      supportedLocales = ["${defaultLocale}/${coding}"];
    };

    # Keep all machines headless even if hardware fact data includes a display.
    hardware.graphics = disabled;
    fonts.fontconfig = disabled;

    # Avoid XDG data in the system closure on all hosts.
    xdg = {
      icons = disabled;
      mime = disabled;
      sounds = disabled;
    };

    # Hosts are managed remotely, omit installer/rebuild helper tools.
    system.disableInstallerTools = true;
    environment.defaultPackages = lib.mkForce [];

    services = {
      resolved.enable = true;
      # D-Bus defaults to X11 autolaunch support.
      dbus.dbusPackage = pkgs.dbus.override {x11Support = false;};
      openssh.startWhenNeeded = true;
    };
  };
}
