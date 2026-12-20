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
    # Machines running the Smallstep ACME server.
    # Only machines with TPM 1.2 hardware can be added here.
    acme = [
      "hoya"
    ];
    # Machines running the Lego ACME client.
    # Only machines with no TPM hardware should be added here.
    # Machines with TPM hardware will already provision a certificate using the local intermediate CA.
    acme_client = [
      "aria"
      "ilex"
      "sida"
    ];
    # Machines currently being bootstrapped into the "acme_client" tag.
    # The workflow is: add to acme_client_bootstrap, deploy, add to acme_client, provision, deploy.
    acme_client_bootstrap = [
    ];
    # Caddy's VRRP peers listen only on the 192.168.1.43 virtual IP.
    # The standby keeps its listener ready so it can serve as soon as it owns it.
    caddy = [
      "aria"
      "ilex"
    ];
    # Laptops that require special config to keep them awake when the lid is closed.
    laptop = [
      "acer"
      "rosa"
      "sida"
    ];
    # Machines with LUKS-encrypted root filesystems unlocked via initrd SSH (and later Clevis/Tang).
    luks = [
      "acer"
      "aloe"
      "rosa"
      "unio"
    ];
    # OpenBao Raft servers. These machines run the service and operator command.
    openbao = [
      "hoya"
      "inga"
      "iris"
    ];
    # Machines that authenticate to the OpenBao API with generic mTLS identities.
    openbao_client = [
      "aria"
      "ilex"
    ];
    # Machines with TPM 1.2 hardware (now considered legacy).
    # These will have an intermediate CA and can issue short-lived leaf certificates.
    tpm12 = [
      "acer"
      "hoya"
      "inga"
      "iris"
    ];
    # Machines currently being bootstrapped into the "tpm12" tag.
    # The workflow is: add to tpm12_bootstrap, deploy, configure, add to tpm12, provision, deploy.
    tpm12_bootstrap = [
    ];
    # Machines with a hardware watchdog device.
    # Systemd will be configured on these devices to pet the watchdog.
    watchdog = [
      "acer"
      "hoya"
      "inga"
      "iris"
      "rosa"
    ];
  };

  # Machines that are on the internal network.
  # These should eventually be moved to the external network after initial setup.
  internal = [
  ];
in {
  inherit ids internal tags;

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
