tools <= { pkgs.hello in hm.test.packages, hm.test.fonts has "a", system.test.bluetooth = true }
font(name) <= { hm.test.fonts = [name] }
system_fonts <= { system.test.fonts = ["a", "b"] }
system_font(name) <= { system.test.fonts has name }
join(group) <= { account.groups has group }
alice_groups(group) <= { system.test.accounts.alice.groups = [group] }
greet <= {
  hm.unsafe ```nix
    import ./greet.nix
  ```,
  system.unsafe ```nix
    { test.log = [ "system" ]; }
  ```
}
greet_home <= {
  tools,
  hm.unsafe ```nix
    import ./greet.nix
  ```
}
forced_home <= {
  font("a"),
  hm.unsafe ```nix
    { lib, ... }: { test.fonts = lib.mkForce [ "b" ]; }
  ```
}
