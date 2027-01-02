{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inventory = import (inputs.self + /inventory/data.nix);
  # One A record per (name, address), so combined services return every peer.
  zoneFile = pkgs.writeText "service-dns.zone" (import ./zone.nix {inherit lib inventory;});
  listen = config.homelab.lan.ip4;
in {
  services.coredns = {
    enable = true;
    config = ''
      svc:53 {
        bind ${listen}
        file ${zoneFile}
      }
    '';
  };

  # Wait for the network, but keep retrying if the LAN address appears later.
  systemd.services.coredns = {
    after = ["network-online.target"];
    wants = ["network-online.target"];
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "10s";
    };
  };

  # The resolver is available only on the LAN, not the public or Tailscale interfaces.
  networking.firewall.extraInputRules =
    lib.concatMapStringsSep "\n"
    (protocol: "ip saddr ${inventory.lan.subnet} ip daddr ${listen} ${protocol} dport 53 accept")
    ["udp" "tcp"]
    + "\n";
}
