{
  network,
  ids,
  tags,
  node,
  internal,
}: let
  octet = "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])";
  prefixParts = builtins.match "(${octet}\\.${octet})\\.${octet}" network.lan;
  networkPrefix = builtins.elemAt prefixParts 0;
  ip4 = prefix: suffix: "${prefix}.${toString suffix}";
  lan = rec {
    prefix = network.lan;
    address = ip4 prefix;
    subnet = "${address 0}/24";
    router = address 1;
    vipSuffixes = network.vips;
    vips = builtins.mapAttrs (_: address) network.vips;
  };
in
  assert prefixParts != null; {
    inherit ids internal lan node tags;

    machines =
      builtins.mapAttrs (name: id: let
        prefix =
          if builtins.elem name internal
          then "${networkPrefix}.0"
          else network.lan;
      in {
        ip = ip4 prefix id;

        tags = builtins.filter (tag: builtins.elem name tags.${tag}) (builtins.attrNames tags);
      })
      ids;
  }
