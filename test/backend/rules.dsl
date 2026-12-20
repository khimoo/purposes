editor <= { test.packages = [pkgs.hello, pkgs.git], test.fonts = ["a", "b", "a"] }
desktop <= { editor, test.fonts has "b" }
other <= { test.fonts has "c" }
bluetooth <= {
  test.bluetooth = true,
  test.fonts has "a",
  unsafe ```nix
    { lib, ... }:
    {
      test.log = [ "bluetooth" ];
      test.bluetooth = lib.mkForce true;
      test.fonts = [ "z" ];
    }
  ```
}
forced <= {
  editor,
  unsafe ```nix
    { lib, ... }:
    {
      test.log = [ "forced" ];
      test.fonts = lib.mkForce [ "a" "b" ];
    }
  ```
}
shared(name) <= { test.bluetooth = true, test.log has name }
user <= { shared("z"), shared("b"), test.log has "m", test.fonts has "b", editor }
