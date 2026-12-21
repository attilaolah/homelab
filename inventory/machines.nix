{
  inventory.machines = let
    inherit (data) ids machines tags;

    data = import ./data.nix;
  in
    # Make sure no tags contains a machine that is not registered.
    assert (builtins.filter
      (machine: !(builtins.hasAttr machine ids))
      (builtins.concatLists (builtins.attrValues tags)))
    == [];
      builtins.mapAttrs (_name: machine: {
        deploy.targetHost = "root@${machine.ip}";
        tags = machine.tags;
      })
      machines;
}
