{
  networkPrefix,
  lanNumber,
  vipSuffixes,
  ids,
  tags,
  node,
  internal,
}: let
  ip4 = network: suffix: "${networkPrefix}.${toString network}.${toString suffix}";
  lan = rec {
    prefix = "${networkPrefix}.${toString lanNumber}";
    address = ip4 lanNumber;
    subnet = "${address 0}/24";
    router = address 1;
    inherit vipSuffixes;
    vips = builtins.mapAttrs (_: address) vipSuffixes;
  };
in {
  inherit ids internal lan node tags;

  machines =
    builtins.mapAttrs (name: id: let
      network =
        if builtins.elem name internal
        then 0
        else lanNumber;
    in {
      ip = ip4 network id;

      tags = builtins.filter (tag: builtins.elem name tags.${tag}) (builtins.attrNames tags);
    })
    ids;
}
