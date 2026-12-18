{ lib, ... }:
{
  test.log = [ "net/shared" ];
  test.bluetooth = lib.mkForce true;
}
