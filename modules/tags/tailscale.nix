{config, ...}: {
  # A single reusable key is encrypted by Clan and deployed to each host.
  clan.core.vars.generators.tailscale = {
    share = true;
    prompts.auth-key = {
      type = "hidden";
      persist = true;
      description = "Reusable Tailscale auth key authorized for tag:locker";
    };
  };

  services.tailscale = {
    enable = true;
    authKeyFile = config.clan.core.vars.generators.tailscale.files.auth-key.path;
  };
}
