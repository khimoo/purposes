shell <= {
  programs.zsh.enable = true,
  @hm.programs.zsh.enable = true
}
containers <= {
  virtualisation.podman.enable = true,
  "podman" in @account.extraGroups
}
git_identity <= {
  @hm.programs.git.enable = true,
  @hm.programs.git.settings.user.name = @user
}
lingering <= {
  unsafe(@user) ```nix
    user: { users.users.${user}.linger = true; }
  ```
}
editor <= {
  @hm.programs.neovim.enable = true,
  @hm.unsafe ```nix
    { pkgs, ... }:
    {
      programs.neovim.plugins = [ pkgs.vimPlugins.telescope-nvim ];
    }
  ```
}
