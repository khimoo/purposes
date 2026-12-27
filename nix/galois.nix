# Bounded join-semilattices and Galois connections, for any carrier. This file
# knows neither the DSL nor NixOS.
{
  # The caller supplies a commutative, associative, idempotent join with
  # identity `empty`. The order and finite joins follow from it.
  mkJoinSemilattice =
    { empty, join }:
    {
      inherit empty join;
      below = x: y: join x y == y;
      # Associativity permits a balanced tree, which keeps the intermediate
      # joins small and the evaluation stack shallow.
      joinAll =
        items:
        let
          go =
            start: count:
            if count == 0 then
              empty
            else if count == 1 then
              builtins.elemAt items start
            else
              let
                half = count / 2;
              in
              join (go start half) (go (start + half) (count - half));
        in
        go 0 (builtins.length items);
    };

  # `relation` maps each element of a finite universe to its least upper
  # requirement. A subset of the universe is a sorted list of attribute names.
  fromRelation =
    semilattice: relation:
    let
      row =
        element:
        relation.${element} or (throw "purposes: purpose outside the grounded universe: ${element}");
      lower = subset: semilattice.joinAll (map row subset);
      upper =
        bound:
        builtins.filter (element: semilattice.below relation.${element} bound) (
          builtins.attrNames relation
        );
    in
    {
      inherit lower upper;
      closure = subset: upper (lower subset);
      interior = bound: lower (upper bound);
    };
}
