hostname(server) = builder
select {
  use(client, server),
  screen(client),
  pinned(client, alice),
  admin(client, alice),
  person(client, alice),
  person(client, bob),
  tagged(client, bob),
  person_home(mac, alice),
  person_home(laptop, alice),
  person_home(laptop, bob)
}

use(c, s) <= { nixos.test.fonts(c) has address(s), nixos.test.bluetooth(s) = true }
screen(c) <= { nixos.test.fonts(c) has "a" }
pinned(m, u) <= {
  home.test.fonts(m, u) = [hostname(server)],
  nixos.home-manager.users.alice.test.fonts(m) has address(server)
}
admin(m, u) <= { account.extraGroups(m, u) has "wheel" }
tagged(m, u) <= { home.test.fonts(m, u) has "b" }
person(m, u) <= {
  person_home(m, u),
  nixos.unsafe(m, u) ```nix
    user: { test.log = [ user ]; }
  ```
}
person_home(m, u) <= {
  home.test.bluetooth(m, u) = true,
  home.unsafe(m, u) ```nix
    { name, ... }: { test.log = [ "home of ${name}" ]; }
  ```
}
