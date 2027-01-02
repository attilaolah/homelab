let
  # ALL machines need to be registered here.
  # Numbers are used to build the network suffix, i.e. 8 -> 192.168.1.8.
  ids = {
    iris = 101;
    aria = 102;
    ilex = 103;
    hoya = 104;
    inga = 105;
    aloe = 116;
    unio = 117;
    rosa = 120;
    sida = 121;
    acer = 122;
  };

  # Additional tags per machine.
  tags = {
    # Machines running the Smallstep ACME server (TPM 1.2-backed RSA-2048 intermediate CA).
    # Deploy via acme_bootstrap first, move here locally before running `tpm-tls-sign`, then deploy.
    acme = [
      "acer"
      "inga"
    ];
    # Machines currently being bootstrapped into the "acme" tag.
    acme_bootstrap = [
    ];
    # Machines running the Lego ACME client with Clan-managed SOPS account secrets.
    # Deploy via acme_client_bootstrap first, move here locally before running `acme-provision`, then deploy.
    acme_client = [
      "acer"
      "aloe"
      "aria"
      "hoya"
      "ilex"
      "inga"
      "iris"
      "rosa"
      "sida"
      "unio"
    ];
    # Machines currently being bootstrapped into the "acme_client" tag.
    acme_client_bootstrap = [
    ];

    # Caddy's VRRP peers listen only on the 192.168.1.43 virtual IP.
    # The standby keeps its listener ready so it can serve as soon as it owns it.
    caddy = [
      "aria"
      "ilex"
    ];

    # Lightweight DNS servers, in service-number order.
    dns = [
      "unio"
      "aria"
    ];

    # 3-node etcd cluster backing Patroni leader election (TLS 1.3 mTLS).
    etcd = [
      "acer"
      "hoya"
      "iris"
    ];

    # Single-node Garage S3 storage, with TLS on the node address.
    garage = [
      "sida"
    ];

    # Homepage dashboard, served by the Caddy peers.
    homepage = [
      "rosa"
    ];

    # Pocket ID OIDC provider served behind TLS 1.3 mTLS.
    pocket_id = [
      "aloe"
    ];

    # HA PostgreSQL 19 cluster managed by Patroni (iris primary, acer sync standby).
    postgres = [
      "acer"
      "iris"
    ];

    # Highly available Tang servers behind VIP 192.168.1.54:7654 (TPM 1.2-sealed keys).
    tang = [
      "acer"
      "hoya"
      "inga"
      "iris"
    ];
  };

  # Subdomain under the cluster domain for individual node hostnames (<host>.node.<domain>).
  nodeSubdomain = "node";

  # Machines that are on the internal network.
  # These should eventually be moved to the external network after initial setup.
  internal = [
  ];
in {
  inherit ids internal nodeSubdomain tags;

  machines =
    builtins.mapAttrs (name: id: let
      lan =
        if builtins.elem name internal
        then 0
        else 1;
      ip4 = x: y: "192.168.${toString x}.${toString y}";
    in {
      ip = ip4 lan id;

      tags = builtins.filter (tag: builtins.elem name tags.${tag}) (builtins.attrNames tags);
    })
    ids;
}
