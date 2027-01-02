# Diagnostics are data: a computation returns { value } or { error }, so that
# tests and the CLI can read a message that `throw` would hide from them.
rec {
  ok = value: { inherit value; };
  fail = error: { inherit error; };
  bind = result: f: if result ? error then result else f result.value;

  # The first error in list order, or every value.
  all =
    results:
    let
      failures = builtins.filter (r: r ? error) results;
    in
    if failures == [ ] then ok (map (r: r.value) results) else builtins.head failures;
  traverse = f: items: all (map f items);

  # For the callers that are Nix code, which expect an evaluation error.
  must = result: if result ? error then throw "purposes: ${result.error}" else result.value;
}
