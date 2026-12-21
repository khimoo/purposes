example(m) <= { pkgs.hello in nixos.environment.systemPackages(m) }

select { }
