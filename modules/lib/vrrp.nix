# Assign the existing priority tiers and initial states in inventory order.
hosts: priorities:
assert builtins.length hosts == builtins.length priorities;
  builtins.listToAttrs (builtins.genList (index: {
    name = builtins.elemAt hosts index;
    value = {
      priority = builtins.elemAt priorities index;
      state =
        if index == 0
        then "MASTER"
        else "BACKUP";
    };
  }) (builtins.length hosts))
