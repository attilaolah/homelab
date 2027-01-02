# Pure inventory-to-hosts mapping, also evaluated by the DNS integration tests.
inventory: let
  ip = host: inventory.machines.${host}.ip;
  numbered = name: hosts:
    builtins.genList (number: {
      address = ip (builtins.elemAt hosts number);
      names = ["${toString number}.${name}.svc" "${name}.svc"];
    }) (builtins.length hosts);
  nodesOnly = name: hosts:
    builtins.genList (number: {
      address = ip (builtins.elemAt hosts number);
      names = ["${toString number}.${name}.svc"];
    }) (builtins.length hosts);
  # Stable numbering is independent of inventory tag order; fail evaluation if
  # membership changes without updating the service's explicit numbering.
  ordered = tag: hosts:
    assert builtins.sort builtins.lessThan hosts == builtins.sort builtins.lessThan inventory.tags.${tag}; hosts;
in
  numbered "dns" inventory.tags.dns
  ++ numbered "acme" inventory.tags.acme
  ++ numbered "postgres" (ordered "postgres" ["iris" "acer"])
  ++ numbered "etcd" inventory.tags.etcd
  ++ nodesOnly "caddy" (ordered "caddy" ["ilex" "aria"])
  ++ nodesOnly "tang" (ordered "tang" ["hoya" "inga" "iris" "acer"])
  ++ [
    {
      address = "192.168.1.43";
      names = ["caddy.svc"];
    }
    {
      address = "192.168.1.54";
      names = ["tang.svc"];
    }
    {
      address = ip (builtins.head inventory.tags.pocket_id);
      names = ["auth.svc"];
    }
    {
      address = ip (builtins.head inventory.tags.homepage);
      names = ["homepage.svc"];
    }
    {
      address = ip (builtins.head inventory.tags.garage);
      names = ["storage.svc"];
    }
  ]
