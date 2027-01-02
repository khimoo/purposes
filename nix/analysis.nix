# Answers every query about a program through one Galois connection.
let
  algebra = import ./algebra.nix;
  galois = import ./galois.nix;
  ground = import ./ground.nix;
  parser = import ./parser.nix;
  scopes = import ./scopes.nix;
  value = import ./value.nix;
  inherit (import ./result.nix) bind fail ok;

  keyFields = key: {
    option = parser.showOption (builtins.elemAt key 0);
    args = builtins.elemAt key 1;
  };

  showSetting = s: { inherit (s) op value; } // keyFields s.key;
  showRequirement = requirement: {
    settings = map showSetting (algebra.settings requirement);
    unsafe = algebra.unsafeBlocks requirement;
  };

  showConflict =
    conflict:
    keyFields conflict.key
    // {
      values = map value.show conflict.values;
    }
    // (if conflict.missing == [ ] then { } else { missing = map value.show conflict.missing; });

  # Returns the parts that the backend needs, with the public report.
  analyze =
    {
      sources,
      facts ? [ ],
      candidates ? [ ],
      have ? algebra.empty,
    }:
    bind (ground.load { inherit sources facts; }) (
      program:
      bind (ground.instantiate program candidates) (
        { roots, nodes }:
        let
          connection = galois.fromRelation algebra (builtins.mapAttrs (_: node: node.transitive) nodes);
          selected = map ground.callId roots;
          forward = connection.lower selected;
          ordered = value.sortOn (node: ground.encodeCall node.call) (builtins.attrValues nodes);
          calls =
            subset:
            let
              chosen = builtins.listToAttrs (
                map (name: {
                  inherit name;
                  value = null;
                }) subset
              );
            in
            map (node: node.call) (builtins.filter (node: chosen ? ${ground.callId node.call}) ordered);
          located = map (node: node // { inherit (program.rules.${node.call.name}) location; }) ordered;
        in
        ok {
          inherit connection forward selected;
          nodes = located;
          report = {
            sources = program.names;
            inherit roots candidates;
            forward = showRequirement forward;
            satisfied = calls (connection.upper have);
            closure = calls (connection.closure selected);
            interior = showRequirement (connection.interior have);
            conflicts = map showConflict (algebra.conflicts forward);
            nodes = map (node: {
              inherit (node) call calls location;
              direct = showRequirement node.direct;
              transitive = showRequirement node.transitive;
            }) located;
          };
        }
      )
    );

  # Explains a result of `analyze`: what one selected call adds to the others,
  # and which selected calls are the reason for something.
  explain =
    {
      connection,
      forward,
      nodes,
      report,
      ...
    }:
    let
      inherit (builtins)
        concatMap
        elemAt
        filter
        head
        ;
      setOf =
        ids:
        builtins.listToAttrs (
          map (name: {
            inherit name;
            value = null;
          }) ids
        );
      graph = builtins.listToAttrs (
        map (node: rec {
          name = ground.callId node.call;
          value = node // {
            id = name;
          };
        }) nodes
      );
      # In the order of the report.
      ordered = map (node: graph.${ground.callId node.call}) nodes;

      # Every call reached from the given ones, with a shortest chain of calls to
      # it. The closure visits breadth first and keeps the first way to a call.
      walk =
        calls:
        builtins.genericClosure {
          startSet = map (call: {
            key = ground.callId call;
            chain = [ call ];
          }) calls;
          # Forcing the chain here keeps long ones off the stack.
          operator =
            step:
            builtins.seq step.chain (
              map (call: {
                key = ground.callId call;
                chain = step.chain ++ [ call ];
              }) graph.${step.key}.calls
            );
        };
      reached = calls: setOf (map (step: step.key) (walk calls));

      roots = map (call: rec {
        inherit call;
        id = ground.callId call;
        requirement = connection.lower [ id ];
        steps = walk [ call ];
        reaches = setOf (map (step: step.key) steps);
      }) report.roots;

      place = node: { inherit (node) call location; };
      # The roots that `need` selects, each with its way to the nearest call in
      # `targets`, a set of identities.
      requiredBy =
        need: targets:
        map (root: {
          root = root.call;
          inherit (head (filter (step: targets ? ${step.key}) root.steps)) chain;
        }) (filter need roots);

      # The reason for an atom: the calls that state it themselves, and the roots
      # that need it.
      reason =
        atom:
        let
          declaring = filter (node: algebra.below atom node.direct) ordered;
        in
        {
          declaredBy = map place declaring;
          requiredBy = requiredBy (root: algebra.below atom root.requirement) (
            setOf (map (node: node.id) declaring)
          );
        };
    in
    {
      # What the selection loses without `target`, and what the calls that it
      # loses share with the remaining ones.
      remove =
        target:
        let
          id = ground.callId target;
          remaining = filter (root: root.id != id) roots;
          after = connection.lower (map (root: root.id) remaining);
          before = reached report.roots;
          still = reached (map (root: root.call) remaining);

          lost = filter (node: before ? ${node.id} && !still ? ${node.id}) ordered;
          frontier = setOf ([ id ] ++ concatMap (node: map ground.callId node.calls) lost);
          kept = filter (node: frontier ? ${node.id} && still ? ${node.id}) ordered;

          # The kept calls account for these requirements already.
          covered = connection.lower (map (node: node.id) kept);
          removedAtoms = filter (atom: !algebra.below atom after) (algebra.atoms forward);
          keptAtoms = filter (atom: algebra.below atom after && !algebra.below atom covered) (
            algebra.atoms (algebra.joinAll (map (node: node.direct) lost))
          );

          by = need: { by = map (root: root.call) (filter need remaining); };
          needs = atom: root: algebra.below atom root.requirement;
        in
        if !builtins.any (root: root.id == id) roots then
          fail "${ground.showCall target} is not selected"
        else
          ok {
            inherit target;
            removed = {
              calls = map place lost;
            }
            // showRequirement (algebra.joinAll removedAtoms);
            kept =
              let
                rest = algebra.joinAll keptAtoms;
              in
              {
                calls = map (node: place node // by (root: root.reaches ? ${node.id})) kept;
                settings = map (s: showSetting s // by (needs (algebra.setting s))) (algebra.settings rest);
                unsafe = map (b: b // by (needs (algebra.embed b))) (algebra.unsafeBlocks rest);
              };
          };

      # The settings of `host` at an option path, above it or below it. The unsafe
      # blocks are those that could define the option, because the DSL cannot tell
      # what they set.
      whyOption =
        { host, option }:
        let
          overlaps =
            path:
            let
              shared = builtins.genList (i: i) (
                if builtins.length path < builtins.length option then
                  builtins.length path
                else
                  builtins.length option
              );
            in
            builtins.all (i: elemAt path i == elemAt option i) shared;
          # Other scopes than those of the backend have no place on a machine.
          lies = place: place ? value && place.value.machine == host && overlaps place.value.path;
        in
        {
          kind = "option";
          inherit host;
          option = parser.showOption option;
          path = option;
          settings = map (s: showSetting s // reason (algebra.setting s)) (
            filter (s: lies (scopes.projectSetting s)) (algebra.settings forward)
          );
          hostUnsafe = map (b: b // reason (algebra.embed b)) (
            filter (b: lies (scopes.projectBlock b)) (algebra.unsafeBlocks forward)
          );
        };

      # `requirement` is a parsed requirement, which states a single atom.
      whyRequirement =
        requirement:
        let
          atom = algebra.stated requirement;
        in
        {
          kind = "requirement";
          requirement = showSetting (head (algebra.settings atom));
          active = algebra.below atom forward;
        }
        // reason atom;

      # `call` has to be a root or a candidate of the analysis.
      whyCall =
        call:
        let
          id = ground.callId call;
          reasons = requiredBy (root: root.reaches ? ${id}) { ${id} = null; };
        in
        {
          kind = "call";
          inherit (graph.${id}) call location;
          reached = reasons != [ ];
          covered = builtins.elem id (connection.closure (map (root: root.id) roots));
          requiredBy = reasons;
        };
    };
in
{
  inherit analyze explain;
}
