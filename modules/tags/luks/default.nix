{
  config,
  pkgs,
  ...
}: {
  assertions = [
    {
      assertion = (config.disko.devices.disk.main.content.partitions.root.content.type or null) == "luks";
      message = "Machines with the 'luks' tag must enable LUKS in disko.nix.";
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

  boot.initrd = {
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
          ForceCommand /bin/systemd-tty-ask-password-agent --watch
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
