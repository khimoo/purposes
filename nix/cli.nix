# Evaluated by cli/purposes.py. The request file is a JSON object with the
# sources and with the arguments in command-line order. A subcommand adds its
# question as `why` or `remove`.
{ request }:
let
  algebra = import ./algebra.nix;
  ground = import ./ground.nix;
  parser = import ./parser.nix;
  inherit (import ./analysis.nix) analyze explain;
  inherit (import ./scopes.nix) homeRoot;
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

  # Turns the result of the analysis into the answer. A question about a call
  # adds it as a candidate, because the selection need not reach it.
  answer =
    {
      candidates ? [ ],
      from,
    }:
    ok { inherit candidates from; };
  question =
    if input ? remove then
      bind (prefix "remove" (parser.parseCall input.remove)) (
        call: answer { from = result: prefix "remove" ((explain result).remove call); }
      )
    else if input ? why && input.why ? option then
      bind (prefix "why" (parser.parseOption input.why.option)) (
        path:
        answer {
          from =
            result:
            ok (
              (explain result).whyOption {
                inherit (input.why) host;
                option = (if input.why ? user then homeRoot input.why.user else [ ]) ++ path;
              }
            );
        }
      )
    else if input ? why then
      let
        requirement = parser.parseRequirement input.why.target;
        call = parser.parseCall input.why.target;
      in
      if requirement ? value then
        answer { from = result: ok ((explain result).whyRequirement requirement.value); }
      else if call ? value then
        answer {
          candidates = [ call.value ];
          from = result: ok ((explain result).whyCall call.value);
        }
      else
        fail "why: expected '<host> <option>', a call, or a requirement"
    else
      answer { from = result: ok result.report; };
in
bind (traverse read input.arguments) (
  arguments:
  bind question (
    { candidates, from }:
    bind (analyze {
      inherit (input) sources;
      facts = builtins.concatLists (collect "facts" arguments);
      candidates = collect "call" arguments ++ candidates;
      have = algebra.joinAll (collect "requirement" arguments);
    }) from
  )
)
