{ lib, ... }:
{
  test.log = [ "forced" ];
  test.fonts = lib.mkForce [
    "a"
    "b"
  ];
}
