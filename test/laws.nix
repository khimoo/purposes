# The laws of spec/semantics.md, checked exhaustively on small samples. A change
# that breaks one of them breaks the model, whatever the other tests say.
{ pkgs }:
let
  inherit (pkgs) lib;
  algebra = import ../nix/algebra.nix;
  galois = import ../nix/galois.nix;
  ground = import ../nix/ground.nix;
  parser = import ../nix/parser.nix;
  inherit (import ../nix/analysis.nix) analyze explain;
  inherit (algebra)
    below
    empty
    join
    joinAll
    ;

  # Stops with the label and both values of the first failure.
  equal =
    label: expected: actual:
    expected == actual
    || throw "${label}: expected ${lib.generators.toPretty { } expected}, got ${
      lib.generators.toPretty { } actual
    }";
  implies = a: b: !a || b;
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  isSubset = a: b: builtins.all (x: builtins.elem x b) a;
  subsets = lib.foldr (x: rest: rest ++ map (s: [ x ] ++ s) rest) [ [ ] ];
  permutations =
    items:
    if items == [ ] then
      [ [ ] ]
    else
      lib.concatMap (x: map (rest: [ x ] ++ rest) (permutations (lib.remove x items))) items;
  forAll = items: check: builtins.all check items;

  right = result: result.value or (throw "unexpected error: ${result.error}");
  fact = text: algebra.stated (right (parser.parseRequirement text));
  call = text: right (parser.parseCall text);
  block = line: {
    file = "a.dsl";
    inherit line;
    column = 1;
    scope = "nixos";
    args = [ "m" ];
    code = "{ }\n";
  };

  exact = fact "p(m) = [1, [2], 1]";
  one = fact "p(m) has 1";
  two = fact "p(m) has 2";
  nested = fact "p(m) has [2]";
  shorter = fact "p(m) = [1, [2]]";
  reordered = fact "p(m) = [1, 1, [2]]";
  scalar = fact "p(m) = 1";
  missing = r: map (c: c.missing) (algebra.conflicts r);

  samples = [
    empty
    exact
    one
    two
    nested
    shorter
    reordered
    scalar
    (join exact two)
    (fact ''p(m) = "1"'')
    (fact "p(m) = true")
    (fact "p(m) = []")
    (fact "p(m) = [pkgs.a.b, pkgs.a]")
    (fact "p(m) has pkgs.a.b")
    (fact "p(other) has 1")
    (fact "q(m) = [1]")
    (fact ''p."q.r"(m) has 1'')
    (algebra.embed (block 1))
    (join (algebra.embed (block 2)) one)
  ];

  # E and M ∪ L(E) as sets. Requirements compare by inclusion of this expansion,
  # which the test computes without the join.
  expansion =
    r:
    lib.unique (
      lib.concatMap (
        s:
        [ s ]
        ++ lib.optionals (s.op == "set" && builtins.isList s.value) (
          map (value: {
            op = "member";
            inherit (s) key;
            inherit value;
          }) s.value
        )
      ) (algebra.settings r)
      ++ algebra.unsafeBlocks r
    );

  semilattice =
    assert forAll samples (
      x:
      equal "the join is idempotent" x (join x x)
      && equal "empty is a left identity" x (join empty x)
      && equal "empty is a right identity" x (join x empty)
      && below empty x
    );
    assert forAll samples (
      x:
      forAll samples (
        y:
        equal "the join is commutative" (join x y) (join y x)
        && equal "below follows the join" (join x y == y) (below x y)
        && equal "below is inclusion of expansions" (isSubset (expansion x) (expansion y)) (below x y)
        && below x (join x y)
        && implies (below x y && below y x) (x == y)
        && forAll samples (
          z:
          equal "the join is associative" (join (join x y) z) (join x (join y z))
          && equal "joinAll is the iterated join" (join (join x y) z) (joinAll [
            x
            y
            z
          ])
          && equal "the join is the least upper bound" (below x z && below y z) (below (join x y) z)
        )
      )
    );
    assert forAll samples (
      x:
      let
        parts = map (a: algebra.settings a ++ algebra.unsafeBlocks a) (algebra.atoms x);
      in
      forAll parts (entries: equal "an atom holds one entry" 1 (builtins.length entries))
      && isSubset (lib.concatLists parts) (expansion x)
      && isSubset (expansion x) (lib.concatLists parts)
    );
    assert forAll samples (
      x:
      equal "settings and blocks rebuild a requirement" x (
        joinAll (map algebra.setting (algebra.settings x) ++ map algebra.embed (algebra.unsafeBlocks x))
      )
    );
    true;

  normalForm =
    assert equal "a list entails its top-level members" exact (joinAll [
      one
      nested
      exact
    ]);
    assert !below exact (join one nested);
    assert equal "a nested element is not a member" [ [ 2 ] ] (missing (join exact two));
    assert equal "a scalar has no members" [ [ 1 ] ] (missing (join scalar one));
    assert equal "order and multiplicity matter" [ 3 ] (
      map (c: builtins.length c.values) (
        algebra.conflicts (joinAll [
          exact
          shorter
          reordered
        ])
      )
    );
    assert equal "members alone never conflict" [ ] (algebra.conflicts (join one two));
    assert equal "keys are independent" [ ] (algebra.conflicts (join scalar (fact "p(other) = 2")));
    assert equal "a package compares by its path" [ [ { ref = "pkgs.a"; } ] ] (
      missing (join (fact "p(m) = [pkgs.a.b]") (fact "p(m) has pkgs.a"))
    );
    # Conflicts are monotone: joining more never resolves one.
    assert forAll samples (
      x:
      forAll samples (
        y: isSubset (map (c: c.key) (algebra.conflicts x)) (map (c: c.key) (algebra.conflicts (join x y)))
      )
    );
    # Only the constructors make requirements.
    assert forAll
      [
        { }
        (removeAttrs exact [ "_type" ])
        (exact // { extra = 1; })
        (exact // { inherit (one) members; })
        (one // { members = builtins.mapAttrs (_: row: row // { values = { }; }) one.members; })
      ]
      (
        forged:
        fails (join forged empty)
        && fails (join empty forged)
        && fails (below forged one)
        && fails (algebra.settings forged)
        && fails (algebra.unsafeBlocks forged)
        && fails (algebra.conflicts forged)
      );
    assert forAll [
      null
      1.5
      { }
      {
        ref = "a";
        b = 1;
      }
      (x: x)
    ] (v: fails (algebra.assign [ "k" ] v) && fails (algebra.member [ "k" ] v));
    true;

  program = ''
    bundle(m) <= { member(m), exact(m), member(m) }
    exact(m) <= { p(m) = [1], member(m) }
    member(m) <= { 1 in p(m), nixos.unsafe(m) ```nix
      import ./module.nix
    ``` }
    extra(m) <= { p(m) has 2 }
    empty <= {}
    select { bundle(box), bundle(box) }
  '';
  source = name: text: { inherit name text; };
  run =
    text: candidates:
    analyze {
      sources = [ (source "a.dsl" text) ];
      candidates = map call candidates;
    };
  analysis = right (
    run program [
      "extra(box)"
      "empty"
    ]
  );
  inherit (analysis) connection;
  inherit (connection)
    lower
    upper
    closure
    interior
    ;
  id = text: ground.callId (call text);
  universe = map (node: ground.callId node.call) analysis.nodes;
  node = name: lib.findFirst (n: n.call.name == name) null analysis.nodes;
  rows = map (n: n.transitive) analysis.nodes;
  # Every join of transitive requirements, and evidence unrelated to them.
  evidence = map joinAll (subsets rows) ++ samples ++ map (s: join s (lower universe)) samples;
  sort = lib.sort lib.lessThan;

  adjunction =
    assert equal "universe" 5 (builtins.length universe);
    assert forAll (subsets universe) (
      s:
      forAll evidence (
        r: equal "F(S) <= R iff S is a subset of G(R)" (below (lower s) r) (isSubset s (upper r))
      )
    );
    assert forAll (subsets universe) (
      s:
      equal "the closure is idempotent" (closure s) (closure (closure s))
      && isSubset s (closure s)
      && equal "F G F = F" (lower s) (lower (closure s))
      && equal "the closure is G after F" (upper (lower s)) (closure s)
      && forAll (subsets universe) (
        t:
        equal "F preserves joins" (join (lower s) (lower t)) (lower (s ++ t))
        && implies (isSubset s t) (below (lower s) (lower t) && isSubset (closure s) (closure t))
      )
    );
    assert forAll evidence (
      r:
      equal "the interior is idempotent" (interior r) (interior (interior r))
      && below (interior r) r
      && equal "G F G = G" (upper r) (upper (interior r))
      && equal "the interior is F after G" (lower (upper r)) (interior r)
    );
    assert equal "F of nothing is empty" empty (lower [ ]);
    assert equal "only select creates roots" [ (call "bundle(box)") ] analysis.report.roots;
    assert equal "ordered direct calls" [
      (call "member(box)")
      (call "exact(box)")
    ] (node "bundle").calls;
    assert equal "the closure adds the empty candidate" (sort [
      (id "bundle(box)")
      (id "member(box)")
      (id "exact(box)")
      (id "empty")
    ]) (closure analysis.selected);
    assert equal "a value for one machine cannot satisfy another" [ (id "empty") ] (
      upper (fact "p(elsewhere) = [1]")
    );
    assert equal "no evidence for unsafe" [ (id "empty") ] (upper (fact "p(box) = [1]"));
    assert equal "normalization removes implied members" 1 (
      builtins.length (algebra.settings analysis.forward)
    );
    assert equal "a shared block is inherited once" 1 (
      builtins.length (algebra.unsafeBlocks analysis.forward)
    );
    # The report has no second way to compute a query.
    assert equal "closure in the report" (closure analysis.selected) (
      sort (map ground.callId analysis.report.closure)
    );
    assert fails (lower [ (id "unknown") ]);
    assert fails ((right (run program [ ])).connection.lower [ (id "extra(box)") ]);
    true;

  explanations =
    let
      program = ''
        exact(m) <= { p(m) = [1, 2], shared(m) }
        part(m) <= { 1 in p(m) }
        outer(m) <= { inner(m), shared(m), q(m) = 1 }
        inner(m) <= { shared(m) }
        again(m) <= { q(m) = 1 }
        shared(m) <= { r(m) has 1, nixos.unsafe(m) ```nix
          { }
        ``` }
        tag(m, x) <= { t(m) has x, nixos.unsafe(m) ```nix
          { }
        ``` }
        idle(m) <= {}
        unselected(m) <= { exact(m), u(m) = 1 }
        select {
          exact(box), part(box), outer(box), inner(box), again(box)
          tag(box, 1), tag(box, 2), idle(box)
        }
      '';
      analysis = right (run program [ "unselected(box)" ]);
      inherit (analysis) forward nodes selected;
      inherit (analysis.connection) lower;
      explanation = explain analysis;
      roots = analysis.report.roots;
      universe = map (n: ground.callId n.call) nodes;
      nodeOf = c: lib.findFirst (n: n.call == c) null nodes;
      reach = calls: lib.unique (lib.concatMap (c: [ c ] ++ reach (nodeOf c).calls) calls);
      atom =
        entry:
        if entry ? code then
          algebra.embed entry
        else
          algebra.stated {
            inherit (entry) op args value;
            option = right (parser.parseOption entry.option);
          };
      needing = a: calls: builtins.filter (c: below a (lower [ (ground.callId c) ])) calls;
      calls = map (entry: entry.call);

      isEdge = from: to: builtins.elem to (nodeOf from).calls;
      explains =
        a: reason:
        equal "the declaring calls" (calls (builtins.filter (n: below a n.direct) nodes)) (
          calls reason.declaredBy
        )
        && equal "the roots that need an atom" (needing a roots) (map (r: r.root) reason.requiredBy)
        && forAll reason.requiredBy (
          { root, chain }:
          equal "a chain starts at its root" root (builtins.head chain)
          && equal "a chain ends at a declaring call" true (
            builtins.elem (lib.last chain) (calls reason.declaredBy)
          )
          && equal "a chain follows calls" true (
            builtins.all lib.id (lib.zipListsWith isEdge chain (builtins.tail chain))
          )
        );

      removal =
        target:
        let
          remaining = lib.remove target roots;
          after = lower (map ground.callId remaining);
          inherit (right (explanation.remove target)) removed kept;
          entries = part: part.settings ++ part.unsafe;
          lost = joinAll (map atom (entries removed));
        in
        equal "what stays and what goes make up the selection" forward (join after lost)
        && forAll (entries removed) (
          entry: equal "a removed entry still holds" false (below (atom entry) after)
        )
        && equal "the removed calls" (sort (
          map ground.callId (lib.subtractLists (reach remaining) (reach roots))
        )) (sort (map ground.callId (calls removed.calls)))
        && forAll (entries kept) (
          entry:
          equal "a kept entry still holds" true (below (atom entry) after)
          && equal "a kept entry lacks a root" false (entry.by == [ ])
          && equal "the roots that keep an entry" (needing (atom entry) remaining) entry.by
        )
        && forAll kept.calls (
          entry:
          equal "a kept call lacks a root" false (entry.by == [ ])
          && equal "the roots that keep a call" (builtins.filter (
            r: builtins.elem entry.call (reach [ r ])
          ) remaining) entry.by
        )
        && equal "the answer accounts for every requirement of the removed calls" true (
          below (joinAll (map (entry: (nodeOf entry.call).direct) removed.calls)) (
            joinAll (
              [
                lost
                (lower (map ground.callId (calls kept.calls)))
              ]
              ++ map atom (entries kept)
            )
          )
        );
      summary =
        text:
        let
          inherit (right (explanation.remove (call text))) removed kept;
          show = part: {
            calls = map (entry: entry.call.name) part.calls;
            settings = map (entry: "${entry.option} ${entry.op} ${builtins.toJSON entry.value}") part.settings;
            unsafe = builtins.length part.unsafe;
          };
        in
        {
          removed = show removed;
          kept = show kept;
        };
      chainOf =
        text:
        map (r: map (c: c.name) r.chain)
          (explanation.whyRequirement (right (parser.parseRequirement text))).requiredBy;
    in
    assert
      let
        atoms = lib.unique (lib.concatMap algebra.atoms (map (n: n.transitive) nodes ++ samples));
        above = map (a: builtins.filter (id: below a (lower [ id ])) universe) atoms;
      in
      forAll (subsets universe) (
        s:
        let
          joined = lower s;
        in
        builtins.all lib.id (
          lib.zipListsWith (
            a: ids:
            equal "an atom below a join is below one of its parts" (builtins.any (id: builtins.elem id ids) s) (
              below a joined
            )
          ) atoms above
        )
      );
    assert forAll roots removal;
    assert equal "a partly retained list" {
      removed = {
        calls = [ "exact" ];
        settings = [ "p set [1,2]" ];
        unsafe = 0;
      };
      kept = {
        calls = [ "shared" ];
        settings = [ "p member 1" ];
        unsafe = 0;
      };
    } (summary "exact(box)");
    assert equal "a block shared by two calls" {
      removed = {
        calls = [ "tag" ];
        settings = [ "t member 1" ];
        unsafe = 0;
      };
      kept = {
        calls = [ ];
        settings = [ ];
        unsafe = 1;
      };
    } (summary "tag(box, 1)");
    assert equal "a redundant root" {
      removed = {
        calls = [ ];
        settings = [ ];
        unsafe = 0;
      };
      kept = {
        calls = [ "inner" ];
        settings = [ ];
        unsafe = 0;
      };
    } (summary "inner(box)");
    assert forAll [ "shared(box)" "unselected(box)" "missing(box)" ] (
      text: (explanation.remove (call text)) ? error
    );
    assert (explanation.whyCall (call "missing(box)")) ? error;
    assert forAll (algebra.settings forward) (
      s:
      explains (algebra.setting s) (
        explanation.whyRequirement {
          inherit (s) op value;
          option = builtins.elemAt s.key 0;
          args = builtins.elemAt s.key 1;
        }
      )
    );
    assert
      let
        blocks =
          (right (
            explanation.whyOption {
              host = "box";
              option = [ "any" ];
            }
          )).candidateUnsafe;
      in
      equal "the blocks of a host" 2 (builtins.length blocks) && forAll blocks (b: explains (atom b) b);
    assert equal "the shortest chains" [
      [
        "exact"
        "shared"
      ]
      [
        "outer"
        "shared"
      ]
      [
        "inner"
        "shared"
      ]
    ] (chainOf "r(box) has 1");
    assert equal "an entailed member" [
      [ "exact" ]
      [ "part" ]
    ] (chainOf "p(box) has 1");
    assert equal "a requirement of nobody" [ ] (chainOf "p(box) has 3");
    true;

  # An operation that retracts a requirement has no adjoint. The test above
  # would reject it, whatever G it came with.
  retraction =
    let
      relation = {
        a = one;
        b = two;
      };
      inherit (galois.fromRelation algebra relation) lower;
      excluding = s: if builtins.elem "b" s then two else lower s;
    in
    assert below (lower [ "a" ]) (lower [
      "a"
      "b"
    ]);
    assert
      !below (excluding [ "a" ]) (excluding [
        "a"
        "b"
      ]);
    true;

  errorOf = result: result.error or (throw "expected an error");
  load =
    sources:
    analyze {
      inherit sources;
      facts = right (ground.factDeclarations { name.alice = "Alice"; });
    };
  rules = source "rules.dsl" ''
    install(m) <= { home.name(m, user(m)) = name(user(m)) }
    unused(m) <= { p(m) = missing(m) }
  '';

  programs =
    assert forAll
      (permutations [
        rules
        (source "facts.dsl" "user(box) = alice")
        (source "use.dsl" "select { install(box) }")
      ])
      (
        order:
        equal "input order and duplicate sources have no effect" (fact "home.name(box, alice) = Alice") (
          (right (load ([ rules ] ++ order))).forward
        )
      );
    assert equal "a duplicate names every definition"
      "a.dsl:2:1: duplicate rule install\nrules.dsl:1:1: duplicate rule install"
      (
        errorOf (load [
          rules
          (source "a.dsl" "\ninstall <= {}")
        ])
      );
    assert equal "a cycle names each of its rules"
      "a.dsl:1:1: cycle among rules: a, b\nb.dsl:1:1: cycle among rules: a, b"
      (
        errorOf (load [
          (source "b.dsl" "b <= { a }")
          (source "a.dsl" "a <= { b } into_the_cycle <= { a }")
        ])
      );
    assert equal "conflicting sources" "rules.dsl: given twice with different text" (
      errorOf (load [
        rules
        (rules // { text = ""; })
      ])
    );
    assert equal "a source needs a name" "a source needs a name" (errorOf (load [ (source "" "") ]));
    assert forAll (lib.mapAttrsToList lib.nameValuePair {
      "a <= {} a <= {}" = "a.dsl:1:1: duplicate rule a\na.dsl:1:9: duplicate rule a";
      "a(x,x) <= {}" = "a.dsl:1:1: in rule a: duplicate parameter x";
      "a(true) <= {}" = "a.dsl:1:1: in rule a: reserved parameter true";
      "a(x, false) <= {}" = "a.dsl:1:1: in rule a: reserved parameter false";
      "unsafe <= {}" = "a.dsl:1:1: unsafe is reserved";
      "a <= {b}" = "a.dsl:1:1: in rule a: undefined call b";
      "a <= {b(1)} b <= {}" = "a.dsl:1:1: in rule a: arity error in b: expected 0, got 1";
      "a(x) <= {a(1)}" = "a.dsl:1:1: cycle among rules: a";
      "a(x) <= {p(m) = x} select { a }" = "arity error in a: expected 1, got 0";
      "select { b }" = "undefined call b";
      "f(x) = 1\nf(x) = 1\nf(x) = 2" = "a.dsl:3:1: conflicting fact f(\"x\") (also at a.dsl:2:1)";
      "a <= {p(m) = f(x)} select { a }" = "a.dsl:1:14: undefined fact f(\"x\")";
      "a(m) <= { p.\"unsafe\"(m) ```nix\n{ }\n``` }" =
        "a.dsl:1:25: unexpected \"```nix\"; expecting \"=\" or has";
      "a <= { p.\"q.r\"(1) = 1 } select { a }" = "expected string arguments for p.\"q.r\"";
      "a <= { p = }" = "a.dsl:1:10: unexpected \"=\"; expecting comma or newline";
      # Columns count characters, and a tab leads to the next multiple of 8.
      "a(m) <= {\n  p(\"雪雪\") = \"é\", }\n\t@" = "a.dsl:3:9: unexpected \"@\"";
      "a <= { 99999999999999999999 in p(m) }" =
        "a.dsl:1:8: the integer 99999999999999999999 does not fit in 64 bits";
      "a <= { p(m) = \"\\0\" }" = "a.dsl:1:15: invalid escape sequence in a string";
    }) ({ name, value }: equal name value (errorOf (run name [ ])));
    true;

  phrases =
    let
      value = text: (right (parser.parseRequirement "p(m) = ${text}")).value;
    in
    assert (parser.parseCall "a() b") ? error;
    assert (parser.parseCall "a(f(x))") ? error;
    assert (parser.parseRequirement "p.(a) = 1") ? error;
    assert (parser.parseRequirement "a(m)") ? error;
    assert equal "bare string in a query" (parser.parseCall "a(\"x\")") (parser.parseCall "a(x)");
    assert equal "bare string in a requirement" (value "\"x\"") (value "x");
    assert equal "both forms of membership" (fact "p(m) has [1, x]") (fact "[1\nx,] in p ( m )");
    assert equal "a quoted segment denotes its text" (fact "p.q(m) has 1") (fact ''1 in p."q"(m)'');
    assert forAll [ "p.q.r(m) = 1" ''p."q"."r"(m) = 1'' ] (
      other:
      !below (fact other) (fact ''p."q.r"(m) = 1'') && !below (fact ''p."q.r"(m) = 1'') (fact other)
    );
    assert forAll [
      ''"p".q(m) = 1''
      ''p."q" = 1''
      ''p(m) = pkgs."a"''
      ''pkgs."a" in p(m)''
    ] (text: (parser.parseRequirement text) ? error);
    assert equal "an option path" [ "a b" "c" "d.e" ] (right (parser.parseOption ''"a b".c . "d.e"''));
    assert forAll [ "" "a." "a b" "a(m)" "a.1" ] (text: (parser.parseOption text) ? error);
    assert equal "escapes" "# \"\\ \tA雪AB\n" (value ''
      "# \"\\ \t\65\38634\x41\&B\
               \\n"'');
    assert equal "integers" [
      (-14)
      12
      0
    ] (value "[-14, 0012, -0]");
    assert equal "names beyond ASCII" "雪-1" (value "雪-1 # comment \" ```nix");
    assert (parser.parseRequirement "p(m) = “x”") ? error;
    assert (parser.parseRequirement "p(m) = 1x") ? error;
    true;

  # Iteration must not depend on the call depth of the evaluator.
  scale =
    let
      count = 3000;
      numbers = lib.genList toString count;
      text = lib.concatMapStrings (n: "r${n}(m) <= {\n  p(m) has ${n}\n}\n") numbers;
      analysis = right (
        run "${text}all(m) <= {\n${
          lib.concatMapStringsSep "\n" (n: "r${n}(m)") numbers
        }\n}\nselect { all(box) }" [ ]
      );
      explanation = explain analysis;
    in
    assert equal "a long program" count (builtins.length analysis.report.forward.settings);
    assert equal "a large removal" count (
      builtins.length (right (explanation.remove (call "all(box)"))).removed.settings
    );
    assert equal "a wide search" [ "all" "r2999" ] (
      map (c: c.name)
        (builtins.head (explanation.whyRequirement (right (parser.parseRequirement "p(box) has 2999")))
          .requiredBy).chain
    );
    true;
in
assert semilattice;
assert normalForm;
assert adjunction;
assert explanations;
assert retraction;
assert programs;
assert phrases;
assert scale;
pkgs.runCommand "purposes-laws" { } "touch $out"
