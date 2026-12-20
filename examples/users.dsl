shell <= {
  system.programs.zsh.enable = true,
  hm.programs.zsh.enable = true
}
containers <= {
  system.virtualisation.podman.enable = true,
  "podman" in account.extraGroups
}
editor <= {
  hm.programs.neovim.enable = true,
  hm.unsafe ```nix
    { pkgs, ... }:
    {
      programs.neovim.plugins = [ pkgs.vimPlugins.telescope-nvim ];
    }
  ```
}
