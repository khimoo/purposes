editor(m) <= {
  nixos.test.packages(m) = [pkgs.hello, pkgs.git],
  nixos.test.fonts(m) = ["a", "b", "a"]
}
desktop(m) <= { editor(m), nixos.test.fonts(m) has "b" }
bluetooth(m) <= {
  nixos.test.bluetooth(m) = true,
  nixos.test.fonts(m) has "a",
  nixos.unsafe(m) ```nix
    { lib, ... }:
    {
      test.log = [ "bluetooth" ];
      test.bluetooth = lib.mkForce true;
      test.fonts = [ "z" ];
    }
  ```
}
forced(m) <= {
  editor(m),
  nixos.unsafe(m) ```nix
    { lib, ... }:
    {
      test.log = [ "forced" ];
      test.fonts = lib.mkForce [ "a" "b" ];
    }
  ```
}
select {
  editor(office),
  desktop(office),
  forced(overridden)
}
