"""Run requirement checks against published manifests, as an activation script does."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

CHECKS = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
SECRET = "do-not-print"


def fact(op, value, path="test.option"):
    return {"op": op, "path": path, "value": value}


def manifest(*facts, **changes):
    return json.dumps({"version": 1, "facts": list(facts), **changes})


def run(name, *args):
    # Activation may have no locale.
    return subprocess.run([CHECKS[name], *map(str, args)], capture_output=True, env={"LC_ALL": "C"}, check=False)


def main(directory):
    file = directory / "requirements é.json"

    def accepts(name, text):
        file.write_text(text, encoding="utf-8")
        result = run(name, file)
        assert result.returncode == 0 and not result.stderr, (name, text, result)

    def rejects(name, text, message):
        file.write_bytes(text if isinstance(text, bytes) else text.encode("utf-8"))
        result = run(name, file)
        assert result.returncode != 0, (name, text)
        stderr = result.stderr.decode("utf-8")
        assert message in stderr and str(file) in stderr, (name, text, stderr)
        assert SECRET not in stderr, stderr

    absent, different = "no published requirement", "does not imply"

    accepts("true", manifest(fact("set", True)))
    for other in [False, 1, "true", [True]]:
        rejects("true", manifest(fact("set", other)), different)
    accepts("one", manifest(fact("set", 1)))
    for other in [True, 2, "1", [1]]:
        rejects("one", manifest(fact("set", other)), different)
    accepts("text", manifest(fact("set", 'é"\\\n\U0001f600')))
    accepts("text", manifest(fact("set", "@")).replace("@", '\u00e9\\"\\\\\\u000a\\uD83D\\uDE00'))
    rejects("text", manifest(fact("set", SECRET)), different)

    accepts("list", manifest(fact("set", ["a", "b"])))
    for other in [["b", "a"], ["a"], ["a", "b", "b"], []]:
        rejects("list", manifest(fact("set", other)), different)
    rejects("list", manifest(fact("member", "a"), fact("member", "b")), different)
    accepts("member", manifest(fact("member", 1), fact("member", 2)))
    accepts("member", manifest(fact("set", [2, 1, 2])))
    for other in [[], [True], ["1"], [[1]]]:
        rejects("member", manifest(fact("set", other)), different)
    rejects("member", manifest(fact("set", 1)), different)

    # Every requirement must hold, and others at the same time do no harm.
    accepts("both", manifest(fact("set", True, "a.x"), fact("set", 0, "z"), fact("set", [3], "a.y")))
    rejects("both", manifest(fact("set", True, "a.x")), "a.y (member): " + absent)
    rejects("both", manifest(fact("set", True, "a")), "a.x (set): " + absent)
    rejects("true", manifest(), absent)

    # What the backend publishes is what the checker reads.
    assert run("published", CHECKS["manifest"]).returncode == 0

    good = fact("set", True)
    for text, message in [
        ("", "malformed"),
        ("{", "malformed"),
        (manifest(good) + "x", "malformed"),
        (manifest(good)[:-1] + ',"version":1}', "malformed"),
        (manifest(fact("set", 1.0)), "malformed"),
        (manifest(fact("set", None)), "malformed"),
        (manifest(fact("set", "@")).replace("@", "\\ud800"), "malformed"),
        (manifest(fact("set", SECRET))[:-3], "malformed"),
        (b"\xff", "cannot read"),
        ("[]", "must be an object"),
        (json.dumps({"facts": [good]}), "no version"),
        (manifest(good, version=2), "unsupported manifest version"),
        (manifest(good, version=True), "unsupported manifest version"),
        (manifest(good, version="1"), "unsupported manifest version"),
        (manifest(good, unsafe=["a.nix"]), "only its version"),
        (json.dumps({"version": 1}), "only its version"),
        (manifest(good, facts={}), "only its version"),
        (manifest(good, "fact"), "facts[1] must be an object"),
        (manifest(good, {"op": "set", "path": "p"}), "facts[1] must be an object"),
        (manifest(good, {**good, "source": SECRET}), "facts[1] must be an object"),
        (manifest(good, fact("unsafe", "a.nix")), "facts[1]: op"),
        (manifest(good, fact("set", {"ref": "pkgs.git"}, "p")), "facts[1]: value"),
        (manifest(good, fact("set", [{"ref": "pkgs.git"}], "p")), "facts[1]: value"),
        (manifest(good, fact("set", 1, "a . b")), "facts[1]: path"),
        (manifest(good, fact("set", 1, "a..b")), "facts[1]: path"),
        (manifest(good, fact("set", 1, ["a"])), "facts[1]: path"),
        (manifest(good, fact("set", SECRET, "p"), fact("set", 1, "p")), "conflicting requirements for p"),
        (manifest(good, fact("set", [1], "p"), fact("member", SECRET, "p")), "conflicting requirements for p"),
    ]:
        rejects("true", text, message)

    file.unlink()
    missing = run("true", file)
    assert missing.returncode != 0 and b"cannot read published requirements" in missing.stderr, missing
    assert run("true").returncode != 0
    assert run("true", file, file).returncode != 0
    # A home that requires nothing activates on a host that publishes nothing.
    for args in [[], [file]]:
        assert run("empty", *args).returncode == 0


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as root:
        main(Path(root))
    print("requirement checks passed")
