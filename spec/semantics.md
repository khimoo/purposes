# Purpose semantics

This document defines the meaning of the [DSL](../README.md#declare-purposes).
The [shared cases](cases.json) illustrate the rules. Implementations can expose
different APIs and support different subsets. For a shared operation, this
specification determines the expected result.

## Sources

A program is a finite set of sources. Each source has a path and holds rules.
The rules of all sources form one set, and names share one namespace. A name
defined twice, in one source or in two, is invalid. The meaning of a program
depends only on its set of rules and, for each `unsafe` clause, on its place
in a source. Splitting rules among sources, merging
sources, or reordering them changes nothing else.

## Grounding

A concrete call is a rule name and a tuple of values. Validate names, arities,
parameter bindings and acyclicity before expanding calls. Substitute arguments
throughout each clause, including nested list elements. Let C be the finite
set of concrete calls reachable from the roots and candidates, including
those starting calls. Candidates extend C without selecting additional roots.

Values are typed. Lists compare element by element, including order and
multiplicity. Package references compare by symbolic path during compilation.
A target module resolves them against its package set.

## Option paths

An option path is a nonempty sequence of components. Two paths are equal iff
their components are equal. A component can contain a dot, so the dotted
spelling does not identify a path. A report gives `path`, the dotted spelling,
and `segments`, the components.

A prefix map is a finite map from names to sequences of components. It replaces
the first component of each option path declared by a call in C, and keeps the
rest. The destination of an `unsafe` clause is such a path, except that the
empty destination of a bare `unsafe` stays empty. Without a prefix map, every
path stays as declared. With one, a first component that has no entry is an
error, and so is an exact assignment or a membership whose path becomes empty.
Rules outside C need no entry.

Apply the map before building any requirement. The sections below therefore
speak of concrete paths only, and two prefixes that lead to one option can
conflict. Requirements given as evidence already use concrete paths. Values,
including package references, are not option paths.

## Requirements

Represent a requirement R by three finite sets.

- E contains pairs (path, value) for exact assignments.
- M contains pairs (path, value) for membership.
- U contains unsafe blocks.

Write L(E) for all pairs (p, x) where E assigns a list to p and x is a
top-level element of that list. A nested list counts as one element.
The normal form is (E, M ∖ L(E), U). Thus assigning [1, 2] entails membership
of 1. Knowing both members leaves order, multiplicity and other members open.

Define R ⊔ S by taking componentwise union and normalizing. The empty
requirement is the identity ⊥. The join is commutative, associative and idempotent.
Normalization can safely discard an implied membership because later unions
retain the assignment that implies it. Define R ≤ S iff R ⊔ S = S on normal
forms. Equivalently, compare (E, M ∪ L(E), U) by componentwise inclusion.

A path conflicts if it has distinct exact assignments, or if it has an
exact assignment and a residual membership after normalization. Scalars
entail no memberships. Without an exact assignment, any finite collection
of members is consistent. Unsafe blocks never conflict.
A conflict stays in the algebra for diagnostics.
The Nix backend rejects conflicting selections before emitting their values.

## Galois connection

Let r(u) be the join of the direct requirements of u and the requirements
of its callees. Order subsets of C by inclusion. For S ⊆ C and requirements R,

- F(S) = ⨆ { r(u) | u ∈ S }, with F(∅) = ⊥.
- G(R) = { u ∈ C | r(u) ≤ R }.

F(S) ≤ R iff every r(u) for u ∈ S is below R, which is equivalent to
S ⊆ G(R). Hence F is left adjoint to G. The closure G ∘ F adds all calls
entailed by the selection. The interior F ∘ G retains the requirements
supported by satisfied calls. Both operations are monotone and idempotent.

Unsafe blocks participate in the order. A call that needs an unsafe block is in
G(R) only if R contains that block.

## Requirements across configurations

Two configurations can be compiled from different programs, with separate
rule names. They share only option paths and values. Let R be the requirements
that the first places on the second. Let A be requirements that the second
publishes. The check accepts iff R ≤ A.

Let P be the second configuration's selection. It publishes A ≤ F(P),
restricted to paths that its author lists. If R ≤ A, then R ≤ F(P), so the
backend checks on the final values of the second configuration cover R.
The converse fails. A setting outside A, such as a default, gives no evidence,
and the check rejects it.

R and A contain only E and M, over booleans, integers, strings and lists of
these. Package references have no meaning outside their package set. U
is never published, required or checked here. An implementation rejects an R or A
that conflicts, since a conflict has no model. It also rejects a published
form that it cannot interpret completely. R = ⊥ needs no A.

A published manifest is a JSON object with exactly the keys `version`, which is the
integer 1, and `facts`, a list. Each fact has exactly the keys `op`, which is
`set` or `member`, `path`, a dotted option path, and `value`.

## Premises outside the language

Every clause is a call, an exact assignment, a membership or an unsafe block.
No clause states a premise about the world, such as a connected display. F, G
and the backend checks therefore say nothing about such premises. The caller
decides whether they hold when choosing the roots. An implementation must
reject an unknown clause instead of ignoring it. `assume` has no special
meaning: `assume(v)` is a call, and it is invalid unless a rule defines that
name.

## Unsafe blocks

An `unsafe` clause holds a module expression in Nix between Markdown code fences:

````text
audio <= {
  hm.unsafe ```nix
  import ./audio.nix
  ```,
}
````

The names before `unsafe` form the destination, the option path at which the
module applies. A bare `unsafe` has the empty destination, the top level.

The opening fence has three or more backticks, then `nix`, then the end of the
line. The closing fence is the first later line that starts with at least as
many backticks, after optional spaces or tabs, and then holds only blanks or
continues with a comma or a closing brace. Code that contains such a line needs
a longer fence. The code is the exact text between the two fence lines, with
its indentation and its last line break. An implementation does not interpret
it or substitute parameters in it. A block without a closing fence is invalid.

The clause adds to U the block (source, line, column, destination, code), where
line and column locate the opening fence. The place determines the code, so two
blocks are equal iff their places and concrete destinations agree. Several
calls of one rule thus contribute one block, while equal code in two places
gives two blocks. The algebra tracks which calls depend on a block, but not
what it sets.

A relative path in the code starts at the directory of the source. A backend
must include each block once, as a module at its destination, and still check E
and M on the final merged value. These checks catch an unsafe module that
changes a value in E or M. The module remains trusted code. It can set options
outside E and M and act outside option values.

## Shared behavior

For a consistent selection, emit each exact value once. For a path with
only memberships, contribute each required member once in any order.
Check equality or membership again on the final merged option. Other
modules may add elements when only membership is required. Return the
deduplicated unsafe blocks for the caller to verify.

The shared cases cover the forward behavior for acyclic named rules over
a single option p. A string term calls a rule. A one-key object specifies
a set or member clause. Each case selects roots and expects an exact
value, an unordered collection of members, or a conflict. Cases use boolean,
string, small integer and list values. Package identity, validation of unused
rules, reverse queries, prefix maps and unsafe blocks are outside this shared
subset.
