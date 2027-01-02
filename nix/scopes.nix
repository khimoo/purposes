let
  inherit (builtins) elemAt genList length;
  parser = import ./parser.nix;
  inherit (import ./result.nix) fail ok;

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

  onTarget =
    name: args: place:
    let
      scope = scopes.${name};
      named = i: builtins.isString (elemAt args i) && elemAt args i != "";
    in
    if !scopes ? ${name} then
      fail "unknown scope ${name}"
    else if length args < scope.arity || !builtins.all named (genList (i: i) scope.arity) then
      fail "${name} expects ${toString scope.arity} nonempty string arguments"
    else
      place {
        machine = elemAt args 0;
        root = scope.root args;
        rest = genList (i: elemAt args (scope.arity + i)) (length args - scope.arity);
      };

  optionSegments = setting: elemAt setting.key 0;
  targetArguments = setting: elemAt setting.key 1;
in
{
  inherit homeRoot;

  projectSetting =
    setting:
    let
      segments = optionSegments setting;
      option = builtins.tail segments;
    in
    onTarget (builtins.head segments) (targetArguments setting) (
      target:
      if target.rest != [ ] || option == [ ] then
        fail "invalid option or argument count for ${parser.showOption segments}"
      else
        ok {
          inherit (target) machine;
          path = target.root ++ option;
        }
    );

  projectBlock =
    block:
    onTarget block.scope block.args (
      target:
      ok {
        inherit (target) machine;
        path = target.root;
        args = target.rest;
      }
    );
}
