# Rebases the relative path literals of a Nix expression, so that code taken
# from a DSL file can be evaluated from another place without a build.
#
# Only a path token gets a prefix. Following Nix's own lexer keeps strings,
# comments, URIs, <search> paths and identifiers such as x'' unchanged. A prefix
# leaves the literal a single token, so no parentheses are needed.
let
  inherit (builtins)
    elemAt
    filter
    head
    length
    match
    split
    stringLength
    substring
    ;

  pathChar = "[a-zA-Z0-9._+-]";
  # The text that a regular expression matches at the start, or null.
  prefixOf =
    regex: text:
    let
      parts = split "^(${regex})" text;
    in
    if length parts > 1 then head (elemAt parts 1) else null;
  first =
    candidates: text:
    let
      found = filter (m: m != null) (map (regex: prefixOf regex text) candidates);
    in
    if found == [ ] then null else head found;

  # Each step returns the text it consumes and the resulting stack of modes. The
  # stack mirrors the nesting of braces, strings and interpolations.
  codeStep =
    stack: text:
    let
      two = substring 0 2 text;
      one = substring 0 1 text;
      take = size: result: {
        text = substring 0 size text;
        stack = result;
      };
      path = prefixOf "${pathChar}*(/${pathChar}+)+/?" text;
      # A path whose first segment ends in an interpolation.
      opened = prefixOf "${pathChar}*/[$][{]" text;
      home = prefixOf "~/(${pathChar}|[$][{])" text;
      literal = size: {
        text = substring 0 size text;
        relative = one != "/";
        stack = [ "path" ] ++ stack;
      };
      other = first [
        "[ \t\r]+"
        "<${pathChar}+(/${pathChar}+)*>"
        "[a-zA-Z][a-zA-Z0-9+.-]*:[a-zA-Z0-9%/?:@&=+$,_.!~*'-]+"
      ] text;
      word = first [
        "[a-zA-Z_][a-zA-Z0-9_'-]*"
        "[0-9]+"
      ] text;
    in
    if one == "#" then
      take (stringLength text) stack
    else if two == "/*" then
      take 2 ([ "comment" ] ++ stack)
    else if one == "\"" then
      take 1 ([ "string" ] ++ stack)
    else if two == "''" then
      take 2 ([ "indented" ] ++ stack)
    else if two == "\${" then
      take 2 ([ "code" ] ++ stack)
    else if one == "{" then
      take 1 ([ "code" ] ++ stack)
    else if one == "}" then
      take 1 (if length stack > 1 then builtins.tail stack else stack)
    else if other != null then
      take (stringLength other) stack
    else if home != null then
      take 2 ([ "path" ] ++ stack)
    else if path != null then
      literal (stringLength path)
    else if opened != null then
      literal (stringLength opened - 2)
    else
      take (if word != null then stringLength word else 1) stack;

  stringStep =
    {
      plain,
      close,
    }:
    stack: text:
    let
      run = prefixOf plain text;
      size = stringLength close;
      take = n: result: {
        text = substring 0 n text;
        stack = result;
      };
    in
    if run != null then
      take (stringLength run) stack
    else if substring 0 size text == close then
      take size (builtins.tail stack)
    else if substring 0 2 text == "\${" then
      take 2 ([ "code" ] ++ stack)
    else
      take 1 stack;

  step = {
    code = codeStep;
    string = stringStep {
      plain = "([^$\"\\\\]|[$][^{\"\\\\]|[$]?\\\\.)+";
      close = "\"";
    };
    # ''$ , ''' and ''\ escape, so they do not close the string.
    indented = stringStep {
      plain = "([^$']|[$][^{']|'[^'$]|''[$']|''\\\\.?)+";
      close = "''";
    };
    comment =
      stack: text:
      let
        before = head (split "[*]/" text);
        closed = before != text;
      in
      {
        text = if closed then "${before}*/" else text;
        stack = if closed then builtins.tail stack else stack;
      };
    # The rest of a path literal, whose start already has the prefix.
    path =
      stack: text:
      let
        more = prefixOf "[a-zA-Z0-9._+/-]+" text;
      in
      if more != null then
        {
          text = more;
          inherit stack;
        }
      else if substring 0 2 text == "\${" then
        {
          text = "\${";
          stack = [ "code" ] ++ stack;
        }
      else
        {
          text = "";
          stack = builtins.tail stack;
        };
  };
in
# `prefix` is path literal text that ends in a slash.
prefix: code:
let
  lines = filter builtins.isString (split "\n" code);
  # No token above spans lines, and only strings and comments stay open.
  at =
    key: line: rest: stack:
    if rest == "" then
      {
        inherit key line rest;
        stack = if head stack == "path" then builtins.tail stack else stack;
        out = if line + 1 < length lines then "\n" else "";
      }
    else
      let
        result = step.${head stack} stack rest;
      in
      {
        inherit key line;
        inherit (result) stack;
        rest = substring (stringLength result.text) (-1) rest;
        out = (if result.relative or false then prefix else "") + result.text;
      };
  steps = builtins.genericClosure {
    startSet = [ (at 0 0 (head lines) [ "code" ]) ];
    operator =
      s:
      let
        next = at (s.key + 1);
      in
      # Forcing the state here keeps the chain of steps off the stack.
      builtins.seq s.rest (
        builtins.seq (head s.stack) (
          if s.out == "\n" then
            [ (next (s.line + 1) (elemAt lines (s.line + 1)) s.stack) ]
          else if s.rest == "" && s.line + 1 == length lines then
            [ ]
          else
            [ (next s.line s.rest s.stack) ]
        )
      );
  };
in
if match "[^/]*" code != null then code else builtins.concatStringsSep "" (map (s: s.out) steps)
