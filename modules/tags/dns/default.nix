{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inventory = import (inputs.self + /inventory/data.nix);
  records = import ./records.nix inventory;
  # One A record per (name, address), so combined services return every peer.
  zoneFile = pkgs.writeText "service-dns.zone" ''
    $ORIGIN svc.
    $TTL 60
    @ IN SOA 0.dns.svc. hostmaster.svc. ( 1 3600 600 86400 60 )
    @ IN NS 0.dns.svc.
    @ IN NS 1.dns.svc.
    ${lib.concatMapStringsSep "\n"
      (record:
        lib.concatMapStringsSep "\n"
        (name: "${name}. IN A ${record.address}")
        record.names)
      records}
  '';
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
  networking.firewall.extraInputRules = ''
    ip saddr ${inventory.lan.subnet} ip daddr ${listen} udp dport 53 accept
    ip saddr ${inventory.lan.subnet} ip daddr ${listen} tcp dport 53 accept
  '';
}
