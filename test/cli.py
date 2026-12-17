import json
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def run(file, *args):
    return subprocess.run(
        [str(EXECUTABLE), str(file), *args],
        cwd=HERE,
        capture_output=True,
        text=True,
        check=False,
    )


def output(file, *args):
    result = run(file, *args)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


def rejected(file, args, message):
    result = run(file, *args)
    assert result.returncode != 0 and not result.stdout, result
    assert message in result.stderr, result.stderr


def call(name, *args):
    return {"name": name, "args": list(args)}


def fact(op, path, value):
    return {"op": op, "path": path, "value": value}


def main():
    example = HERE.parent / "examples" / "purposes.dsl"
    development = 'development("Iosevka")'
    ssh_facts = (
        "--have", "services.ssh.enable = true",
        "--have", "22 in services.ssh.ports",
        "--have", "firewall.ports has 22",
    )
    ssh_leaves = [
        fact("set", "services.ssh.enable", True),
        fact("member", "firewall.ports", 22),
        fact("member", "services.ssh.ports", 22),
    ]
    terminal = fact("set", "terminal.font", "Iosevka")
    editor = fact("member", "environment.systemPackages", {"ref": "pkgs.neovim"})

    report = output(example, development, "--candidate", "sync", *ssh_facts)
    assert report["forward"] == {
        "facts": [ssh_leaves[0], terminal, editor, *ssh_leaves[1:]],
        "assumptions": [],
    }
    assert report["satisfied"] == [call("ssh", 22)]
    nodes = {node["call"]["name"]: node for node in report["nodes"]}
    assert nodes["development"]["calls"] == [
        call("editor"), call("terminal", "Iosevka"), call("ssh", 22),
    ]
    assert nodes["development"]["direct"] == {"facts": [], "assumptions": []}
    assert nodes["sync"]["calls"] == [call("ssh", 22)]
    assert nodes["sync"]["direct"] == {"facts": [], "assumptions": ["peer reachable"]}
    assert nodes["sync"]["leaves"] == {"facts": ssh_leaves, "assumptions": ["peer reachable"]}

    full = output(
        example, development, "sync", *ssh_facts,
        "--have", 'assume("peer reachable")',
        "--have", 'terminal.font = "Iosevka"',
        "--have", "pkgs.neovim in environment.systemPackages",
    )
    assert full["forward"] == {**report["forward"], "assumptions": ["peer reachable"]}
    assert full["satisfied"] == [
        call("development", "Iosevka"), call("editor"), call("ssh", 22),
        call("sync"), call("terminal", "Iosevka"),
    ]

    candidate_only = output(
        example, "editor", "--candidate", "sync", *ssh_facts,
    )
    assert candidate_only["satisfied"] == [call("ssh", 22)]
    assert candidate_only["forward"] == {"facts": [editor], "assumptions": []}
    assert output(example, "sync")["satisfied"] == []

    candidate_only = output(example, "--candidate", "editor")
    assert candidate_only["roots"] == []
    assert candidate_only["forward"] == {"facts": [], "assumptions": []}
    assert [node["call"] for node in candidate_only["nodes"]] == [call("editor")]

    rejected(example, ["missing"], "undefined call")
    rejected(example, ["ssh"], "arity error")
    rejected(example, ["editor", "--candidate", "missing"], "undefined call")
    rejected(example, ["editor", "--have", "a.b has x"], "unbound parameter")

    with tempfile.TemporaryDirectory() as temp:
        source = Path(temp) / "test.dsl"
        source.write_text(
            'a(x,y)<={b(x),b(y), assume(x),n has -14}\n'
            'b(t) <= { p . q = t,}\n'
            'unused <= {}\n',
            encoding="utf-8",
        )
        report = output(
            source, 'a("tab\\t雪",false)', "b(false)", "--candidate", "unused",
            "--have", 'p.q = "tab\\t雪"', "--have", "p.q = false",
            "--have", "n has -14",
        )
        calls = [node["call"] for node in report["nodes"]]
        assert calls == [call("a", "tab\t雪", False), call("b", "tab\t雪"), call("b", False), call("unused")]
        assert report["satisfied"] == [call("b", "tab\t雪"), call("b", False), call("unused")]
        assert report["forward"] == {
            "facts": [fact("set", "p.q", "tab\t雪"), fact("set", "p.q", False), fact("member", "n", -14)],
            "assumptions": ["tab\t雪"],
        }

        assert report["conflicts"] == [{"path": "p.q", "values": [r'"tab\u0009雪"', "false"]}]
        assert report["closure"] == calls
        assert report["interior"] == {
            "facts": [fact("set", "p.q", "tab\t雪"), fact("set", "p.q", False)],
            "assumptions": [],
        }

        for rule, message in (
            ("a<={}", "duplicate rule"),
            ("b(p,p)<={}", "duplicate parameter"),
            ("b<={missing}", "undefined call"),
            ("b<={a(1)}", "arity error"),
            ("b(v)<={b(1)}", "cycle"),
            ("b<={c} c<={b}", "cycle"),
            ("b<={x=y}", "unbound parameter"),
            ("b<={x=}", "unexpected"),
        ):
            source.write_text("a<={}\n" + rule, encoding="utf-8")
            rejected(source, ["a"], message)

    print("CLI verification passed")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 test/cli.py PURPOSES_EXECUTABLE")
    EXECUTABLE = Path(sys.argv[1]).resolve()
    main()
