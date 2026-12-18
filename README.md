# Purposes

`purposes` compiles purpose declarations into a finite relation between concrete calls and their requirements.

The [mathematical specification](spec/semantics.md) defines requirements, conflicts and the Galois connection. Run `nix flake check` to check the compiler against the [shared cases](spec/cases.json) and exercise the Nix backend.

## Build and run

```sh
cabal build all
cabal test
cabal run purposes -- examples/purposes.dsl 'development("Iosevka")' \
  --candidate sync --have 'services.ssh.enable = true'
cabal exec -- runghc -package=purposes examples/Library.hs
```

The CLI accepts repeatable roots, `--candidate CALL`, and `--have FACT`. Supply at least one root or candidate. The CLI writes a JSON report with the forward requirements, satisfied calls, closure, interior, assignment conflicts, and grounded nodes. Each node reports its direct calls, direct requirements, and transitive requirements. Assumptions have a separate list alongside facts.

## Declare purposes

Use `name(parameters) <= { clauses }` to define a rule. You can omit empty parentheses. Separate clauses with commas and use whitespace between tokens. A clause can call another rule, assign a value with `path = value`, require a member with `path has value` or `value in path`, or assert `assume(value)`. Values include strings, integers with an optional minus sign, booleans, symbolic `pkgs.*` references, finite lists, and rule parameters. Write a list as `[value, ...]`. A list can hold any value, including parameters, `[]`, and other lists, as in `fonts.monospace = [font, "Noto Sans Mono"]`. Lists have no operations. See [purposes.dsl](examples/purposes.dsl) for a complete example.

`path = [a, b]` requires exactly that list: order and multiplicity matter. Membership requirements accumulate in a set and look only at top-level elements. An exact list satisfies a membership of each element it contains, so `p = [1, 2]` satisfies `p has 2`, and reports omit a membership that the list at the same path already contains. Assignments to the same path form a conflict when they require distinct values. An assignment also conflicts with a membership whose value it does not contain, including a scalar assignment. In the JSON report such a conflict lists those values under `missing`. To satisfy a purpose that requires an assumption, supply that assumption explicitly in `--have` or in the typed query's requirements.

## Use the library

```haskell
parse       :: Text -> Either ParseError Parsed
validate    :: Parsed -> Either ValidationError Validated
instantiate :: Validated -> Query -> Either Error Grounded
relation    :: Grounded -> Connection Purposes Requirements
```

Use `parseName` and `parsePath` to construct names and paths. Build ground calls with `Call` and values such as `Number` or `Package`. Use `requirement` to build requirements from `Assign`, `Member`, or `Assume`. Combine requirements with `(<>)` and use `mempty` for an empty set. `parseCall` and `parseFact` accept ground DSL expressions. [Library.hs](examples/Library.hs) runs the pipeline with a typed query.

Instantiating a query checks each root and candidate, then expands their dependencies. `groundedNodes` provides the resulting graph.

- `lower connection (rootPurposes grounded)` collects the roots' requirements.
- `upper connection (queryHave query)` finds calls whose requirements are all present.
- `closure` finds all calls satisfied by a selection's requirements. `interior` collects the requirements of all calls satisfied by a given set of requirements.

Use `selectPurposes` to check a custom set of calls against the grounded graph. `lower` raises `PurposeOutsideUniverse` if the selection contains a call outside that relation's graph. Use `purposeCalls`, `requirementFacts`, `requirementAssumptions`, and `conflicts` to read results. `conflictDetails` also gives each conflict's missing members. `ruleNames` lists the rules a parsed source declares, in declaration order.

The `Galois` module also exposes the generic finite relation operations.

## Use a Nix module

Add `inputs.purposes.url = "github:khimoo/purposes";` to your flake. The compiler and Nix backend ship together. This repository defines the DSL, its semantics and the compiler report format.

Save a rule in `access.dsl` alongside the flake.

```text
access(port) <= {
  services.openssh.enable = true,
  networking.firewall.allowedTCPPorts has port
}
```

Use the package set for the machine running the compiler. Add the resulting module to the target system.

```nix
let
  plan = inputs.purposes.lib.compile {
    inherit pkgs;
    src = ./access.dsl;
    roots = [ "access(22)" ];
  };
in {
  imports = [ plan.module ];
}
```

Pass `pkgs` from the flake's outputs scope. Reading the report uses import from derivation during evaluation. A root conflict stops evaluation. The module resolves package references with the target package set and checks the merged option values through assertions. Inspect `plan.assumptions` separately. The module cannot verify an external assumption.

For a custom planner, `Purposes.JSON.jsonFacts` encodes the same facts as the CLI's `forward.facts`. Split each dotted path into option segments before passing the facts to `lib.moduleFor`. Each fact carries an `op` of `set` or `member`, a `path`, and a `value`. Keep package references symbolic as `{"ref":"pkgs.git"}`. Pass one group of facts per module evaluation scope.
