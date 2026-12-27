# The public functions. They need no system, because nothing is built.
{ lib }:
let
  algebra = import ./algebra.nix;
  backend = import ./backend.nix { inherit lib; };
  ground = import ./ground.nix;
  parser = import ./parser.nix;
  inherit (import ./analysis.nix) analyze;
  inherit (import ./result.nix) bind traverse;

  must = result: if result ? error then throw "purposes: ${result.error}" else result.value;

  # A path or a derivation would become a string with a store path.
  checkInputs =
    value:
    if builtins.isAttrs value then
      !(value ? outPath) && !(value ? __toString) && builtins.all checkInputs (builtins.attrValues value)
    else
      backend.portable value;

  run =
    {
      from,
      facts ? { },
      candidates ? [ ],
      have ? [ ],
    }:
    let
      sources = import ./sources.nix { inherit lib from; };
    in
    assert lib.assertMsg (builtins.isAttrs facts && checkInputs facts)
      "purposes: facts must be nested attribute sets of strings without store paths, integers, booleans or lists of these";
    {
      inherit (sources) load;
      analysis = must (
        bind (ground.factDeclarations facts) (
          facts:
          bind (traverse parser.parseCall candidates) (
            candidates:
            bind (traverse parser.parseRequirement have) (
              have:
              analyze {
                inherit (sources) sources;
                inherit facts candidates;
                have = algebra.joinAll (map algebra.stated have);
              }
            )
          )
        )
      );
    };
in
{
  # The modules that a program requires: { nixos; standalone; }.
  compile =
    {
      from,
      facts ? { },
    }:
    let
      result = run { inherit from facts; };
    in
    backend.plan {
      inherit (result) load;
      inherit (result.analysis) forward nodes;
    };

  # The report of the command line, as an attribute set. `candidates` and `have`
  # are lists of strings in the syntax of --candidate and --have.
  analyze = arguments: (run arguments).analysis.report;
}
