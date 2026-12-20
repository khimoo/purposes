# Takes the values of its block, then the usual module arguments.
text: owner: enabled:
{ name, lib, ... }:
{
  imports = [ ./common.nix ];
  test.log = lib.optional enabled "${text} of ${builtins.toJSON owner} in ${name}";
}
