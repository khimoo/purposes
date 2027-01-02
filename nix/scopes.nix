# Where the scopes of the NixOS backend place options and unsafe blocks.
#
# The projections return errors as data, because the compiler accepts every
# scope and only the backend refuses the unknown ones.
let
  inherit (builtins) elemAt genList length;
  parser = import ./parser.nix;
  inherit (import ./result.nix) bind fail ok;

  homeRoot = user: [
    "home-manager"
    "users"
    user
  ];

  # A scope consumes the leading arguments, a machine first, and places the
  # option or block below a root on that machine.
  scopes = {
    nixos = {
      arity = 1;
      root = _: [ ];
    };
    home = {
      arity = 2;
      root = args: homeRoot (elemAt args 1);
    };
    account = {
      arity = 2;
      root = args: [
        "users"
        "users"
        (elemAt args 1)
      ];
    };
  };

  projectTarget =
    name: args:
    let
      scope = scopes.${name};
      named = i: builtins.isString (elemAt args i) && elemAt args i != "";
    in
    if !scopes ? ${name} then
      fail "unknown scope ${name}"
    else if length args < scope.arity || !builtins.all named (genList (i: i) scope.arity) then
      fail "${name} expects ${toString scope.arity} nonempty string arguments"
    else
      ok {
        machine = elemAt args 0;
        root = scope.root args;
        rest = genList (i: elemAt args (scope.arity + i)) (length args - scope.arity);
      };
in
{
  inherit homeRoot;

  # The machine and option path of an entry of `settings`, whose key is an
  # option with its arguments.
  projectSetting =
    setting:
    let
      segments = elemAt setting.key 0;
      option = builtins.tail segments;
    in
    bind (projectTarget (builtins.head segments) (elemAt setting.key 1)) (
      target:
      if target.rest != [ ] || option == [ ] then
        fail "invalid option or argument count for ${parser.showOption segments}"
      else
        ok {
          inherit (target) machine;
          path = target.root ++ option;
        }
    );

  # The machine and path where a block applies, and the values for its code.
  projectBlock =
    block:
    bind (projectTarget block.scope block.args) (
      target:
      ok {
        inherit (target) machine;
        path = target.root;
        args = target.rest;
      }
    );
}
