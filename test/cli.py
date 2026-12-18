import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def run(*args, cwd=HERE):
    return subprocess.run(
        [str(EXECUTABLE), *map(str, args)],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=False,
    )


def output(*args, cwd=HERE):
    result = run(*args, cwd=cwd)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


def failure(args, message, cwd=HERE):
    result = run(*args, cwd=cwd)
    assert result.returncode != 0 and not result.stdout, result
    assert message in result.stderr, result.stderr
    return result.stderr


def rejected(file, args, message):
    failure([file, *args], message)


def literal(text):
    """A DSL string literal for text without escapes beyond JSON's."""
    return json.dumps(text)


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
        # An unsafe file lies beside the source that names it, so the report spells it
        # with the source's directory. The assumption with the same text stays bare.
        def beside(name):
            return f"{temp}/{name}"

        both = [beside("audio.nix"), beside("bluetooth.nix")]
        report = output(source, "desk", "audio")
        assert report["sources"] == [str(source)]
        assert report["forward"] == leaves([enabled], ["bluetooth.nix"], both)
        assert report["conflicts"] == []
        assert report["satisfied"] == []
        nodes = {node["call"]["name"]: node for node in report["nodes"]}
        assert nodes["bluetooth"]["direct"] == leaves([enabled], unsafe=[beside("bluetooth.nix")])
        assert nodes["bluetooth"]["location"] == {"file": str(source), "line": 1, "column": 1}
        assert nodes["audio"]["direct"] == leaves(unsafe=both)
        assert nodes["audio"]["leaves"] == leaves([enabled], unsafe=both)
        assert nodes["desk"]["direct"] == leaves(assumptions=["bluetooth.nix"])
        assert nodes["desk"]["leaves"] == report["forward"]

        def satisfied(*evidence, file=source, cwd=HERE):
            have = [arg for item in ("hw.bluetooth = true", *evidence) for arg in ("--have", item)]
            return [c["name"] for c in output(file, "desk", *have, cwd=cwd)["satisfied"]]

        def unsafe(name):
            return f"unsafe({literal(beside(name))})"

        assert satisfied('assume("bluetooth.nix")') == []
        assert satisfied('unsafe("bluetooth.nix")') == []
        assert satisfied(unsafe("bluetooth.nix")) == ["bluetooth"]
        assert satisfied(unsafe("bluetooth.nix"), unsafe("audio.nix")) == ["audio", "bluetooth"]
        assert satisfied(unsafe("bluetooth.nix"), unsafe("audio.nix"), 'assume("bluetooth.nix")') == [
            "audio", "bluetooth", "desk",
        ]
        interior = output(
            source, "bluetooth", "--have", "hw.bluetooth = true",
            "--have", unsafe("bluetooth.nix"), "--have", unsafe("other.nix"),
        )["interior"]
        assert interior == leaves([enabled], unsafe=[beside("bluetooth.nix")])
        # A source named without a directory keeps bare names, as before sources had paths.
        bare = output("test.dsl", "desk", "audio", cwd=temp)
        assert bare["forward"]["unsafe"] == ["audio.nix", "bluetooth.nix"]
        assert satisfied('unsafe("bluetooth.nix")', file="test.dsl", cwd=temp) == ["bluetooth"]
        assert satisfied('unsafe("./bluetooth.nix")', file="test.dsl", cwd=temp) == ["bluetooth"]
        rejected(source, ["desk", "--have", 'unsafe("x/.bluetooth.nix")'], "unsafe expects a file name")
        rejected(source, ["desk", "--have", 'unsafe("x/")'], "unsafe expects a file name")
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

    projects()
    print("CLI verification passed")


def projects():
    """Rules of many files share one namespace, wherever the files lie."""
    fixture = [
        "extra.dsl",
        "props/audio/audio.dsl",
        "props/audio/mixer.dsl",
        "props/base.dsl",
        "props/forced/forced.dsl",
        "props/net/bluetooth.dsl",
        "props/ui/nested/deep/display.dsl",
        "props/ui/other.dsl",
    ]
    selection = ("extra", "audio", "mixer")
    report = output("--props", "props", "--props", "extra.dsl", *selection)
    # Hidden entries and files without .dsl are skipped: either would break the load.
    assert report["sources"] == fixture
    # Same name in two directories: two files. Same file named twice: once.
    assert report["forward"]["unsafe"] == [
        "props/audio/audio.nix", "props/audio/shared.nix", "props/net/shared.nix",
    ]
    assert report["forward"]["assumptions"] == ["display"]
    assert report["conflicts"] == []
    nodes = {node["call"]["name"]: node for node in report["nodes"]}
    assert set(nodes) == {"extra", "desktop", "editor", "display", "audio", "mixer", "bluetooth"}
    assert nodes["display"]["location"] == {
        "file": "props/ui/nested/deep/display.dsl", "line": 1, "column": 1,
    }
    assert nodes["desktop"]["location"] == {"file": "props/base.dsl", "line": 2, "column": 1}
    assert nodes["mixer"]["direct"]["unsafe"] == ["props/audio/shared.nix"]

    # The order and overlap of the given paths change nothing but the roots.
    reordered = output(
        "--props", "extra.dsl", "--props", "props/net", "--props", "./props",
        "--props", "props/../props/base.dsl", *reversed(selection),
    )
    assert reordered["roots"] == list(reversed(report["roots"]))
    assert {**reordered, "roots": None} == {**report, "roots": None}
    assert output("props", "editor")["sources"] == fixture[1:]

    # A rule nobody selects adds nothing, so its conflict and missing file stay out.
    conflict = output("--props", "props", "editor", "other")
    assert conflict["conflicts"] == [
        {"path": "test.fonts", "values": ['["a","b","a"]'], "missing": ['"c"']},
    ]
    # The compiler never reads an unsafe file; the Nix backend checks that it exists.
    assert output("--props", "props", "absent")["forward"]["unsafe"] == ["props/absent.nix"]

    evidence = ("--have", "test.bluetooth = true", "--have", 'test.fonts has "a"')
    def satisfied(location):
        have = (*evidence, "--have", f"unsafe({literal(location)})")
        return [c["name"] for c in output("--props", "props", "bluetooth", *have)["satisfied"]]
    assert satisfied("shared.nix") == []
    assert satisfied("props/audio/shared.nix") == []
    assert satisfied("props/net/shared.nix") == ["bluetooth"]

    duplicate = failure(["--props", "props", "--props", "duplicate", "editor"], "duplicate rule editor")
    assert duplicate.splitlines() == [
        "duplicate/editor.dsl:2:1: duplicate rule editor",
        "props/base.dsl:1:1: duplicate rule editor",
    ]
    failure(["--props", "missing", "editor"], "missing: no such file or directory")
    failure(["--props", "links/source", "linked"], "links/source/alias.dsl: is a symbolic link")
    failure(["--props", "links/source/alias.dsl", "linked"], "is a symbolic link")
    # A link to a module is the Nix backend's to reject; the compiler only names it.
    assert output("--props", "links/module", "linked")["forward"]["unsafe"] == ["links/module/linked.nix"]

    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        (root / "a" / "b").mkdir(parents=True)
        (root / "real").mkdir()
        (root / "a" / "caller.dsl").write_text("caller <= { callee, unsafe(\"m.nix\") }\n", encoding="utf-8")
        (root / "real" / "hidden.dsl").write_text("hidden <= {}\n", encoding="utf-8")
        os.symlink("../real", root / "a" / "linked")
        failure(["--props", "a", "caller"], "a/caller.dsl:1:1: in rule caller: undefined call callee", cwd=root)
        (root / "a" / "b" / "callee.dsl").write_text("\n  callee <= { unsafe(\"m.nix\") }\n", encoding="utf-8")
        tree = output("--props", ".", "caller", cwd=root)
        # A linked directory is not walked.
        assert tree["sources"] == ["a/b/callee.dsl", "a/caller.dsl", "real/hidden.dsl"]
        assert tree["forward"]["unsafe"] == ["a/m.nix", "a/b/m.nix"]
        assert output("--props", "a", "caller", cwd=root)["sources"] == ["a/b/callee.dsl", "a/caller.dsl"]
        located = {n["call"]["name"]: n["location"] for n in tree["nodes"]}
        assert located["callee"] == {"file": "a/b/callee.dsl", "line": 2, "column": 3}

        (root / "a" / "b" / "broken.dsl").write_text("x <= {\n  p = }\n", encoding="utf-8")
        failure(["--props", "a", "caller"], "a/b/broken.dsl:2:7: unexpected", cwd=root)
        (root / "a" / "b" / "broken.dsl").unlink()

        # --source reads one file under a name that places its unsafe files.
        copy = root / "copy.txt"
        copy.write_text('named <= { caller, unsafe("n.nix") }\n', encoding="utf-8")
        named = output("--props", "a", "--source", "/virtual/dir/named.dsl", copy, "named", cwd=root)
        assert named["sources"] == ["/virtual/dir/named.dsl", "a/b/callee.dsl", "a/caller.dsl"]
        assert named["forward"]["unsafe"] == ["/virtual/dir/n.nix", "a/m.nix", "a/b/m.nix"]
        assert {n["call"]["name"]: n["location"]["file"] for n in named["nodes"]}["named"] == "/virtual/dir/named.dsl"
        failure(
            ["--source", "a/caller.dsl", copy, "--props", "a", "caller"],
            "a/caller.dsl: given twice with different text", cwd=root,
        )


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 test/cli.py PURPOSES_EXECUTABLE")
    EXECUTABLE = Path(sys.argv[1]).resolve()
    main()
