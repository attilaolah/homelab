{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs";
    nixpkgs-patcher.url = "github:gepbird/nixpkgs-patcher";

    acme-eab = {
      url = "github:attilaolah/acme-eab/v0.3.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    clan-core = {
      url = "https://git.clan.lol/clan/clan-core/archive/main.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # ruff: 0.17.6 -> 0.17.7
    nixpkgs-patch-pr-601344 = {
      url = "https://github.com/NixOS/nixpkgs/pull/601344.patch?full_index=1";
      flake = false;
    };
    # ruff: 0.17.7 -> 0.17.8
    nixpkgs-patch-pr-608285 = {
      url = "https://github.com/NixOS/nixpkgs/pull/608285.patch?full_index=1";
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
    domain = (import ./clan.nix).meta.domain;
    intermediateCaExt = "${./modules/tags/acme/templates/intermediate_ca.ext}";
    machineData = import ./inventory/data.nix;
    authorizedKeys = builtins.attrValues (import ./inventory/instances/sshd.nix).inventory.instances.sshd.roles.server.settings.authorizedKeys;
    ramInstaller = import ./modules/ram_installer.nix {inherit authorizedKeys inputs nixpkgs-patcher;};

    overlays = [
      (import ./overlays/acme_provision {inherit clan-core domain machineData;})
      (import ./overlays/boot_ram_installer {inherit machineData ramInstaller;})
      (import ./overlays/clevis_bind {inherit clan-core machineData;})
      (import ./overlays/tang_seal {inherit clan-core machineData;})
      (import ./overlays/tpm_tls_sign {inherit clan-core intermediateCaExt machineData;})
      (import ./overlays/unlock_host {inherit clan-core machineData;})
      (import ./overlays/update_machines {inherit clan-core machineData;})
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
            update-machines
            ;
        }
        // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          inherit
            (pkgs)
            acme-provision
            boot-ram-installer
            clevis-bind
            ram-installer
            tang-seal
            tpm-tls-sign
            ;
        });

    # Add the Clan cli tool to the dev shell (activated via direnv / .envrc).
    devShells =
      forAllSystems
      (system: let
        pkgs = pkgsForSystem system;
        taskWrapper = pkgs.writeShellApplication {
          name = "task";
          text = (import ./modules/lib/template.nix) ./scripts/task.sh {
            task = nixpkgs.lib.getExe' pkgs.go-task "task";
          };
        };
        ciPackages =
          [taskWrapper (pythonFor pkgs)]
          ++ (with pkgs; [
            alejandra
            go-task
            jq
            lychee
            markdownlint-cli2
            prek
            prettier
            pyright
            ruff
            shellcheck
            ty
            yamlfmt
            yamllint
            zizmor
          ]);
      in {
        ci = pkgs.mkShell {
          packages = ciPackages;
        };

        default = pkgs.mkShell {
          env = {
            SOPS_GPG_EXEC = nixpkgs.lib.getExe pkgs.gnupg_25_experimental;
            UNLOCK_HOST = nixpkgs.lib.getExe pkgs.unlock-host;
            UPDATE_MACHINES = nixpkgs.lib.getExe pkgs.update-machines;
          };

          packages =
            [clan-core.packages.${system}.clan-cli]
            ++ ciPackages
            ++ (with pkgs; [
              gnupg_25_experimental
            ])
            ++ nixpkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux (with pkgs; [
              # 1st party (overlays)
              acme-provision
              boot-ram-installer
              clevis-bind
              tang-seal
              tpm-tls-sign
            ]);
        };
      });
  };
}
