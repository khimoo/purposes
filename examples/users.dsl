shell(m, u) <= {
  nixos.programs.zsh.enable(m) = true
  home.programs.zsh.enable(m, u) = true
}
containers(m, u) <= {
  nixos.virtualisation.podman.enable(m) = true
  account.extraGroups(m, u) has "podman"
}
git_identity(m, u) <= {
  home.programs.git.enable(m, u) = true
  home.programs.git.settings.user.name(m, u) = u
}
lingering(m, u) <= {
  nixos.unsafe(m, u) ```nix
    user: { users.users.${user}.linger = true; }
  ```
}
editor(m, u) <= {
  home.programs.neovim.enable(m, u) = true
  home.unsafe(m, u) ```nix
    { pkgs, ... }:
    {
      programs.neovim.plugins = [ pkgs.vimPlugins.telescope-nvim ];
    }
  ```
}

select {
  shell(workstation, alice)
  containers(workstation, alice)
  editor(workstation, alice)
  git_identity(workstation, alice)
  lingering(workstation, alice)

  shell(workstation, bob)
  git_identity(workstation, bob)
  lingering(workstation, bob)
}
