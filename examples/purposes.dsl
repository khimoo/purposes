# Two purposes share Git. The backup client finds its server through facts.
address(desktop) = "desktop.example"
backup_server(laptop) = desktop

development(m) <= {
  version_control(m)
  pkgs.neovim in nixos.environment.systemPackages(m)
}
review(m) <= {
  version_control(m)
  pkgs.delta in nixos.environment.systemPackages(m)
}
version_control(m) <= { pkgs.git in nixos.environment.systemPackages(m) }
editing(m) <= { pkgs.neovim in nixos.environment.systemPackages(m) }

ssh_server(m, port) <= {
  nixos.services.openssh.enable(m) = true
  nixos.services.openssh.ports(m) has port
}
backup(client) <= {
  ssh_server(backup_server(client), 22)
  pkgs.borgbackup in nixos.environment.systemPackages(client)
  nixos.environment.variables.BORG_HOST(client) = address(backup_server(client))
}

select {
  development(desktop)
  review(desktop)
  backup(laptop)
}
