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


def leaves(facts=(), assumptions=(), unsafe=()):
    return {"facts": list(facts), "assumptions": list(assumptions), "unsafe": list(unsafe)}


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
    assert report["forward"] == leaves([ssh_leaves[0], terminal, editor, *ssh_leaves[1:]])
    assert report["satisfied"] == [call("ssh", 22)]
    nodes = {node["call"]["name"]: node for node in report["nodes"]}
    assert nodes["development"]["calls"] == [
        call("editor"), call("terminal", "Iosevka"), call("ssh", 22),
    ]
    assert nodes["development"]["direct"] == leaves()
    assert nodes["sync"]["calls"] == [call("ssh", 22)]
    assert nodes["sync"]["direct"] == leaves(assumptions=["peer reachable"])
    assert nodes["sync"]["leaves"] == leaves(ssh_leaves, ["peer reachable"])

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
    assert candidate_only["forward"] == leaves([editor])
    assert output(example, "sync")["satisfied"] == []

    candidate_only = output(example, "--candidate", "editor")
    assert candidate_only["roots"] == []
    assert candidate_only["forward"] == leaves()
    assert [node["call"] for node in candidate_only["nodes"]] == [call("editor")]

    fonts = output(
        example, 'fonts("Iosevka")',
        "--have", 'fonts.monospace = ["Iosevka", "Noto Sans Mono"]',
    )
    assert fonts["forward"] == leaves([fact("set", "fonts.monospace", ["Iosevka", "Noto Sans Mono"])])
    assert fonts["satisfied"] == [call("fonts", "Iosevka")]
    assert output(
        example, 'fonts("Iosevka")', "--have", 'fonts.monospace = ["Noto Sans Mono", "Iosevka"]',
    )["satisfied"] == []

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
        assert report["forward"] == leaves(
            [fact("set", "p.q", "tab\t雪"), fact("set", "p.q", False), fact("member", "n", -14)],
            ["tab\t雪"],
        )

        assert report["conflicts"] == [{"path": "p.q", "values": [r'"tab\u0009雪"', "false"]}]
        assert report["closure"] == calls
        assert report["interior"] == leaves([fact("set", "p.q", "tab\t雪"), fact("set", "p.q", False)])

        source.write_text(
            'exact(x) <= { p = [x, [], [1, pkgs.a], x] }\n'
            'wants <= { p has "x" }\n'
            'nested <= { [1, pkgs.a] in p }\n'
            'extra <= { p has 2 }\n',
            encoding="utf-8",
        )
        exact = fact("set", "p", ["x", [], [1, {"ref": "pkgs.a"}], "x"])
        report = output(
            source, 'exact("x")', "--candidate", "wants", "--candidate", "nested",
            "--have", 'p = ["x", [], [1, pkgs.a], "x"]', "--have", 'p has "x"',
        )
        assert report["forward"] == leaves([exact])
        assert report["interior"] == report["forward"]
        assert report["satisfied"] == [call("exact", "x"), call("nested"), call("wants")]
        assert report["conflicts"] == []
        member_only = output(source, "--candidate", 'exact("x")', "--candidate", "wants", "--have", 'p has "x"')
        assert member_only["satisfied"] == [call("wants")]

        report = output(source, 'exact("y")', "extra", "--have", 'p = ["y", [], [1, pkgs.a]]')
        assert report["satisfied"] == []
        assert report["conflicts"] == [
            {"path": "p", "values": ['["y",[],[1,pkgs.a],"y"]'], "missing": ["2"]},
        ]
        assert report["forward"] == leaves(
            [fact("set", "p", ["y", [], [1, {"ref": "pkgs.a"}], "y"]), fact("member", "p", 2)],
        )

        source.write_text(
            'bluetooth <= { hw.bluetooth = true, unsafe("bluetooth.nix") }\n'
            'audio <= { bluetooth, unsafe("audio.nix"), unsafe("bluetooth.nix") }\n'
            'desk <= { audio, bluetooth, assume("bluetooth.nix") }\n',
            encoding="utf-8",
        )
        enabled = fact("set", "hw.bluetooth", True)
        both = ["audio.nix", "bluetooth.nix"]
        report = output(source, "desk", "audio")
        assert report["forward"] == leaves([enabled], ["bluetooth.nix"], both)
        assert report["conflicts"] == []
        assert report["satisfied"] == []
        nodes = {node["call"]["name"]: node for node in report["nodes"]}
        assert nodes["bluetooth"]["direct"] == leaves([enabled], unsafe=["bluetooth.nix"])
        assert nodes["audio"]["direct"] == leaves(unsafe=both)
        assert nodes["audio"]["leaves"] == leaves([enabled], unsafe=both)
        assert nodes["desk"]["direct"] == leaves(assumptions=["bluetooth.nix"])
        assert nodes["desk"]["leaves"] == report["forward"]

        def satisfied(*evidence):
            have = [arg for item in ("hw.bluetooth = true", *evidence) for arg in ("--have", item)]
            return [c["name"] for c in output(source, "desk", *have)["satisfied"]]

        assert satisfied('assume("bluetooth.nix")') == []
        assert satisfied('unsafe("bluetooth.nix")') == ["bluetooth"]
        assert satisfied('unsafe("bluetooth.nix")', 'unsafe("audio.nix")') == ["audio", "bluetooth"]
        assert satisfied('unsafe("bluetooth.nix")', 'unsafe("audio.nix")', 'assume("bluetooth.nix")') == [
            "audio", "bluetooth", "desk",
        ]
        interior = output(
            source, "bluetooth", "--have", "hw.bluetooth = true",
            "--have", 'unsafe("bluetooth.nix")', "--have", 'unsafe("other.nix")',
        )["interior"]
        assert interior == leaves([enabled], unsafe=["bluetooth.nix"])
        rejected(source, ["desk", "--have", 'unsafe("x/bluetooth.nix")'], "unsafe expects a file name")
        rejected(source, ["desk", "--have", "unsafe(bluetooth)"], "literal string")

        for rule, message in (
            ("unsafe<={}", "unsafe is reserved"),
            ("b(f)<={unsafe(f)}", "literal string"),
            ('b<={unsafe(["b.nix"])}', "literal string"),
            ('b<={unsafe("b.nix", "c.nix")}', "expecting \")\""),
            ('b<={unsafe("../b.nix")}', "unsafe expects a file name"),
            ('b<={unsafe("/etc/b.nix")}', "unsafe expects a file name"),
            ('b<={unsafe("dir/b.nix")}', "unsafe expects a file name"),
            ('b<={unsafe(".nix")}', "unsafe expects a file name"),
            ('b<={unsafe(".b.nix")}', "unsafe expects a file name"),
            ('b<={unsafe("-b.nix")}', "unsafe expects a file name"),
            ('b<={unsafe("b.txt")}', "unsafe expects a file name"),
            ('b<={unsafe("b nix.nix")}', "unsafe expects a file name"),
            ('b<={unsafe("")}', "unsafe expects a file name"),
            ("a<={}", "duplicate rule"),
            ("b(p,p)<={}", "duplicate parameter"),
            ("b<={missing}", "undefined call"),
            ("b<={a(1)}", "arity error"),
            ("b(v)<={b(1)}", "cycle"),
            ("b<={c} c<={b}", "cycle"),
            ("b<={x=y}", "unbound parameter"),
            ("b<={x=}", "unexpected"),
            ("b<={x=[y]}", "unbound parameter"),
            ("b<={x=[1,}", "unexpected"),
        ):
            source.write_text("a<={}\n" + rule, encoding="utf-8")
            rejected(source, ["a"], message)

    print("CLI verification passed")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 test/cli.py PURPOSES_EXECUTABLE")
    EXECUTABLE = Path(sys.argv[1]).resolve()
    main()
