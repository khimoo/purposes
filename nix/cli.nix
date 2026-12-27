# Evaluated by cli/purposes.py. The request file is a JSON object with the
# sources and with the arguments in command-line order.
{ request }:
let
  algebra = import ./algebra.nix;
  ground = import ./ground.nix;
  parser = import ./parser.nix;
  inherit (import ./analysis.nix) analyze;
  inherit (import ./result.nix)
    bind
    fail
    ok
    traverse
    ;

  input = builtins.fromJSON (builtins.readFile request);

  prefix = label: result: if result ? error then fail "${label}: ${result.error}" else result;
  read =
    argument:
    if argument ? candidate then
      bind (prefix "--candidate" (parser.parseCall argument.candidate)) (call: ok { inherit call; })
    else if argument ? have then
      bind (prefix "--have" (parser.parseRequirement argument.have)) (
        r: ok { requirement = algebra.stated r; }
      )
    else if argument ? facts then
      bind (prefix "--facts" (ground.factDeclarations argument.facts)) (facts: ok { inherit facts; })
    else
      fail argument.error;
  collect = field: builtins.concatMap (item: if item ? ${field} then [ item.${field} ] else [ ]);
in
bind (traverse read input.arguments) (
  arguments:
  bind (analyze {
    inherit (input) sources;
    facts = builtins.concatLists (collect "facts" arguments);
    candidates = collect "call" arguments;
    have = algebra.joinAll (collect "requirement" arguments);
  }) (result: ok result.report)
)
