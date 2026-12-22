{
  inputs = {
    nixpkgs.url = "nixpkgs/nixos-unstable";
    nixpkgs-patcher.url = "github:gepbird/nixpkgs-patcher";

    clan-core = {
      url = "https://git.clan.lol/clan/clan-core/archive/main.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # nixos/netboot: fix build
    nixpkgs-patch-pr-603137-1 = {
      url = "https://github.com/NixOS/nixpkgs/commit/e47e30230afb579dc041d4a852c97ce295f8fdcd.patch?full_index=1";
      flake = false;
    };
  };

  outputs = {
    self,
    clan-core,
    nixpkgs,
    nixpkgs-patcher,
    ...
  } @ inputs: let
    # Usage see: https://docs.clan.lol
    machineData = import ./inventory/data.nix;
    authorizedKeys = builtins.attrValues (import ./inventory/instances/sshd.nix).inventory.instances.sshd.roles.server.settings.authorizedKeys;
    ramInstaller = import ./modules/ram_installer.nix {inherit authorizedKeys inputs nixpkgs-patcher;};

    overlays = [
      (import ./overlays/boot_ram_installer {inherit machineData ramInstaller;})
      (import ./overlays/clevis_bind {inherit clan-core machineData;})
      (import ./overlays/tang_seal {inherit clan-core machineData;})
      (import ./overlays/unlock_host {inherit clan-core machineData;})
    ];

    forAllSystems = nixpkgs.lib.genAttrs [
      "x86_64-linux"
      "aarch64-darwin"
    ];
    pkgsForSystem = system:
      import (nixpkgs-patcher.lib.patchNixpkgs {inherit inputs system;}) {
        inherit system overlays;
      };
    pythonFor = pkgs:
      pkgs.python315.withPackages (ps:
        with ps; [
          pexpect
          pytest
          pytest-cov
        ]);
    clan = clan-core.lib.clan {
      inherit self;
      imports = [./clan.nix];
      specialArgs = {inherit inputs;};
    };
  in {
    inherit (clan.config) nixosConfigurations nixosModules clanInternals;

    clan = clan.config;
    overlays.default = nixpkgs.lib.composeManyExtensions overlays;

    packages =
      forAllSystems
      (system: let
        pkgs = pkgsForSystem system;
      in
        {
          inherit
            (pkgs)
            unlock-host
            ;
        }
        // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          inherit
            (pkgs)
            boot-ram-installer
            clevis-bind
            ram-installer
            tang-seal
            ;
        });

    # Add the Clan cli tool to the dev shell.
    # Use "nix develop" to enter the dev shell.
    devShells =
      forAllSystems
      (system: let
        pkgs = pkgsForSystem system;
        ciPackages =
          [(pythonFor pkgs)]
          ++ (with pkgs; [
            pyright
            ruff
            ty
          ]);
      in {
        ci = pkgs.mkShell {
          packages = ciPackages;
        };

        default = pkgs.mkShell {
          env = {
            SOPS_GPG_EXEC = nixpkgs.lib.getExe pkgs.gnupg_25_experimental;
            SOPS_PGP_FP = "BF2E475974D388E0E30C960407E6C0643FD142C3";
          };

          packages =
            [clan-core.packages.${system}.clan-cli]
            ++ ciPackages
            ++ (with pkgs; [
              gnupg_25_experimental
              prek

              # 1st party (overlays)
              unlock-host
            ])
            ++ nixpkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux (with pkgs; [
              boot-ram-installer
              clevis-bind
              tang-seal
            ]);
        };
      });
  };
}
