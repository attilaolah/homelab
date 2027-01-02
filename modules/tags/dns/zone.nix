{
  lib,
  inventory,
}: let
  records = import ./records.nix inventory;
in ''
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
''
