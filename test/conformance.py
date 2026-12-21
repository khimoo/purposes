"""Run the shared examples through the public DSL compiler."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def canon(value):
    return json.dumps(value, sort_keys=True)


def atoms(clauses):
    """The exact values and memberships that (op, value) clauses state or entail."""
    found = set()
    for op, value in clauses:
        found.add((op, canon(value)))
        if op == "set" and isinstance(value, list):
            found.update(("member", canon(item)) for item in value)
    return found


def flatten(rules, name):
    for term in rules[name]:
        if isinstance(term, str):
            yield from flatten(rules, term)
        else:
            yield from term.items()


def setting(op, value):
    return f"p(box) {'=' if op == 'set' else 'has'} {json.dumps(value)}"


def clause(term):
    if isinstance(term, str):
        return f"{term}(m)"
    (item,) = term.items()
    return setting(*item).replace("(box)", "(m)", 1)


def stated(requirements):
    settings = requirements["settings"]
    assert all(s["option"] == "p" and s["args"] == ["box"] for s in settings)
    return [(s["op"], s["value"]) for s in settings]


def called(calls):
    assert all(call["args"] == ["box"] for call in calls)
    return {call["name"] for call in calls}


def check(case, compiler, src):
    rules = case["rules"]
    text = [f"{name}(m) <= {{ {', '.join(map(clause, terms))} }}" for name, terms in rules.items()]
    text.append(f"select {{ {', '.join(f'{root}(box)' for root in case['roots'])} }}")
    src.write_text("\n".join(text), encoding="utf-8")
    candidates = [arg for name in rules for arg in ("--candidate", f"{name}(box)")]

    def report(have=()):
        evidence = [arg for item in have for arg in ("--have", setting(*item))]
        return json.loads(subprocess.check_output([compiler, src, *candidates, *evidence]))

    needs = {name: atoms(flatten(rules, name)) for name in rules}

    def forward(names):
        return set().union(*(needs[name] for name in names))

    def backward(available):
        return {name for name in rules if needs[name] <= available}

    first = report()
    settings = stated(first["forward"])
    selected = forward(case["roots"])
    assert atoms(settings) == selected, case["name"]
    assert called(first["closure"]) == backward(selected), case["name"]

    # The reverse direction, for the selection's own settings and for each rule's.
    for have in [settings, *(list(flatten(rules, name)) for name in rules)]:
        result = report(have)
        satisfied = backward(atoms(have))
        assert called(result["satisfied"]) == satisfied, case["name"]
        assert atoms(stated(result["interior"])) == forward(satisfied), case["name"]

    want = case["expect"]
    if want.get("conflict"):
        assert [(c["option"], c["args"]) for c in first["conflicts"]] == [("p", ["box"])], case["name"]
        return
    assert not first["conflicts"], case["name"]
    expected = [("set", want["set"])] if "set" in want else [("member", x) for x in want["members"]]
    # Compared as lists, so that a repeated or implied setting fails.
    assert sorted(map(canon, settings)) == sorted(map(canon, expected)), case["name"]


if __name__ == "__main__":
    cases = json.loads(Path(sys.argv[2]).read_text())
    assert cases
    with tempfile.TemporaryDirectory() as directory:
        for example in cases:
            check(example, sys.argv[1], Path(directory) / "rules.dsl")
    print(f"{len(cases)} conformance cases passed")
