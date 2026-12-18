{ lib, ... }:
{
  test.log = [ "bluetooth" ];
  test.bluetooth = lib.mkForce true;
  test.fonts = [ "z" ];
}
