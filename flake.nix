{
  inputs = {
    nixpkgs.url = "nixpkgs/nixos-unstable";
    nixpkgs-patcher.url = "github:gepbird/nixpkgs-patcher";

    acme-eab = {
      url = "github:attilaolah/acme-eab/v0.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    clan-core = {
      url = "https://git.clan.lol/clan/clan-core/archive/main.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    self,
    clan-core,
    nixpkgs,
    ...
  } @ inputs: let
    # Usage see: https://docs.clan.lol
    domain = (import ./clan.nix).meta.domain;
    intermediateCaExt = builtins.toString ./modules/tags/tpm12/templates/intermediate_ca.ext;
    machineData = import ./inventory/data.nix;
    authorizedKeys = builtins.attrValues (import ./inventory/instances/sshd.nix).inventory.instances.sshd.roles.server.settings.authorizedKeys;
    ramInstaller = import ./modules/ram_installer.nix {inherit authorizedKeys nixpkgs;};

    overlays = [
      (import ./overlays/acme_db_seal {inherit clan-core;})
      (import ./overlays/acme_provision {inherit clan-core domain machineData;})
      (import ./overlays/boot_ram_installer {inherit machineData ramInstaller;})
      (import ./overlays/tpm_tls_sign {inherit clan-core intermediateCaExt;})
      (import ./overlays/unlock_host {inherit clan-core machineData;})
    ];

    forAllSystems = nixpkgs.lib.genAttrs [
      "x86_64-linux"
      "aarch64-darwin"
    ];
    pkgsForSystem = system:
      import nixpkgs {
        inherit system;
        inherit overlays;
      };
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
            acme-db-seal
            acme-provision
            tpm-tls-sign
            unlock-host
            ;
        }
        // nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
          inherit
            (pkgs)
            boot-ram-installer
            ram-installer
            ;
        });

    # Add the Clan cli tool to the dev shell.
    # Use "nix develop" to enter the dev shell.
    devShells =
      forAllSystems
      (system: let
        pkgs = pkgsForSystem system;
      in {
        default = pkgs.mkShell {
          packages =
            [clan-core.packages.${system}.clan-cli]
            ++ (with pkgs; [
              # Python & tools
              (python315.withPackages (ps:
                with ps; [
                  pexpect
                  pytest
                ]))
              pyright
              ty

              prek

              # 1st party (overlays)
              acme-db-seal
              acme-provision
              tpm-tls-sign
              unlock-host
            ])
            ++ nixpkgs.lib.optionals (system == "x86_64-linux") (with pkgs; [
              boot-ram-installer
            ]);
        };
      });
  };
}
