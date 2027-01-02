# Purposes

A DSL compiler in pure Nix. [spec/semantics.md](spec/semantics.md) defines the
model, and its [Implementation](spec/semantics.md#implementation) section maps
each part of the model to a file. Read both before you change `nix/`.

## The model

Requirements form a bounded join-semilattice (R, ⊔, ⊥) in the normal form
(E, M ∖ L(E), U). Selections and requirements form a Galois connection F ⊣ G.

| Invariant | Enforced by |
| --- | --- |
| Every query comes from one connection | `fromRelation` in `nix/galois.nix`, called once in `nix/analysis.nix` |
| M ∩ L(E) = ∅ in every requirement | the constructors and `open` in `nix/algebra.nix` |
| ⊔ is associative, commutative and idempotent with identity ⊥ | `test/laws.nix` |
| F(S) ≤ R iff S ⊆ G(R) | `test/laws.nix` |
| An atom below F(S) is below F({c}) for some c ∈ S, so `why` and `remove` are complete | `test/laws.nix` |
| Evaluation builds nothing | `test/no-ifd.nix` |

## Adding a feature

1. Express it as an element of the semilattice in `nix/algebra.nix`.
2. Leave `nix/galois.nix` unchanged.
3. Add samples of it to `test/laws.nix`, and keep every law. List its parts in `atoms`, so that `why` and `remove` see them.

A feature that cannot pass step 3 is not monotone. Exclusion, override and
priority are examples: they break the adjunction, so the DSL leaves them to the
NixOS and Home Manager module systems.

## Constraints that the code does not show

- `nix/*.nix` except `default.nix`, `backend.nix` and `sources.nix` use only `builtins`. The CLI evaluates them without nixpkgs and without a store.
- Loops over tokens, lines, clauses and calls use `builtins.genericClosure`. Recursion would reach the call depth limit on long programs.
- Return errors with `nix/result.nix`. `tryEval` hides the message of a `throw`.
- `nix/definitions.nix` cannot import another file. The CLI passes its text to `nix eval --apply`.
- `nix/paths.nix` follows Nix's lexer. If you change it, compare `nix-instantiate --parse` before and after rebasing on nixpkgs files.
- `nix/unicode.json` holds the non-ASCII letters and numbers of Unicode, which regular expressions over bytes cannot express.

## Checks

Run `nix flake check`. For one check, run
`nix build .#checks.x86_64-linux.laws`. New files must be in the Git index before
Nix sees them.
