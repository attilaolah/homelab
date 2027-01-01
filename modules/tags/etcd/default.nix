{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inherit (config.networking) hostName;

  machineData = import (inputs.self + /inventory/data.nix);
  pki = import (inputs.self + /modules/lib/pki.nix);
  template = import (inputs.self + /modules/lib/template.nix);

  clientPort = 2379;
  peerPort = 2380;
  etcdPatroniUser = "patroni";
  patroniPrefix = "/service/locker/";

  etcdHosts = machineData.tags.etcd or [];
  etcdClientHosts = lib.unique (etcdHosts ++ (machineData.tags.postgres or []));
  nodeDomain = config.homelab.node.domain;
  caFile = config.clan.core.vars.generators.${pki.cluster.ca.gen}.files.${pki.cluster.ca.crt};
  etcdVars = config.clan.core.vars.generators.etcd.files;
  etcdEndpoints = lib.concatMapStringsSep "," (machine: "https://${machine}.${nodeDomain}:${toString clientPort}") etcdHosts;

  # Wrapper that supplies root's etcd RBAC credentials to etcdctl without
  # exposing them to unprivileged users in group `tls`.
  etcdctlWrapper = pkgs.writeShellApplication {
    name = "etcdctl";
    text = template ./etcdctl.sh {
      etcdRootPasswordFile = etcdVars."root-password".path;
      etcdBin = "${pkgs.etcd}/bin";
    };
  };

  # Idempotent helper to configure etcd RBAC (root + scoped patroni role) and
  # enable authentication.
  etcdBootstrapAuth = pkgs.writeShellApplication {
    name = "etcd-bootstrap-auth";
    runtimeInputs = with pkgs; [gnugrep];
    text = template ./bootstrap_auth.sh {
      inherit etcdEndpoints etcdPatroniUser patroniPrefix;
      etcdBin = "${pkgs.etcd}/bin";
      etcdRootPasswordFile = etcdVars."root-password".path;
      etcdPatroniPasswordFile = etcdVars."patroni-password".path;
      caFile = caFile.path;
      tlsCert = pki.tls.crt;
      tlsKey = pki.tls.key;
    };
  };
in {
  assertions = [
    {
      assertion = builtins.elem hostName (machineData.tags.acme_client or []);
      message = "The etcd tag requires this host to also be tagged with acme_client.";
    }
    {
      assertion = caFile.exists;
      message = "The etcd tag requires the shared ${pki.cluster.ca.gen} root CA certificate to exist.";
    }
    {
      assertion = etcdHosts != [];
      message = "The etcd tag requires at least one host tagged with etcd.";
    }
  ];

  # Shared only by etcd-tagged hosts (acer, hoya, iris); encrypted with Clan SOPS.
  clan.core.vars.generators.etcd = {
    share = true;
    files = {
      "root-password" = {
        secret = true;
        deploy = true;
      };
      "patroni-password" = {
        secret = true;
        deploy = true;
      };
    };
    runtimeInputs = with pkgs; [coreutils openssl];
    script = ''
      openssl rand -base64 32 | tr -d '\n' > "$out/root-password"
      openssl rand -base64 32 | tr -d '\n' > "$out/patroni-password"
    '';
  };

  networking.firewall.extraInputRules =
    lib.concatMapStrings (machine: ''
      ip saddr ${machineData.machines.${machine}.ip} tcp dport ${toString clientPort} accept
    '')
    etcdClientHosts
    + ''
      tcp dport ${toString clientPort} drop
    ''
    + lib.concatMapStrings (machine: ''
      ip saddr ${machineData.machines.${machine}.ip} tcp dport ${toString peerPort} accept
    '')
    etcdHosts
    + ''
      tcp dport ${toString peerPort} drop
    '';

  services.etcd = {
    enable = true;
    name = hostName;
    openFirewall = false;

    listenClientUrls = ["https://${config.homelab.lan.ip4}:${toString clientPort}"];
    advertiseClientUrls = ["https://${config.homelab.node.fqdn}:${toString clientPort}"];
    listenPeerUrls = ["https://${config.homelab.lan.ip4}:${toString peerPort}"];
    initialAdvertisePeerUrls = ["https://${config.homelab.node.fqdn}:${toString peerPort}"];
    initialCluster = map (machine: "${machine}=https://${machine}.${nodeDomain}:${toString peerPort}") etcdHosts;
    initialClusterState = "new";
    initialClusterToken = "locker-etcd";

    certFile = pki.tls.crt;
    keyFile = pki.tls.key;
    trustedCaFile = caFile.path;
    clientCertAuth = true;

    peerCertFile = pki.tls.crt;
    peerKeyFile = pki.tls.key;
    peerTrustedCaFile = caFile.path;
    peerClientCertAuth = true;

    extraConf = {
      TLS_MIN_VERSION = "TLS1.3";
      PEER_CERT_ALLOWED_HOSTNAME = lib.concatMapStringsSep "," (machine: "${machine}.${nodeDomain}") etcdHosts;
      # Keep WAL and BoltDB bounded for eMMC / small SSD longevity.
      AUTO_COMPACTION_MODE = "periodic";
      AUTO_COMPACTION_RETENTION = "1";
      HEARTBEAT_INTERVAL = "200";
      ELECTION_TIMEOUT = "2000";
      QUOTA_BACKEND_BYTES = "536870912";
      MAX_WALS = "3";
      SNAPSHOT_COUNT = "10000";
    };
  };

  systemd.services.etcd = {
    after = ["issue-tls-certificate.service"];
    # Keep retrying at boot if the internal TLS certificate is not yet on disk.
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      SupplementaryGroups = ["tls"];
      RestartSec = lib.mkForce "10s";
    };
  };

  environment = {
    systemPackages = [
      (lib.hiPrio etcdctlWrapper)
      etcdBootstrapAuth
    ];

    sessionVariables = {
      ETCDCTL_ENDPOINTS = etcdEndpoints;
      ETCDCTL_CACERT = caFile.path;
      ETCDCTL_CERT = pki.tls.crt;
      ETCDCTL_KEY = pki.tls.key;
    };
  };
}
