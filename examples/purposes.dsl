development(font) <= { editor, terminal(font), ssh(22) }
editor <= { pkgs.neovim in environment.systemPackages }
terminal(f) <= { terminal.font = f }
ssh(p) <= {
  services.ssh.enable = true,
  services.ssh.ports has p,
  p in firewall.ports
}
sync <= { ssh(22), assume("peer reachable") }
fonts(primary) <= { fonts.monospace = [primary, "Noto Sans Mono"] }
