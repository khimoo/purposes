# Purposes

`purposes` compiles purpose declarations into a finite relation between concrete calls and their requirements.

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
