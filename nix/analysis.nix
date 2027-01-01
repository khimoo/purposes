# Answers every query about a program through one Galois connection.
let
  algebra = import ./algebra.nix;
  galois = import ./galois.nix;
  ground = import ./ground.nix;
  parser = import ./parser.nix;
  value = import ./value.nix;
  inherit (import ./result.nix) bind ok;

  keyFields = key: {
    option = parser.showOption (builtins.elemAt key 0);
    args = builtins.elemAt key 1;
  };

  showRequirement = requirement: {
    settings = map (s: { inherit (s) op value; } // keyFields s.key) (algebra.settings requirement);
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
in
{
  inherit analyze;
}
