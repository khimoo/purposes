{ name, pkgs, ... }:
{
  test.log = [ "home of ${name}" ];
  test.packages = [ pkgs.git ];
}
