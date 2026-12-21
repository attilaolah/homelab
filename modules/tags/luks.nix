{
  config,
  pkgs,
  ...
}: {
  assertions = [
    {
      assertion = (config.disko.devices.disk.main.content.partitions.root.content.type or null) == "luks";
      message = "All machines must use LUKS encryption for the root partition in disko.nix.";
    }
  ];

  clan.core.vars.generators = {
    luks = {
      files.passphrase = {
        secret = true;
        deploy = false;
        neededFor = "partitioning";
      };
      runtimeInputs = with pkgs; [
        coreutils
        xkcdpass
      ];
      script = ''
        xkcdpass --numwords 8 --delimiter - --count 1 |
          tr -d "\n" > "$out/passphrase"
      '';
    };

    initrd-ssh = {
      files = {
        ssh_host_mldsa44_ed25519_key = {
          secret = true;
          deploy = true;
          neededFor = "activation";
        };
        "ssh_host_mldsa44_ed25519_key.pub" = {
          secret = false;
          deploy = false;
        };
      };
      runtimeInputs = [pkgs.openssh];
      script = ''
        ssh-keygen -t mldsa44-ed25519 -N "" -C "" -f "$out/ssh_host_mldsa44_ed25519_key"
      '';
    };
  };

  environment.systemPackages = [pkgs.clevis];

  boot.initrd = {
    clevisLuksAskpass = {
      enable = true;
      useTang = true;
    };

    network = {
      flushBeforeStage2 = true;
      ssh = {
        enable = true;
        port = 2222;
        hostKeys = [
          config.clan.core.vars.generators.initrd-ssh.files.ssh_host_mldsa44_ed25519_key.path
        ];
        extraConfig = ''
          DisableForwarding yes
        '';
      };
    };

    systemd.network = {
      enable = true;
      wait-online.anyInterface = true;
      networks."10-lan" = {
        matchConfig = {
          Type = "ether";
          Kind = "!*";
        };
        networkConfig.DHCP = "ipv4";
      };
    };
  };
}
