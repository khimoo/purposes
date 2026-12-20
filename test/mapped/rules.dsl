tools <= { pkgs.hello in @hm.test.packages, @hm.test.fonts has "a", @system.test.bluetooth = true }
font(name) <= { @hm.test.fonts = [name] }
system_fonts <= { @system.test.fonts = ["a", "b"] }
system_font(name) <= { @system.test.fonts has name }
join(group) <= { @account.groups has group }
alice_groups(group) <= { test.accounts.alice.groups = [group] }
greet <= {
  @hm.unsafe ```nix
    import ./greet.nix
  ```,
  @system.unsafe ```nix
    { test.log = [ "system" ]; }
  ```
}
greet_home <= {
  tools,
  @hm.unsafe ```nix
    import ./greet.nix
  ```
}
forced_home <= {
  font("a"),
  @hm.unsafe ```nix
    { lib, ... }: { test.fonts = lib.mkForce [ "b" ]; }
  ```
}
owner <= { test.fonts = [@user] }
label(value) <= { @hm.test.fonts has value }
labels <= { label(@user), "shared" in @hm.test.fonts }
announce <= {
  unsafe(@user) ```nix
    user: { lib, ... }: {
      imports = [ ./common.nix ];
      test.log = [ "announce ${user}" ];
    }
  ```
}
announce_twice <= { announce, announce_again }
announce_again <= { announce }
badge(text) <= {
  @hm.unsafe(text, [@user, 2], true) ```nix
    import ./badge.nix
  ```
}
badges <= { badge("a"), badge("b"), badge("a") }
package_argument <= {
  unsafe([pkgs.hello]) ```nix
    packages: { test.packages = packages; }
  ```
}
too_many <= {
  unsafe(1) ```nix
    { test.log = [ "not a function" ]; }
  ```
}
