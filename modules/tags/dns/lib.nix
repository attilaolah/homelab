{
  tld,
  singleton,
  numbered,
  ha,
}: inventory: let
  ip = host: inventory.machines.${host}.ip;
  serviceName = tag: "${builtins.replaceStrings ["_"] ["-"] tag}.${tld}";
  numberedName = number: tag: "${toString number}.${serviceName tag}";
  nodes = withServiceName: tag:
    builtins.genList (number: {
      address = ip (builtins.elemAt inventory.tags.${tag} number);
      names =
        [(numberedName number tag)]
        ++ (
          if withServiceName
          then [(serviceName tag)]
          else []
        );
    }) (builtins.length inventory.tags.${tag});
  vip = tag: {
    address = inventory.lan.vips.${tag};
    names = [(serviceName tag)];
  };
  single = tag: let
    hosts = inventory.tags.${tag} or [];
  in
    if hosts == []
    then throw "DNS singleton service '${tag}' requires at least one tagged host"
    else {
      address = ip (builtins.head hosts);
      names = [(serviceName tag)];
    };
in
  builtins.concatLists (
    map (nodes true) numbered
    ++ map (nodes false) ha
    ++ [(map vip ha)]
    ++ [(map single singleton)]
  )
