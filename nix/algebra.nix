# Requirements in the normal form (E, M \ L(E), U) of spec/semantics.md.
#
# Only the constructors below build a requirement, and every consumer goes
# through an operation or observation that calls `open`. A hand-made attribute
# set that breaks M ∩ L(E) = ∅ therefore stops evaluation.
let
  inherit (builtins)
    attrNames
    attrValues
    filter
    mapAttrs
    ;
  galois = import ./galois.nix;
  value = import ./value.nix;

  tag = "purposes-requirement";

  # `exact` and `members` map the identity of a key to the key and its set of
  # values. Sets are attribute sets by identity, so `==` compares requirements.
  seal =
    {
      exact ? { },
      members ? { },
      blocks ? { },
    }:
    {
      _type = tag;
      inherit exact blocks;
      members = residual exact members;
    };

  open =
    requirement:
    if
      builtins.isAttrs requirement
      && requirement._type or null == tag
      &&
        attrNames requirement == [
          "_type"
          "blocks"
          "exact"
          "members"
        ]
      && residual requirement.exact requirement.members == requirement.members
    then
      requirement
    else
      throw "purposes: not a requirement in normal form; use the constructors of nix/algebra.nix";

  set =
    items:
    builtins.listToAttrs (
      map (item: {
        name = value.id item;
        value = item;
      }) items
    );

  # L(E) at one key: the top-level elements of the assigned lists.
  listed =
    row: set (builtins.concatMap (v: if builtins.isList v then v else [ ]) (attrValues row.values));

  # M \ L(E), without keys that have no member left.
  residual =
    exact: members:
    let
      rows = mapAttrs (
        id: row:
        if exact ? ${id} then
          row // { values = removeAttrs row.values (attrNames (listed exact.${id})); }
        else
          row
      ) members;
    in
    removeAttrs rows (filter (id: rows.${id}.values == { }) (attrNames rows));

  union =
    a: b:
    b
    // mapAttrs (
      id: row: if b ? ${id} then row // { values = row.values // b.${id}.values; } else row
    ) a;

  single = key: v: {
    ${value.id key} = {
      inherit key;
      values = set [ v ];
    };
  };

  lattice = galois.mkJoinSemilattice {
    empty = seal { };
    join =
      x: y:
      let
        a = open x;
        b = open y;
      in
      seal {
        exact = union a.exact b.exact;
        members = union a.members b.members;
        blocks = a.blocks // b.blocks;
      };
  };

  # A key is any DSL value. The compiler uses an option with its arguments, and
  # the backend uses a concrete option path.
  assign = key: v: seal { exact = single key v; };
  member = key: v: seal { members = single key v; };

  # The requirement that one entry of `settings` states.
  setting = s: if s.op == "set" then assign s.key s.value else member s.key s.value;

  rowsOf = rows: value.sortOn (row: value.encode row.key) (attrValues rows);
  valuesOf = row: value.sortOn value.encode (attrValues row.values);
  blockOrder = block: [
    block.file
    block.line
    block.column
    block.scope
    (value.encode block.args)
    block.code
  ];
in
lattice
// {
  inherit assign member setting;
  embed =
    block:
    seal {
      blocks.${builtins.toJSON (blockOrder block)} = {
        inherit (block)
          file
          line
          column
          scope
          args
          code
          ;
      };
    };

  # The same for the compiler's keys, where `option` is a list of name segments.
  stated =
    {
      op,
      option,
      args,
      value,
    }:
    setting {
      inherit op value;
      key = [
        option
        args
      ];
    };

  # Assignments, then residual memberships, each in key and value order.
  settings =
    requirement:
    let
      r = open requirement;
      list =
        op: rows:
        builtins.concatMap (
          row:
          map (v: {
            inherit op;
            inherit (row) key;
            value = v;
          }) (valuesOf row)
        ) (rowsOf rows);
    in
    list "set" r.exact ++ list "member" r.members;

  unsafeBlocks = requirement: value.sortOn blockOrder (attrValues (open requirement).blocks);

  # The parts that a requirement joins and that do not split further: E, M ∪ L(E)
  # and U, each entry as a requirement of its own. Such a part lies below a join
  # iff it lies below one of the joined requirements.
  atoms =
    requirement:
    let
      r = open requirement;
      entries =
        state: values: rows:
        builtins.concatMap (row: map (state row.key) (attrValues (values row))) (attrValues rows);
    in
    entries assign (row: row.values) r.exact
    ++ entries member listed r.exact
    ++ entries member (row: row.values) r.members
    ++ map (id: seal { blocks.${id} = r.blocks.${id}; }) (attrNames r.blocks);

  # In normal form, a key with an exact value conflicts iff it has a second
  # exact value or any member left.
  conflicts =
    requirement:
    let
      r = open requirement;
    in
    filter (conflict: builtins.length conflict.values > 1 || conflict.missing != [ ]) (
      map (row: {
        inherit (row) key;
        values = valuesOf row;
        missing = valuesOf (r.members.${value.id row.key} or { values = { }; });
      }) (rowsOf r.exact)
    );
}
