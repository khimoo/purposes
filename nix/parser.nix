# A recursive-descent parser over the token list. A parser takes an index and
# returns { value; next; } or { error; }. Moving an index costs O(1), while
# builtins.tail copies the list.
#
# Expressions are { constant }, { identifier }, { sequence } or { lookup }.
# Clauses are { invoke }, { require } or { embed }.
let
  inherit (builtins)
    elem
    elemAt
    head
    length
    ;
  lexer = import ./lexer.nix;
  result = import ./result.nix;
  value = import ./value.nix;

  locate = file: token: {
    inherit file;
    inherit (token) line column;
  };
  showLocation = l: "${l.file}:${toString l.line}:${toString l.column}";
  # As the DSL spells it, so that a dot inside a segment stays visible.
  showOption =
    segments:
    builtins.concatStringsSep "." (map (s: if lexer.isName s then s else value.quote s) segments);

  parserFor =
    file: text:
    let
      tokens = lexer.tokenize text;
      token = elemAt tokens;
      is = type: i: (token i).type == type;
      isWord = word: i: is "name" i && (token i).text == word;

      yield = value: next: { inherit value next; };
      failAt =
        i: message:
        let
          t = token i;
        in
        result.fail {
          index = i;
          text = "${showLocation (locate file t)}: ${if t.type == "error" then t.message else message}";
        };
      unexpected =
        i: expected:
        let
          t = token i;
        in
        failAt i "unexpected ${
          if t.type == "end" then "end of input" else builtins.toJSON t.text
        }; expecting ${expected}";
      # Continues with the value and the next index.
      andThen = r: f: if r ? error then r else f r.value r.next;
      expect =
        type: i:
        if is type i then
          yield null (i + 1)
        else
          unexpected i (if type == "end" then "end of input" else type);

      # Items up to `close`, starting after the opening bracket. The iteration
      # is a genericClosure, because long blocks would exhaust the call depth.
      items =
        {
          item,
          close,
          layout,
        }:
        start:
        let
          at = i: {
            key = i;
            parsed = item i;
          };
          atOrEnd =
            i:
            if is close i then
              {
                key = i;
                end = i + 1;
              }
            else
              at i;
          after =
            i:
            if is close i then
              atOrEnd i
            else if is "," i then
              (if layout then atOrEnd else at) (i + 1)
            else if layout && (token (i - 1)).line < (token i).line then
              at i
            else
              {
                key = i;
                parsed = unexpected i (if layout then "comma or newline" else "\",\" or \")\"");
              };
          steps = builtins.genericClosure {
            startSet = [ (atOrEnd start) ];
            operator = step: if step ? end || step.parsed ? error then [ ] else [ (after step.parsed.next) ];
          };
          final = elemAt steps (length steps - 1);
        in
        if final ? end then
          yield (map (step: step.parsed.value) (builtins.filter (step: step ? parsed) steps)) final.end
        else
          final.parsed;

      name = i: if is "name" i then yield (token i).text (i + 1) else unexpected i "a name";
      path =
        i:
        andThen (name i) (
          first: next:
          if is "." next then
            andThen (path (next + 1)) (others: yield ([ first ] ++ others))
          else
            yield [ first ] next
        );
      # Segments may be strings, because Nix attribute names can hold characters
      # that DSL names cannot.
      segment = i: if is "string" i then yield (token i).value (i + 1) else name i;
      segments =
        first: i:
        andThen (first i) (
          item: next:
          if is "." next then
            andThen (segments segment (next + 1)) (others: yield ([ item ] ++ others))
          else
            yield [ item ] next
        );
      # The first segment names the scope, which takes no quotes.
      optionPath = segments name;

      arguments =
        item: i:
        andThen (expect "(" i) (
          _:
          items {
            inherit item;
            close = ")";
            layout = false;
          }
        );
      optionalArguments = item: i: if is "(" i then arguments item i else yield [ ] i;
      operands =
        i:
        andThen (arguments expression i) (
          args: if args == [ ] then _: unexpected (i + 1) "a value" else yield args
        );

      # The value that a path denotes when it stands alone.
      pathValue =
        start: names: next:
        let
          first = head names;
        in
        if names == [ "true" ] || names == [ "false" ] then
          yield { constant = first == "true"; } next
        else if length names == 1 then
          yield { identifier = first; } next
        else if first == "pkgs" then
          yield { constant.ref = builtins.concatStringsSep "." names; } next
        else
          failAt start "a value path must start with pkgs.";

      lookup = start: name: args: {
        lookup = {
          inherit name args;
          location = locate file (token start);
        };
      };

      expression =
        i:
        let
          t = token i;
        in
        if t.type == "string" || t.type == "integer" then
          yield { constant = t.value; } (i + 1)
        else if t.type == "[" then
          andThen (items {
            item = expression;
            close = "]";
            layout = true;
          } (i + 1)) (values: yield { sequence = values; })
        else if t.type == "name" then
          andThen (path i) (
            names: next:
            if
              length names == 1
              && is "(" next
              && !elem (head names) [
                "true"
                "false"
              ]
            then
              andThen (arguments expression next) (args: yield (lookup i (head names) args))
            else
              pathValue i names next
          )
        else
          unexpected i "a value";

      require = op: option: args: value: {
        require = {
          inherit
            op
            option
            args
            value
            ;
        };
      };
      memberOf =
        value: i:
        andThen (optionPath i) (
          option: next: andThen (operands next) (args: yield (require "member" option args value))
        );

      clause =
        i:
        if !is "name" i then
          andThen (expression i) (
            value: next: if isWord "in" next then memberOf value (next + 1) else unexpected next "in"
          )
        else
          andThen (optionPath i) (
            names: next:
            if is "(" next then
              andThen (arguments expression next) (applied i names next)
            else if isWord "in" next then
              andThen (path i) (
                names: next: andThen (pathValue i names next) (value: at: memberOf value (at + 1))
              )
            else if length names == 1 then
              yield {
                invoke = {
                  name = head names;
                  args = [ ];
                };
              } next
            else
              unexpected next "\"(\""
          );

      # A clause that starts with a path and arguments. What follows decides
      # whether it is a requirement, a lookup, a module or a call.
      applied =
        start: names: open: args: next:
        let
          first = head names;
          nonempty = continue: if args == [ ] then unexpected (open + 1) "a value" else continue;
        in
        if is "=" next then
          nonempty (andThen (expression (next + 1)) (value: yield (require "set" names args value)))
        else if isWord "has" next then
          nonempty (andThen (expression (next + 1)) (value: yield (require "member" names args value)))
        else if length names == 2 && isWord "unsafe" (open - 1) then
          nonempty (
            if is "fence" next then
              yield {
                embed = {
                  location = locate file (token next);
                  scope = first;
                  inherit args;
                  code = (token next).value;
                };
              } (next + 1)
            else
              unexpected next "a ```nix block"
          )
        else if length names > 1 then
          unexpected next "\"=\" or has"
        else if
          isWord "in" next
          && !elem first [
            "true"
            "false"
          ]
        then
          memberOf (lookup start first args) (next + 1)
        else
          yield {
            invoke = {
              name = first;
              inherit args;
            };
          } next;

      call =
        i:
        andThen (name i) (
          name: next: andThen (optionalArguments expression next) (args: yield { inherit name args; })
        );

      # Outside every rule, where no parameter or fact is in scope.
      literal =
        i: expr:
        if expr ? lookup then
          failAt i "expected a literal, not a fact reference"
        else if expr ? sequence then
          andThen (
            result.traverse (item: andThen (literal i item) (value: _: result.ok value)) expr.sequence
            // {
              next = i;
            }
          ) yield
        else
          yield (expr.constant or expr.identifier) i;
      literals =
        i: exprs: check:
        andThen (literal i { sequence = exprs; }) (
          values: next:
          if builtins.all check values then yield values next else failAt i "expected string arguments"
        );

      # The arguments are parsed already, and an equals sign follows them.
      fact =
        i: args: equals:
        andThen (literals (i + 2) args builtins.isString) (
          keys: _:
          andThen (expression (equals + 1)) (
            expr: next:
            andThen (literal (equals + 1) expr) (
              value: _:
              yield {
                facts = [
                  {
                    location = locate file (token i);
                    name = (token i).text;
                    args = keys;
                    inherit value;
                  }
                ];
              } next
            )
          )
        );

      rule =
        i:
        andThen (name i) (
          name': open:
          andThen (optionalArguments name open) (
            parameters: at:
            andThen (expect "<=" at) (
              _: brace:
              andThen (expect "{" brace) (
                _: first:
                andThen
                  (items {
                    item = clause;
                    close = "}";
                    layout = true;
                  } first)
                  (
                    clauses:
                    yield {
                      rules = [
                        {
                          name = name';
                          location = locate file (token i);
                          inherit parameters clauses;
                        }
                      ];
                    }
                  )
              )
            )
          )
        );

      # Both a fact and a rule start with a name and parentheses.
      declaration =
        i:
        let
          values = arguments expression (i + 1);
          asRule = rule i;
        in
        if isWord "select" i && is "{" (i + 1) then
          andThen (items {
            item = call;
            close = "}";
            layout = true;
          } (i + 2)) (selections: yield { inherit selections; })
        else if !is "name" i then
          unexpected i "a declaration"
        else if !is "(" (i + 1) then
          asRule
        else if !values ? error && is "=" values.next then
          fact i values.value values.next
        # The attempt that reads further explains the error better.
        else if values ? error && asRule ? error && asRule.error.index < values.error.index then
          values
        else
          asRule;

      program =
        let
          at = i: {
            key = i;
            parsed = if is "end" i then yield { } (i + 1) else declaration i;
          };
          steps = builtins.genericClosure {
            startSet = [ (at 0) ];
            operator =
              step: if step.parsed ? error || is "end" step.key then [ ] else [ (at step.parsed.next) ];
          };
          final = elemAt steps (length steps - 1);
          collect = field: builtins.concatMap (step: step.parsed.value.${field} or [ ]) steps;
        in
        if final.parsed ? error then
          final.parsed
        else
          yield {
            rules = collect "rules";
            facts = collect "facts";
            selections = collect "selections";
          } final.parsed.next;

      # A whole input that consists of one phrase.
      complete = r: andThen r (value: next: andThen (expect "end" next) (_: yield value));
      report = r: if r ? error then result.fail r.error.text else result.ok r.value;
    in
    {
      program = report program;
      call = report (
        andThen (complete (call 0)) (
          c: end:
          andThen (literals 0 c.args (_: true)) (
            args: _:
            yield {
              inherit (c) name;
              inherit args;
            } end
          )
        )
      );
      # A path in a NixOS configuration, which has no scope.
      option = report (complete (segments segment 0));
      requirement = report (
        andThen (complete (clause 0)) (
          c: end:
          if !c ? require then
            failAt 0 "expected a requirement"
          else
            andThen (literals 0 c.require.args builtins.isString) (
              args: _:
              andThen (literal 0 c.require.value) (value: _: yield (c.require // { inherit args value; }) end)
            )
        )
      );
    };
in
{
  inherit showLocation showOption;
  inherit (lexer) isName;
  parseProgram = file: text: (parserFor file text).program;
  parseCall = text: (parserFor "call" text).call;
  parseOption = text: (parserFor "option" text).option;
  parseRequirement = text: (parserFor "requirement" text).requirement;
}
