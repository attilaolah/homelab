{
  authorizedKeys,
  inputs,
  nixpkgs-patcher,
}: let
  inherit (system) pkgs;

  system = nixpkgs-patcher.lib.nixosSystem {
    system = "x86_64-linux";
    nixpkgsPatcher = {inherit inputs;};
    modules = [
      ({
        lib,
        modulesPath,
        pkgs,
        ...
      }: let
        disabled.enable = lib.mkForce false;
      in {
        imports = [
          "${modulesPath}/installer/netboot/netboot.nix"
          "${modulesPath}/profiles/minimal.nix"
          "${modulesPath}/installer/scan/not-detected.nix"
        ];
        boot = {
          kernelPackages = pkgs.linuxPackages_latest;
          initrd.compressor = "zstd";
          kernel.sysctl."vm.overcommit_memory" = "1";
          supportedFilesystems = lib.mkForce [
            "btrfs"
            "ext4"
            "vfat"
          ];
        };

        documentation = disabled;
        hardware = {
          enableRedistributableFirmware = false;
          firmware = [
            (pkgs.runCommand "ram-installer-nic-firmware" {} ''
              mkdir -p "$out/lib/firmware"
              cp -a ${pkgs.linux-firmware}/lib/firmware/rtl_nic "$out/lib/firmware/"
              cp -a ${pkgs.linux-firmware}/lib/firmware/tigon "$out/lib/firmware/"
            '')
          ];
          graphics = disabled;
        };
        fonts.fontconfig = disabled;
        xdg = {
          icons = disabled;
          mime = disabled;
          sounds = disabled;
        };

        i18n = {
          defaultLocale = "en_US.UTF-8";
          supportedLocales = ["en_US.UTF-8/UTF-8"];
        };

        nixpkgs.flake = {
          setFlakeRegistry = false;
          setNixPath = false;
        };

        system = {
          stateVersion = "26.05";
          tools = {
            nixos-build-vms.enable = false;
            nixos-generate-config.enable = false;
            nixos-option.enable = false;
            nixos-rebuild.enable = false;
          };
        };

        environment = {
          defaultPackages = lib.mkForce [];
          systemPackages = [pkgs.rsync];
        };

        networking = {
          hostName = "ram-installer";
          useNetworkd = true;
          useDHCP = false;
          firewall.enable = false;
        };

        systemd.network.networks."10-lan" = {
          matchConfig = {
            Type = "ether";
            Kind = "!*";
          };
          networkConfig.DHCP = "ipv4";
        };

        services = {
          dbus.dbusPackage = pkgs.dbus.override {x11Support = false;};
          # Keep laptops awake when the lid is closed.
          logind.settings.Login = {
            HandleLidSwitch = "ignore";
            HandleLidSwitchDocked = "ignore";
            HandleLidSwitchExternalPower = "ignore";
          };
          openssh = {
            enable = true;
            settings = {
              PermitRootLogin = "prohibit-password";
              PasswordAuthentication = false;
            };
          };
        };

        users.users.root.openssh.authorizedKeys.keys = authorizedKeys;

        nix.settings.experimental-features = [
          "nix-command"
          "flakes"
        ];

        zramSwap.enable = true;
      })
    ];
  };

  cfg = system.config;
  grubEntry = pkgs.writeText "ram-installer-grub-entry.cfg" ''
    # BEGIN ram-installer
    menuentry "NixOS RAM Installer" {
      search --no-floppy --set=root --file /ram-installer/bzImage
      linux /ram-installer/bzImage init=${cfg.system.build.toplevel}/init ${toString cfg.boot.kernelParams}
      initrd /ram-installer/initrd
    }
    # END ram-installer
  '';
in
  pkgs.linkFarm "ram-installer" [
    {
      name = "bzImage";
      path = "${cfg.system.build.kernel}/${cfg.system.boot.loader.kernelFile}";
    }
    {
      name = "initrd";
      path = "${cfg.system.build.netbootRamdisk}/initrd";
    }
    {
      name = "grub-entry.cfg";
      path = grubEntry;
    }
  ]
