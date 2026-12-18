# Purpose semantics

This document defines the meaning of the [DSL](../README.md#declare-purposes).
The [shared cases](cases.json) illustrate the rules. Implementations can expose
different APIs and support different subsets. For a shared operation, this
specification determines the expected result.

## Grounding

A concrete call is a rule name and a tuple of values. Validate names, arities,
parameter bindings and acyclicity before expanding calls. Substitute arguments
throughout each clause, including nested list elements. Let U be the finite
set of concrete calls reachable from the roots and candidates, including
those starting calls. Candidates extend U without selecting additional roots.

Values are typed. Lists compare element by element, including order and
multiplicity. Package references compare by symbolic path during compilation.
A target module resolves them against its package set.

## Requirements

Represent a requirement R by three finite sets.

- E contains pairs (path, value) for exact assignments.
- M contains pairs (path, value) for membership.
- A contains the explicit external assumptions.

Write L(E) for all pairs (p, x) where E assigns a list to p and x is a
top-level element of that list. A nested list counts as one element.
The normal form is (E, M ∖ L(E), A). Thus assigning [1, 2] entails membership
of 1. Knowing both members leaves order, multiplicity and other members open.

Define R ⊔ S by taking componentwise union and normalizing. The empty triple
is the identity ⊥. The join is commutative, associative and idempotent.
Normalization can safely discard an implied membership because later unions
retain the assignment that implies it. Define R ≤ S iff R ⊔ S = S on normal
forms. Equivalently, compare (E, M ∪ L(E), A) by componentwise inclusion.

A path conflicts if it has distinct exact assignments, or if it has an
exact assignment and a residual membership after normalization. Scalars
entail no memberships. Without an exact assignment, any finite collection
of members is consistent. A conflict stays in the algebra for diagnostics.
The Nix backend rejects conflicting selections before emitting their values.

## Galois connection

Let r(u) be the join of the direct requirements of u and the requirements
of its callees. Order subsets of U by inclusion. For S ⊆ U and requirements R,

- F(S) = ⨆ { r(u) | u ∈ S }, with F(∅) = ⊥.
- G(R) = { u ∈ U | r(u) ≤ R }.

F(S) ≤ R iff every r(u) for u ∈ S is below R, which is equivalent to
S ⊆ G(R). Hence F is left adjoint to G. The closure G ∘ F adds all calls
entailed by the selection. The interior F ∘ G retains the requirements
supported by satisfied calls. Both operations are monotone and idempotent.

Assumptions participate in the order. G needs explicit evidence for each
assumption. Generating a configuration supplies no such evidence.

## Shared behavior

For a consistent selection, emit each exact value once. For a path with
only memberships, contribute each required member once in any order.
Check equality or membership again on the final merged option. Other
modules may add elements when only membership is required. Return the
deduplicated assumptions for the caller to verify.

The shared cases cover the forward behavior for acyclic named rules over
a single option p. A string term calls a rule. A one-key object specifies
a set, member or assume clause. Each case selects roots and expects an exact
value, an unordered collection of members, or a conflict. Omitted assumptions
default to the empty set. Cases use boolean, string, small integer and list
values. Package identity, validation of unused rules and reverse queries
are outside this shared subset.
