{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inherit (config.clan.core.vars.generators.tpm) files;
  common = import ./common.nix {
    inherit config lib pkgs;
    pki = import (inputs.self + /modules/lib/pki.nix);
  };
in {
  imports = [./base.nix];

  environment.systemPackages = [pkgs.tpm-tools];

  clan.core.vars.generators = {
    tpm = {
      files = {
        "${common.key}" = {
          secret = true;
          deploy = true;
        };
        "${common.crt}" = {
          secret = false;
          deploy = false;
        };
      };
    };
  };

  systemd.tmpfiles.rules = [
    "L+ ${common.tpm}/${common.key} - - - - ${files.${common.key}.path}"
    "L+ ${common.tpm}/${common.crt} - - - - ${files.${common.crt}.path}"
    "r ${common.pki.tpm.ca.csr}"
  ];
}
