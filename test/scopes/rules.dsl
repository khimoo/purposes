tools(m, u) <= {
  pkgs.hello in home.test.packages(m, u),
  home.test.fonts(m, u) has "a",
  nixos.test.bluetooth(m) = true
}
font(m, u, name) <= { home.test.fonts(m, u) = [name] }
system_fonts(m) <= { nixos.test.fonts(m) = ["a", "b"] }
system_font(m, name) <= { nixos.test.fonts(m) has name }
join(m, u, group) <= { account.extraGroups(m, u) has group }
alice_groups(m, group) <= { nixos.users.users.alice.extraGroups(m) = [group] }
greet(m, u) <= {
  home.unsafe(m, u) ```nix
    import ./greet.nix
  ```,
  nixos.unsafe(m) ```nix
    { test.log = [ "system" ]; }
  ```
}
greet_home(m, u) <= {
  tools(m, u),
  home.unsafe(m, u) ```nix
    import ./greet.nix
  ```
}
forced_home(m, u) <= {
  font(m, u, "a"),
  home.unsafe(m, u) ```nix
    { lib, ... }: { test.fonts = lib.mkForce [ "b" ]; }
  ```
}
managed(m, u) <= {
  account.unsafe(m, u, "video") ```nix
    group: { extraGroups = [ group ]; }
  ```
}
label(m, u, value) <= { home.test.fonts(m, u) has value }
labels(m, u) <= { label(m, u, u), "shared" in home.test.fonts(m, u) }
announce(m, u) <= {
  nixos.unsafe(m, u) ```nix
    user: { lib, ... }: {
      imports = [ ./common.nix ];
      test.log = [ "announce ${user}" ];
    }
  ```
}
announce_twice(m, u) <= { announce(m, u), announce_again(m, u) }
announce_again(m, u) <= { announce(m, u) }
badge(m, u, text) <= {
  home.unsafe(m, u, text, [u, 2], true) ```nix
    import ./badge.nix
  ```
}
badges(m, u) <= { badge(m, u, "a"), badge(m, u, "b"), badge(m, u, "a") }
record(m, value) <= {
  nixos.unsafe(m, value) ```nix
    value: { test.log = [ (builtins.toJSON value) ]; }
  ```
}

select {
  greet(family, alice),
  greet_home(family, alice),
  font(family, alice, "a"),
  join(family, alice, "audio"),
  managed(family, alice),
  greet(family, bob),
  font(family, bob, "b"),

  system_font(merged, "b"),
  system_fonts(merged),
  join(merged, alice, "audio"),
  alice_groups(merged, "audio"),

  forced_home(overridden, alice),

  announce_twice(notices, alice),
  announce(notices, alice),
  announce(notices, bob),

  badges(badges, alice),
  badge(badges, alice, "b"),

  labels(labels, alice),
  labels(labels, bob),

  record(recorder, payload())
}
