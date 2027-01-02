# Pure inventory-to-hosts mapping, also evaluated by the DNS integration tests.
import ./lib.nix {
  tld = "svc";

  singleton = [
    "garage"
    "homepage"
    "pocket_id"
    "valkey"
  ];
  numbered = [
    "acme"
    "dns"
    "etcd"
    "postgres"
  ];
  ha = [
    "caddy"
    "tang"
  ];
}
