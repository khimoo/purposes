# Validates a program, fixes the input world W and grounds the calls reachable
# from the roots and candidates into a finite graph.
let
  inherit (builtins)
    attrNames
    concatMap
    concatStringsSep
    elemAt
    filter
    genList
    groupBy
    head
    length
    listToAttrs
    ;
  algebra = import ./algebra.nix;
  parser = import ./parser.nix;
  value = import ./value.nix;
  inherit (import ./result.nix)
    bind
    fail
    ok
    traverse
    ;
  inherit (parser) showLocation showOption;

  # A call is { name; args; }. Its identity also serves as an attribute name.
  encodeCall = call: [
    call.name
    (value.encode call.args)
  ];
  callId = call: builtins.toJSON (encodeCall call);
  showCall = call: "${call.name}(${concatStringsSep ", " (map value.show call.args)})";

  distinctCalls =
    calls:
    let
      groups = groupBy (entry: entry.id) (
        genList (index: {
          inherit index;
          id = callId (elemAt calls index);
        }) (length calls)
      );
    in
    map (entry: elemAt calls entry.index) (
      value.sortOn (entry: entry.index) (map (id: head groups.${id}) (attrNames groups))
    );

  # The first name in list order that occurred before, or null.
  repeated =
    names:
    let
      groups = groupBy (i: elemAt names i) (genList (i: i) (length names));
      second = map (name: elemAt groups.${name} 1) (
        filter (name: length groups.${name} > 1) (attrNames groups)
      );
    in
    if second == [ ] then null else elemAt names (head (builtins.sort builtins.lessThan second));

  # Facts from outside: nested attribute sets, one level per argument.
  factDeclarations =
    facts:
    let
      location = {
        file = "--facts";
        line = 1;
        column = 1;
      };
      plain =
        v:
        builtins.isString v
        || builtins.isInt v
        || builtins.isBool v
        || (builtins.isList v && builtins.all plain v);
      collect =
        name: args: v:
        if builtins.isAttrs v then
          bind (traverse (key: collect name (args ++ [ key ]) v.${key}) (attrNames v)) (
            entries: ok (builtins.concatLists entries)
          )
        else if plain v then
          ok [
            {
              inherit location name args;
              value = v;
            }
          ]
        else
          fail "expected a boolean, integer, string or list of these";
    in
    if !builtins.isAttrs facts then
      fail "expected a JSON object of facts"
    else
      bind (traverse (
        name:
        if parser.isName name then
          collect name [ ] facts.${name}
        else
          fail "${value.quote name} is not a name"
      ) (attrNames facts)) (entries: ok (builtins.concatLists entries));

  # W maps the identity of a fact's call to its value.
  buildWorld =
    declarations:
    let
      count = length declarations;
      groups = groupBy (i: callId (elemAt declarations i)) (genList (i: i) count);
      # Pairs of neighbouring declarations of one fact that disagree.
      clashes = concatMap (
        id:
        let
          group = groups.${id};
        in
        filter (pair: (elemAt declarations pair.here).value != (elemAt declarations pair.there).value) (
          genList (i: {
            here = elemAt group (i + 1);
            there = elemAt group i;
          }) (length group - 1)
        )
      ) (attrNames groups);
      clash = head (value.sortOn (pair: pair.here) clashes);
      here = elemAt declarations clash.here;
      there = elemAt declarations clash.there;
    in
    if clashes == [ ] then
      ok (builtins.mapAttrs (_: group: (elemAt declarations (head group)).value) groups)
    else
      fail "${showLocation here.location}: conflicting fact ${showCall here} (also at ${showLocation there.location})";

  findRule =
    rules: call:
    let
      rule = rules.${call.name};
      expected = length rule.parameters;
      actual = length call.args;
    in
    if !rules ? ${call.name} then
      fail "undefined call ${call.name}"
    else if expected != actual then
      fail "arity error in ${call.name}: expected ${toString expected}, got ${toString actual}"
    else
      ok rule;

  callees = rule: concatMap (clause: if clause ? invoke then [ clause.invoke ] else [ ]) rule.clauses;

  # The rules of one cycle in name order, or [ ].
  findCycle =
    rules:
    let
      targets = builtins.mapAttrs (_: rule: map (call: call.name) (callees rule)) rules;
      # Repeatedly removes the rules that call no remaining rule.
      peel =
        remaining:
        let
          kept = filter (name: builtins.any (callee: remaining ? ${callee}) targets.${name}) (
            attrNames remaining
          );
        in
        builtins.intersectAttrs (listToAttrs (
          map (name: {
            inherit name;
            value = null;
          }) kept
        )) remaining;
      rounds = builtins.genericClosure {
        startSet = [
          {
            key = 0;
            left = rules;
          }
        ];
        operator =
          { key, left }:
          let
            next = peel left;
          in
          if length (attrNames next) == length (attrNames left) then
            [ ]
          else
            [
              {
                key = key + 1;
                left = next;
              }
            ];
      };
      stuck = attrNames (elemAt rounds (length rounds - 1)).left;
      reachable =
        name:
        map (step: step.key) (
          builtins.genericClosure {
            startSet = map (key: { inherit key; }) targets.${name};
            operator = step: map (key: { inherit key; }) targets.${step.key};
          }
        );
      # Every stuck rule reaches a cycle, but it need not lie on one.
      first = head (filter (name: builtins.elem name (reachable name)) stuck);
    in
    if stuck == [ ] then
      [ ]
    else
      filter (name: builtins.elem first (reachable name)) (
        builtins.sort builtins.lessThan (reachable first)
      );

  # Returns the names of the rules that the message concerns with the message.
  checkRule =
    rules: rule:
    let
      inherit (rule) name parameters;
      duplicate = repeated parameters;
      reserved = filter (p: p == "true" || p == "false") parameters;
      broken = filter (r: r ? error) (map (findRule rules) (callees rule));
      inRule = message: fail "in rule ${name}: ${message}";
    in
    if name == "unsafe" then
      fail "unsafe is reserved"
    else if duplicate != null then
      inRule "duplicate parameter ${duplicate}"
    else if reserved != [ ] then
      inRule "reserved parameter ${head reserved}"
    else if broken != [ ] then
      inRule (head broken).error
    else
      ok null;

  checkRules =
    declarations:
    let
      rules = listToAttrs (
        map (rule: {
          inherit (rule) name;
          value = rule;
        }) declarations
      );
      duplicate = repeated (map (rule: rule.name) declarations);
      broken = filter (rule: (checkRule rules rule) ? error) declarations;
      cycle = findCycle rules;
      # One line for each definition of the rules concerned.
      concerning =
        names: message:
        fail (
          concatStringsSep "\n" (
            map (rule: "${showLocation rule.location}: ${message}") (
              value.sortOn (rule: [
                rule.location.file
                rule.location.line
                rule.location.column
              ]) (filter (rule: builtins.elem rule.name names) declarations)
            )
          )
        );
    in
    if duplicate != null then
      concerning [ duplicate ] "duplicate rule ${duplicate}"
    else if broken != [ ] then
      concerning [ (head broken).name ] (checkRule rules (head broken)).error
    else if cycle != [ ] then
      concerning cycle "cycle among rules: ${concatStringsSep ", " cycle}"
    else
      ok rules;

  # Sources are { name; text; }. Neither their order nor a repeated source with
  # the same text has an effect.
  load =
    { sources, facts }:
    let
      groups = groupBy (source: source.name) sources;
      names = attrNames groups;
      changed = filter (
        name: builtins.any (s: s.text != (head groups.${name}).text) groups.${name}
      ) names;
    in
    if groups ? "" then
      fail "a source needs a name"
    else if changed != [ ] then
      fail "${head changed}: given twice with different text"
    else
      bind (traverse (name: parser.parseProgram name (head groups.${name}).text) names) (
        programs:
        bind (buildWorld (concatMap (p: p.facts) programs ++ facts)) (
          world:
          bind (checkRules (concatMap (p: p.rules) programs)) (
            rules:
            ok {
              inherit names rules world;
              selections = concatMap (p: p.selections) programs;
            }
          )
        )
      );

  # Evaluates an expression. A bare name denotes its argument if it is a
  # parameter, and otherwise its own spelling.
  resolve =
    world: scope: expr:
    if expr ? identifier then
      ok (scope.${expr.identifier} or expr.identifier)
    else if expr ? sequence then
      traverse (resolve world scope) expr.sequence
    else if expr ? lookup then
      bind (resolveKeys world scope expr.lookup.name expr.lookup.args) (
        args:
        let
          key = {
            inherit (expr.lookup) name;
            inherit args;
          };
        in
        if world ? ${callId key} then
          ok world.${callId key}
        else
          fail "${showLocation expr.lookup.location}: undefined fact ${showCall key}"
      )
    else
      ok expr.constant;

  resolveKeys =
    world: scope: name:
    traverse (
      expr:
      bind (resolve world scope expr) (
        v: if builtins.isString v then ok v else fail "expected string arguments for ${name}"
      )
    );

  resolveCall =
    world: scope: call:
    bind (traverse (resolve world scope) call.args) (
      args:
      ok {
        inherit (call) name;
        inherit args;
      }
    );

  # A concrete call or a requirement.
  resolveClause =
    world: scope: clause:
    if clause ? invoke then
      bind (resolveCall world scope clause.invoke) (call: ok { inherit call; })
    else if clause ? embed then
      bind (traverse (resolve world scope) clause.embed.args) (
        args:
        ok {
          requirement = algebra.embed {
            inherit (clause.embed.location) file line column;
            inherit (clause.embed) scope code;
            inherit args;
          };
        }
      )
    else
      let
        inherit (clause.require) op option;
      in
      bind (resolveKeys world scope (showOption option) clause.require.args) (
        args:
        bind (resolve world scope clause.require.value) (
          value:
          ok {
            requirement = algebra.stated {
              inherit
                op
                option
                args
                value
                ;
            };
          }
        )
      );

  # The graph of a program over the finite universe C. Each node has its call,
  # callees, and direct and transitive requirement.
  instantiate =
    program: candidates:
    let
      inherit (program) rules world;

      visit =
        call:
        let
          clauses = bind (findRule rules call) (
            rule:
            let
              scope = listToAttrs (
                genList (i: {
                  name = elemAt rule.parameters i;
                  value = elemAt call.args i;
                }) (length call.args)
              );
            in
            traverse (resolveClause world scope) rule.clauses
          );
        in
        {
          key = callId call;
          inherit call clauses;
          calls =
            if clauses ? error then
              [ ]
            else
              distinctCalls (concatMap (c: if c ? call then [ c.call ] else [ ]) clauses.value);
        };

      node =
        step:
        let
          children = map (call: nodes.${callId call}) step.calls;
          failures = filter (message: message != null) (map (child: child.failure) children);
        in
        {
          inherit (step) call calls;
          # The first error in depth-first order.
          failure = step.clauses.error or (if failures == [ ] then null else head failures);
          direct = algebra.joinAll (
            concatMap (c: if c ? requirement then [ c.requirement ] else [ ]) step.clauses.value
          );
          transitive = algebra.joinAll (
            [ nodes.${step.key}.direct ] ++ map (child: child.transitive) children
          );
        };

      roots = bind (traverse (resolveCall world { }) program.selections) (
        calls: ok (distinctCalls calls)
      );
      start = roots.value ++ candidates;
      nodes = listToAttrs (
        map
          (step: {
            name = step.key;
            value = node step;
          })
          (
            builtins.genericClosure {
              startSet = map visit start;
              operator = step: map visit step.calls;
            }
          )
      );
      failures = filter (message: message != null) (map (call: nodes.${callId call}.failure) start);
    in
    bind roots (
      roots:
      if failures != [ ] then
        fail (head failures)
      else
        ok {
          inherit roots nodes;
        }
    );
in
{
  inherit
    callId
    encodeCall
    factDeclarations
    instantiate
    load
    showCall
    ;
}
