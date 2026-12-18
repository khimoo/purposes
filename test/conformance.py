"""Run the shared examples through the public DSL compiler."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def clause(term):
    if isinstance(term, str):
        return term
    (op, value), = term.items()
    literal = json.dumps(value)
    return {
        "set": f"p = {literal}",
        "member": f"p has {literal}",
        "assume": f"assume({literal})",
    }[op]


def canonical(items):
    return sorted(json.dumps(item, sort_keys=True) for item in items)


def check(case, compiler, src):
    rules = [
        name + " <= { " + ", ".join(map(clause, terms)) + " }"
        for name, terms in case["rules"].items()
    ]
    src.write_text("\n".join(rules), encoding="utf-8")
    report = json.loads(subprocess.check_output([compiler, src, *case["roots"]]))
    want = case["expect"]
    if want.get("conflict"):
        assert [c["path"] for c in report["conflicts"]] == ["p"], case["name"]
        return
    assert not report["conflicts"], case["name"]
    facts = report["forward"]["facts"]
    if "set" in want:
        expected = [{"op": "set", "path": "p", "value": want["set"]}]
    else:
        expected = [{"op": "member", "path": "p", "value": x} for x in want["members"]]

    assert canonical(facts) == canonical(expected), case["name"]
    assert sorted(report["forward"]["assumptions"]) == sorted(want.get("assumptions", [])), case["name"]


if __name__ == "__main__":
    cases = json.loads(Path(sys.argv[2]).read_text())
    assert cases
    with tempfile.TemporaryDirectory() as directory:
        for example in cases:
            check(example, sys.argv[1], Path(directory) / "rules.dsl")
    print(f"{len(cases)} conformance cases passed")
