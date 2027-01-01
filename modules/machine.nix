{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.machine;
in {
  options.machine = {
    laptop = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether this machine is a laptop that should stay awake with the lid closed.";
    };

    tpm = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum ["1.2" "2.0"]);
      default = null;
      description = "TPM hardware version present on this machine, if any.";
    };

    watchdog = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether this machine has a hardware watchdog device for systemd to pet.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.laptop {
      # Keep laptops awake when the lid is closed.
      services.logind.settings.Login = {
        HandleLidSwitch = "ignore";
        HandleLidSwitchDocked = "ignore";
        HandleLidSwitchExternalPower = "ignore";
      };
    })

    (lib.mkIf (cfg.tpm == "1.2") (let
      # Seed Trousers's SRK persistent storage mapping if wiped (e.g. after OS reinstall),
      # preserving TPM ownership taken with --srk-well-known (TPM_AUTH_ALWAYS).
      trousersSystemData = pkgs.runCommand "trousers-system.data.auth" {} ''
        ${lib.getExe pkgs.gnutar} -xOzf ${pkgs.trousers.src} \
          trousers-${pkgs.trousers.version}/dist/system.data.auth > "$out"
      '';
    in {
      environment.systemPackages = [pkgs.tpm-tools];

      clan.core.vars.generators.tpm-owner-auth = {
        files.owner-auth = {
          secret = true;
          deploy = false;
        };
        runtimeInputs = with pkgs; [coreutils xkcdpass];
        script = ''
          xkcdpass --numwords 6 --delimiter - --count 1 |
            tr -d "\n" > "$out/owner-auth"
        '';
      };

      services = {
        tcsd.enable = true;

        # Trousers/tcsd runs as user/group tss and needs access to TPM device nodes.
        udev.extraRules = ''
          SUBSYSTEM=="tpm", KERNEL=="tpm[0-9]*", GROUP="tss", MODE="0660"
          SUBSYSTEM=="tpmrm", KERNEL=="tpmrm[0-9]*", GROUP="tss", MODE="0660"
        '';
      };

      systemd.services.tcsd.preStart = ''
        if [ ! -s /var/lib/tpm/system.data ]; then
          ${lib.getExe' pkgs.coreutils "install"} -m 0600 ${trousersSystemData} /var/lib/tpm/system.data
        fi
      '';
    }))

    (lib.mkIf (cfg.tpm == "2.0") {
      security.tpm2.enable = true;
    })

    (lib.mkIf cfg.watchdog {
      # Keep the hardware watchdog active during normal runtime.
      # Reboot watchdog timeout stays at systemd's default (10min).
      systemd.settings.Manager.RuntimeWatchdogSec = "2min";
    })
  ];
}
