# Purpose semantics

This document defines the meaning of the [DSL](../README.md#write-the-dsl).
The [shared cases](cases.json) illustrate the algebra of requirements.

## Grammar

```text
program   = { fact | rule | selection }
fact      = name arguments "=" value
rule      = name [ "(" [ name { "," name } ] ")" ] "<=" "{" items(clause) "}"
selection = "select" "{" items(call) "}"

clause    = call | setting | unsafe
call      = name [ arguments ]
setting   = option "=" value | option "has" value | value "in" option
option    = name { "." ( name | string ) } arguments
unsafe    = name "." "unsafe" arguments fence

value     = "true" | "false" | integer | string | name | lookup | package | list
lookup    = name arguments
package   = "pkgs" "." name { "." name }
list      = "[" items(value) "]"
arguments = "(" [ value { "," value } ] ")"

items(x)  = [ x { separator x } [ separator ] ]
separator = "," | line break
name      = ( letter | "_" ) { letter | digit | "_" | "-" }
integer   = [ "-" ] digit { digit }
```

A string stands in double quotes, with backslash escapes. A `#` outside strings
and fences starts a comment to the end of the line. Letters and digits after the
first character of a name are those of Unicode. Integers have 64 bits, and
strings contain no null character, because Nix can represent neither.

A location is a 1-based line and column. Columns count code points, and a tab
advances to the column after the next multiple of eight.

These restrictions go beyond the grammar.

- The arguments of a fact are strings, and its value contains no lookup.
- Options and unsafe blocks take at least one argument. Option arguments must evaluate to strings.
- `unsafe` cannot name a rule. `true` and `false` cannot name parameters.

A fence opens with three or more backticks, then `nix`, then the end of the
line. It closes at the first later line that starts with at least as many
backticks, after optional spaces or tabs, and then holds only blanks or
continues with a comma or a closing brace. The code is the exact text between
these two lines. It is neither interpreted nor substituted into. A fence
without a closing line is invalid.

## Programs and the input world

A program is the union of the declarations in all its sources. Rule names share
one namespace, and defining a rule twice is invalid. Source order has no effect.

In a value, a bare name denotes the argument bound to it if it is a parameter of
the enclosing rule, and otherwise its own spelling as a string. A quoted string
always denotes itself. Hence `desktop` and `"desktop"` are identical wherever
`desktop` is no parameter.

A fact such as `server(notes) = desktop` defines one entry of a finite partial
function from string tuples to values. The input world W combines these entries
with facts supplied from outside. The nested object
`{"home":{"desktop":{"alice":"/home/alice"}}}` supplies
`home(desktop, alice) = "/home/alice"`. Repetition changes nothing. Different
values for the same function and arguments invalidate W, even if no rule uses
the entry.

The roots are the union of the calls in all `select` blocks. No other
declaration or input adds a root.

## Grounding

A concrete call is a rule name and a tuple of values. Every call in a rule body
must name a defined rule with the right number of arguments, and calls between
rules must be acyclic. This holds for unreached rules too.

To ground a call, substitute its arguments for the parameters throughout the
body, including nested lists. Evaluate lookups such as
`address(server(notes))` from the inside out against W. A missing entry is an
error only when a root, a candidate or a reached call needs it.

W is fixed before grounding. An equation in a rule body is a requirement and
never changes W.

Let C be the finite set of concrete calls reachable from the roots and
candidates, including those starting calls. Candidates extend C without becoming
roots.

Values are typed, so `true`, `1` and `"1"` differ. Lists compare element by
element, including order and multiplicity. Package references compare by
symbolic path, and only a target module resolves them against its package set.

## Requirements

A **key** is an option name together with its tuple of arguments. Options with
equal names and different arguments are independent. An option name is a list of
segments, and a quoted segment denotes its text. Hence `p."q"` and `p.q` are
identical, while `p."q.r"` and `p.q.r` differ.

Represent a requirement R by three finite sets.

- E contains pairs (key, value) for exact assignments.
- M contains pairs (key, value) for memberships.
- U contains unsafe blocks.

Write L(E) for all pairs (k, x) where E assigns a list to k and x is a
top-level element of that list. A nested list counts as one element.
The normal form is (E, M ∖ L(E), U). Thus assigning [1, 2] entails membership
of 1. Knowing both members leaves order, multiplicity and other members open.

Define R ⊔ S by taking componentwise union and normalizing. The empty
requirement is the identity ⊥. The join is commutative, associative and
idempotent. Normalization can safely discard an implied membership because later
unions retain the assignment that implies it. Define R ≤ S iff R ⊔ S = S on
normal forms. Equivalently, compare (E, M ∪ L(E), U) by componentwise inclusion.

A key conflicts if it has distinct exact assignments, or if it has an exact
assignment and a residual membership after normalization. Scalars entail no
memberships. Without an exact assignment, any finite collection of members is
consistent. Unsafe blocks never conflict. A conflict stays in the algebra for
diagnostics.

## Unsafe blocks

An `unsafe` clause adds to U the block (source, line, column, scope, arguments,
code), where line and column locate the opening fence and the arguments are
concrete. The place determines the code, so two blocks are equal iff their
places and arguments agree. Several calls of one rule contribute one block if
they agree on these, while equal code in two places gives two blocks.

Moving a clause can therefore change its identity. It can also change the
starting directory for relative paths, which is the directory of the source.
The algebra tracks which calls depend on a block, but not what it sets.

## Galois connection

Let r(c) be the join of the direct requirements of c and the requirements
of its callees. Order subsets of C by inclusion. For S ⊆ C and requirements R,

- F(S) = ⨆ { r(c) | c ∈ S }, with F(∅) = ⊥.
- G(R) = { c ∈ C | r(c) ≤ R }.

F(S) ≤ R iff every r(c) for c ∈ S is below R, which is equivalent to
S ⊆ G(R). Hence F is left adjoint to G, and F(A ∪ B) = F(A) ⊔ F(B).

The closure G ∘ F adds all calls entailed by a selection. The interior F ∘ G
retains the requirements supported by satisfied calls. Both operations are
monotone and idempotent.

Unsafe blocks participate in the order. A call that needs an unsafe block is in
G(R) only if R contains that block.

## Explanations

An **atom** is a requirement with a single exact value, a single membership or a
single block. The atoms of R are the entries of E, M ∪ L(E) and U, and R is their
join. For an atom a, a ≤ R ⊔ T iff a ≤ R or a ≤ T, because ≤ is inclusion of
these sets. Hence

a ≤ F(S) iff a ≤ F({c}) for some c ∈ S.

So each atom has calls in S that need it on their own, namely the c ∈ S with
a ≤ F({c}). No atom depends on a combination of calls. A call states an atom if
the atom lies below its direct requirements. Every call that needs an atom
states it or reaches a call that does.

**Why.** For a setting or block in F(S), the answer lists the calls that state it
and the roots that need it. Each root comes with a shortest chain of calls to one
that states it. For a call, the answer lists the roots that reach it, and says
whether the call is in G(F(S)). An option path of a machine selects the settings
of F(S) whose [option path](#nix-backend) on that machine is a prefix of it, or
the reverse.

**Remove.** Let c be a root and S′ = S ∖ {c}. The removed calls are those that S
reaches and S′ does not. The removed requirements are the join of the atoms of
F(S) that are not below F(S′). With F(S′), they join to F(S).

The kept calls are c and the direct callees of removed calls, as far as S′
reaches them. The kept requirements are the join of the atoms of the removed
calls' direct requirements that are below F(S′) and not below the requirements
of the kept calls. Each kept entry lists the roots in S′ that need it.

An exact list has its members as atoms. If one rule assigns [1, 2] and another
requires membership of 1, removing the first removes the list and keeps the
membership.

## Nix backend

The first component of an option name selects a scope. The leading arguments
name the target.

| Key | Machine | Option path |
| --- | --- | --- |
| `nixos.f(m)` | m | f |
| `home.f(m, u)` | m | home-manager.users.u.f |
| `account.f(m, u)` | m | users.users.u.f |

Machine and user names are nonempty strings. Another scope, an empty f and a
wrong number of arguments are errors.

An unsafe block uses the same scopes with f empty. Its module applies at the
system root, at the home root or at `users.users.u`. The backend consumes the
same leading arguments, then applies the code to any remaining values in order.
These values contain no package references. The result is the module.

Within each machine, the backend combines requirements again by option path. This
detects two keys that lead to one option. It rejects every conflict before it
emits a value.

The module for machine m contains all requirements and blocks of m. The
standalone module for (m, u) removes the prefix home-manager.users.u and rejects
any requirement or block elsewhere on m. Other machines enter neither module.

Each module emits an exact value once. For an option with only memberships, it
contributes each member once, and other modules may add elements. It imports each
block once. A relative path in a block starts at the directory of its DSL file
and reaches only the files that `from` covers. The module then checks E and M on
the final merged values through assertions. These checks catch an unsafe module
that changes a value in E or M. The module remains trusted code. It can set
options outside E and M and act outside option values.

Every definition carries the location of a rule that states it, and every block
that of its opening fence. A failed assertion names all rules that state the
exact value, or those that state a missing member.

## Shared cases

Each case in [cases.json](cases.json) gives acyclic named rules over a single
key p. A string term calls a rule. A one-key object specifies a `set` or
`member` clause. The case selects roots and expects an exact value, an unordered
collection of members, or a conflict. Values are booleans, strings, small
integers and lists. Everything else in this document is outside the shared cases.

## Implementation

The implementation consists of Nix functions. Evaluating them builds no
derivation. Each part of the model has one owner and one mechanism that protects
it.

| Model | File | What protects it |
| --- | --- | --- |
| Join-semilattice (⊔, ⊥, ≤) and F ⊣ G | [galois.nix](../nix/galois.nix) | It knows neither the DSL nor NixOS. `mkJoinSemilattice` derives ≤ from ⊔. One `fromRelation` instance yields F, G, G ∘ F and F ∘ G. |
| Normal form (E, M ∖ L(E), U) and conflicts | [algebra.nix](../nix/algebra.nix) | Only constructors build requirements. Every operation rejects a value without the tag or with M ∩ L(E) ≠ ∅. |
| Order and equality of values | [value.nix](../nix/value.nix) | One encoding defines both. |
| Grammar and locations | [lexer.nix](../nix/lexer.nix), [parser.nix](../nix/parser.nix) | Diagnostics are data that tests compare. |
| W, static checks, C and r(c) | [ground.nix](../nix/ground.nix) | W is complete before grounding starts. r(c) is a join over an acyclic graph. |
| `forward`, `closure`, `satisfied`, `interior`, `why`, `remove` | [analysis.nix](../nix/analysis.nix) | All of them come from the same connection. |
| Scopes and option paths | [scopes.nix](../nix/scopes.nix) | The backend and `why` share one table. |
| Definitions of an option in a NixOS configuration | [definitions.nix](../nix/definitions.nix) | The module system's own records of its evaluation. |
| Projection to machines and assertions | [backend.nix](../nix/backend.nix) | Concrete paths become keys of the same algebra, which detects conflicts again. |
| Isolation of sources | [sources.nix](../nix/sources.nix), [paths.nix](../nix/paths.nix) | Blocks see a filtered copy of the source tree. |
| The laws | [laws.nix](../test/laws.nix) | It checks every triple of sample requirements, every subset of a grounded graph against sample evidence, and the removal of every root of a sample selection. |

### What the DSL excludes

F has a right adjoint iff F(∅) = ⊥ and F(A ∪ B) = F(A) ⊔ F(B). Suppose that
selecting c₂ could exclude a package that c₁ requires, or override its value.
Then F({c₁}) ≤ F({c₁, c₂}) would fail, and no G could complete the connection.
Adding a purpose could then break another one.

[Explanations](#explanations) would fail as well. With an override, whether a
value holds depends on the whole selection, so no root needs the value on its
own. Removing a root could then add a requirement that the root had suppressed.

The DSL therefore has no exclusion, no override and no priority. These belong to
the module system below it, for example as `lib.mkForce` or `lib.mkDefault` in a
host module or an `unsafe` block. The DSL is a compiler for monotone contracts.
It states what the merged configuration must satisfy, and the module system
decides everything else. The assertions report a module that changes a declared
requirement, together with the rules that declared it.
