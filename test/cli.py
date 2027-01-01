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
    assert result.returncode != 0 and not result.stdout, (args, result)
    assert message in result.stderr, (message, result.stderr)
    return result.stderr


def call(name, *args):
    return {"name": name, "args": list(args)}


def setting(op, option, args, value):
    return {"op": op, "option": option, "args": args, "value": value}


def block(file, line, column, code, scope="nixos", args=("box",)):
    return {
        "file": str(file), "line": line, "column": column,
        "scope": scope, "args": list(args), "code": code,
    }


def places(entries):
    return [(entry["file"], entry["line"], entry["column"]) for entry in entries]


def requirements(settings=(), unsafe=()):
    return {"settings": list(settings), "unsafe": list(unsafe)}


def have(*settings):
    return [arg for item in settings for arg in ("--have", item)]


def by_name(report):
    return {node["call"]["name"]: node for node in report["nodes"]}


def main():
    with tempfile.TemporaryDirectory() as temp:
        source = Path(temp) / "test.dsl"
        for check in (queries, values, world, unsafe_blocks, invalid_programs, arguments):
            check(source)
    projects()

    example = output(HERE.parent / "examples" / "users.dsl")
    assert example["conflicts"] == []
    assert {tuple(s["args"]) for s in example["forward"]["settings"]} == {
        ("workstation",), ("workstation", "alice"), ("workstation", "bob"),
    }
    print("CLI verification passed")


def queries(source):
    """Selections, candidates and evidence stay apart in the report."""
    source.write_text("""
development(m, font) <= {
  editor(m)
  home.terminal.font(m, alice) = font
  ssh(m, 22)
}
editor(m) <= { nixos.environment.systemPackages(m) has pkgs.neovim }
ssh(m, port) <= {
  nixos.services.ssh.enable(m) = true
  port in nixos.services.ssh.ports(m)
}
sync(m) <= { ssh(m, 22), nixos.services.rsyncd.enable(m) = true }
idle(m) <= {}
select { development(box, "Iosevka") }
""", encoding="utf-8")
    font = setting("set", "home.terminal.font", ["box", "alice"], "Iosevka")
    editor = setting("member", "nixos.environment.systemPackages", ["box"], {"ref": "pkgs.neovim"})
    ssh = [
        setting("set", "nixos.services.ssh.enable", ["box"], True),
        setting("member", "nixos.services.ssh.ports", ["box"], 22),
    ]
    rsync = setting("set", "nixos.services.rsyncd.enable", ["box"], True)
    ssh_evidence = have("nixos.services.ssh.enable(box) = true", "22 in nixos.services.ssh.ports(box)")
    development = call("development", "box", "Iosevka")

    report = output(source, "--candidate", "sync(box)", *ssh_evidence)
    assert set(report) == {
        "sources", "roots", "candidates", "forward", "satisfied", "closure", "interior", "conflicts", "nodes",
    }
    assert report["sources"] == [str(source)]
    assert report["roots"] == [development]
    assert report["candidates"] == [call("sync", "box")]
    # Assignments come first, and the candidate adds nothing.
    assert report["forward"] == requirements([font, ssh[0], editor, ssh[1]])
    assert report["satisfied"] == [call("ssh", "box", 22)]
    assert report["interior"] == requirements(ssh)
    assert report["closure"] == [development, call("editor", "box"), call("ssh", "box", 22)]
    nodes = by_name(report)
    assert set(nodes) == {"development", "editor", "ssh", "sync"}
    assert nodes["development"] == {
        "call": development,
        "location": {"file": str(source), "line": 2, "column": 1},
        "calls": [call("editor", "box"), call("ssh", "box", 22)],
        "direct": requirements([font]),
        "transitive": report["forward"],
    }
    assert nodes["sync"]["direct"] == requirements([rsync])
    assert nodes["sync"]["transitive"] == requirements([rsync, *ssh])

    # A key includes its arguments, so evidence about one machine says nothing about another.
    report = output(source, "--candidate", "ssh(laptop,22)", "--candidate", "idle(box)", *ssh_evidence)
    assert report["satisfied"] == [call("idle", "box"), call("ssh", "box", 22)]
    assert output(source)["satisfied"] == []

    source.write_text("ssh(m) <= { nixos.ssh(m) = m }\nselect { ssh(b), ssh(a), ssh(b) }\n", encoding="utf-8")
    report = output(source)
    assert report["roots"] == [call("ssh", "b"), call("ssh", "a")]
    assert report["forward"] == requirements([setting("set", "nixos.ssh", [m], m) for m in "ab"])
    assert report["conflicts"] == []

    source.write_text("editor(m) <= { nixos.x(m) = 1 }\n", encoding="utf-8")
    report = output(source, "--candidate", "editor(box)")
    assert report["roots"] == report["closure"] == []
    assert report["forward"] == requirements()
    assert [node["call"] for node in report["nodes"]] == [call("editor", "box")]


def values(source):
    source.write_text(
        'a(m,x,y)<={b(m,x),b(m,y),n(m) has -14, n(m) has 3}\n'
        'b(m,t) <= { p . q(m) = t,}\n'
        'select { a(box, "tab\\t雪", false) }\n',
        encoding="utf-8",
    )
    report = output(source, *have('p.q(box) = "tab\\t雪"', "p.q(box) = false", "n(box) has -14"))
    both = [setting("set", "p.q", ["box"], "tab\t雪"), setting("set", "p.q", ["box"], False)]
    assert report["satisfied"] == [call("b", "box", "tab\t雪"), call("b", "box", False)]
    assert report["forward"] == requirements(
        [*both, setting("member", "n", ["box"], -14), setting("member", "n", ["box"], 3)],
    )
    assert report["interior"] == requirements(both)
    assert report["conflicts"] == [
        {"option": "p.q", "args": ["box"], "values": [r'"tab\u0009雪"', "false"]},
    ]

    source.write_text(
        'exact(m, x) <= { p(m) = [x, [], [1, pkgs.a], x] }\n'
        'extra(m) <= { p(m) has 2, p(other) has 2 }\n'
        'select { exact(box, y), extra(box) }\n',
        encoding="utf-8",
    )
    report = output(source, *have('p(box) = ["y", [], [1, pkgs.a]]'))
    assert report["satisfied"] == []
    assert report["conflicts"] == [{
        "option": "p", "args": ["box"], "values": ['["y",[],[1,pkgs.a],"y"]'], "missing": ["2"],
    }]
    assert report["forward"] == requirements([
        setting("set", "p", ["box"], ["y", [], [1, {"ref": "pkgs.a"}], "y"]),
        setting("member", "p", ["box"], 2), setting("member", "p", ["other"], 2),
    ])

    # The report can tell a dot inside a segment from a separator.
    source.write_text('a(m) <= { p."q.r"."s"(m) = 1, p.q.r.s(m) = 2 }\nselect { a(box) }\n', encoding="utf-8")
    assert output(source, *have('p."q.r".s(box) = 1'))["forward"]["settings"] == [
        setting("set", "p.q.r.s", ["box"], 2), setting("set", 'p."q.r".s', ["box"], 1),
    ]

    # Only a parameter of the enclosing rule gives a bare name another meaning.
    source.write_text(
        'a(m, user) <= { b(user), x(m, "user") = [user, "user", [other], true, "true"] }\n'
        'b(m) <= { y(m) = user }\n'
        'select { a(m, alice) }\n',
        encoding="utf-8",
    )
    assert output(source)["forward"]["settings"] == [
        setting("set", "x", ["m", "user"], ["alice", "user", ["other"], True, "true"]),
        setting("set", "y", ["alice"], "user"),
    ]


def world(source):
    """Lookups use input facts, whichever source or option supplies them."""
    source.write_text("""
# Inputs are independent of source order.
serve(s) <= {
  labels(server(s)) = [hostname(server(s))
                      token, "s", s]
  nixos.unsafe(server(s), hostname(server(s))) ```nix
    x: { }
  ```
}
unused(m) <= { resume(m) = swap(m) }
select {
  serve(data)
  serve("data")
}
server(data) = oci
""", encoding="utf-8")
    facts = ["--facts", json.dumps({"hostname": {"oci": 'd"b\n😀'}, "server": {"data": "oci"}})]
    report = output(source, *facts)
    assert report["roots"] == [call("serve", "data")]
    assert report["forward"]["settings"] == [
        setting("set", "labels", ["oci"], ['d"b\n😀', "token", "s", "data"]),
    ]
    assert report["forward"]["unsafe"][0]["args"] == ["oci", 'd"b\n😀']
    failure([source], f"{source}:4:24: undefined fact hostname")
    failure([source, *facts, "--candidate", "unused(oci)"], "undefined fact swap")
    failure([source, "--facts", '{"server":{"data":"desktop"}}'], "conflicting fact")
    failure([source, *facts, *facts], "--facts: given twice")
    for bad in (
        "[]", "{", '{"f":{"a":null}}', '{"f":{"a":1.5}}', '{"f":{"a":1,"a":1}}',
        '{"f":{"a":[{}]}}', '{"a.b":{"a":1}}',
    ):
        failure([source, "--facts", bad], "--facts: ")

    # An equation in a rule is a requirement, not an input.
    source.write_text("a(m) <= { f(m) = 1, g(m) = f(m) }\nselect { a(box) }\n", encoding="utf-8")
    failure([source], "undefined fact f")
    assert output(source, "--facts", '{"f":{"box":[2,[true]]}}')["forward"]["settings"] == [
        setting("set", "f", ["box"], 1), setting("set", "g", ["box"], [2, [True]]),
    ]


def unsafe_blocks(source):
    source.write_text(
        'bluetooth(m) <= { nixos.bluetooth(m) = true, nixos.unsafe(m) ```nix\n'
        '  import ./bluetooth.nix\n'
        '  ``` }\n'
        'audio(m, x) <= { bluetooth(m),\n'
        '  home.unsafe(m, alice, [x, pkgs.hello]) ```nix\n'
        '{ a = "${x} \\n 雪"; } # x\n'
        '  ```, account.unsafe(m, alice) ```nix\n'
        'import ./bluetooth.nix\n'
        '```,\n'
        '}\n'
        'desk(m) <= { audio(m, 2), audio(m, 1), bluetooth(m) }\n'
        'select { desk(box), audio(box, 1) }\n',
        encoding="utf-8",
    )
    enabled = setting("set", "nixos.bluetooth", ["box"], True)
    first = block(source, 1, 62, "  import ./bluetooth.nix\n")

    def home(x):
        # The code is passed on as it is, with the parameter's name in it.
        return block(source, 5, 42, '{ a = "${x} \\n 雪"; } # x\n', "home", ["box", "alice", [x, {"ref": "pkgs.hello"}]])

    # The same code in another place is another block.
    account = block(source, 7, 33, "import ./bluetooth.nix\n", "account", ["box", "alice"])
    report = output(source, *have("nixos.bluetooth(box) = true"))
    # Two calls of one rule share the blocks whose arguments agree.
    assert report["forward"] == requirements([enabled], [first, home(1), home(2), account])
    assert report["conflicts"] == []
    # No evidence on the command line covers a block.
    assert report["satisfied"] == []
    nodes = by_name(report)
    assert nodes["bluetooth"]["direct"] == requirements([enabled], [first])
    assert nodes["desk"]["direct"] == requirements()
    direct = [node["direct"] for node in report["nodes"] if node["call"]["name"] == "audio"]
    assert direct == [requirements(unsafe=[home(1), account]), requirements(unsafe=[home(2), account])]

    # The compiler reports every scope, and only the backend knows which exist.
    source.write_text(
        "a(m) <= {\n  custom.option(m) = 1\n  custom.unsafe(m) ```nix\n{ }\n```\n  custom.unsafe([m], 1) ```nix\n{ }\n```\n}\n"
        "select { a(box) }\n",
        encoding="utf-8",
    )
    assert output(source)["forward"] == requirements(
        [setting("set", "custom.option", ["box"], 1)],
        [
            block(source, 3, 20, "{ }\n", "custom"),
            block(source, 6, 25, "{ }\n", "custom", [["box"], 1]),
        ],
    )

    def code(fences):
        source.write_text("a(m)<={" + fences + "}\nselect { a(box) }", encoding="utf-8")
        return [entry["code"] for entry in output(source)["forward"]["unsafe"]]

    assert code("nixos.unsafe(m) ````nix\n''\n```\n```,\n''\n`````") == ["''\n```\n```,\n''\n"]
    assert code("nixos.unsafe(m)\n\t``` nix \n{ }\n\t``` , nixos.unsafe(m)```nix\n```") == ["{ }\n", ""]
    # Other text after the backticks keeps the block open.
    assert code("nixos.unsafe(m) ```nix\n``` x\n ```\n") == ["``` x\n"]


def invalid_programs(source):
    fence = "```nix\n{ }\n```"
    for rule, message in (
        ("a(m)<={}", "duplicate rule"),
        ("b(p,p)<={}", "duplicate parameter"),
        ("b(true)<={}", "reserved parameter"),
        ("unsafe(m)<={}", "unsafe is reserved"),
        # Rules are checked even if nothing reaches them.
        ("b(m)<={missing(m)}", "undefined call missing"),
        ("b(m)<={a(m,1)}", "arity error"),
        ("b(v)<={b(1)}", "cycle"),
        ("b(m)<={c(m)} c(m)<={b(m)}", "cycle"),
        ("select { missing(box) }", "undefined call missing"),
        ("select { a }", "arity error"),
        ("select { a(box) a(laptop) }", "comma or newline"),
        ("b(m)<={x(m) = 1} select { b(1) }", "expected string arguments"),
        ("b(m)<={nixos.x([m]) = 1} select { b(box) }", "expected string arguments"),
        ("f(box)=1 f(box)=true", "conflicting fact"),
        # The rest are syntax errors, whose wording is not fixed.
        ("f(box) = g(box)", None),
        ("f(1) = 1", None),
        ("b(m)<={x(m)=}", None),
        ("b(m)<={x(m)=[1,}", None),
        ("b(m)<={x(m)=y.z}", None),
        ("b(m)<={x = 1}", None),
        ("b(m)<={x() = 1}", None),
        ("b(m)<={1 in x}", None),
        ("b(m)<={x(m) = @y}", None),
        ("b(m)<={@y.x(m) = 1}", None),
        (f"b(m)<={{unsafe(m) {fence}}}", None),
        (f"b(m)<={{nixos.deep.unsafe(m) {fence}}}", None),
        (f"b(m)<={{nixos.unsafe {fence}}}", None),
        (f"b(m)<={{nixos.unsafe() {fence}}}", None),
        ('b(m)<={nixos.unsafe(m, "b.nix")}', None),
        ("b(m)<={nixos.unsafe(m) ``nix\n``}", None),
        ("b(m)<={nixos.unsafe(m) ```\n{ }\n```}", None),
        ("b(m)<={nixos.unsafe(m) ```nixos\n{ }\n```}", None),
        ("b(m)<={nixos.unsafe(m) ```nix { }\n```}", None),
        ("b(m)<={\nnixos.unsafe(m) ```nix\n{ }\n}", "opened on line 3 has no closing fence"),
        ("b(m)<={nixos.unsafe(m) ````nix\n{ }\n```}", "opened on line 2 has no closing fence"),
    ):
        source.write_text("a(m)<={}\n" + rule, encoding="utf-8")
        failure([source], message or f"{source}:")


def arguments(source):
    source.write_text("a(m) <= { x(m) = 1 }\n", encoding="utf-8")
    failure([source, "--candidate", "missing(box)"], "undefined call missing")
    failure([source, "--candidate", "a(b(box))"], "--candidate")
    for evidence in (
        "a(box)", "x = 1", "x(box) = f(box)", '"x".y(box) = 1', "nixos.unsafe(box) ```nix\n{ }\n```",
    ):
        failure([source, "--have", evidence], "--have")
    for bad in ([], [source, "a(box)"], ["--props", source, "a(box)"], [source, "--unknown"]):
        failure(bad, "usage:")


def projects():
    """Rules of many files share one namespace, wherever the files lie."""
    fixture = [
        "extra.dsl",
        "props/audio/audio.dsl",
        "props/audio/mixer.dsl",
        "props/base.dsl",
        "props/net/bluetooth.dsl",
        "props/ui/nested/deep/display.dsl",
        "props/ui/other.dsl",
    ]
    report = output("--props", "props", "--props", "extra.dsl")
    # Hidden entries and files without .dsl are skipped: either would break the load.
    assert report["sources"] == fixture
    assert report["forward"]["unsafe"] == [
        block("props/audio/audio.dsl", 2, 19, "  import ./audio.nix\n"),
        block("props/audio/audio.dsl", 5, 19, "  import ./shared.nix\n"),
        block("props/audio/mixer.dsl", 2, 19, "  import ./shared.nix\n"),
        block("props/net/bluetooth.dsl", 2, 19, "  import ./shared.nix\n"),
    ]
    # Nobody selects the rule `other`, so its conflict stays out.
    assert report["conflicts"] == []
    nodes = by_name(report)
    assert set(nodes) == {"extra", "desktop", "editor", "display", "audio", "mixer", "bluetooth"}
    assert nodes["desktop"]["location"] == {"file": "props/base.dsl", "line": 2, "column": 1}

    # The order and overlap of the given paths change nothing.
    assert report == output(
        "--props", "extra.dsl", "--props", "props/net", "--props", "./props", "--props", "props/../props/base.dsl",
    )
    alone = output("props")
    assert alone["sources"] == fixture[1:] and alone["roots"] == []

    duplicate = failure(["--props", "props", "--props", "duplicate"], "duplicate rule editor")
    assert duplicate.splitlines() == [
        "duplicate/editor.dsl:2:1: duplicate rule editor",
        "props/base.dsl:1:1: duplicate rule editor",
    ]
    failure(["--props", "missing"], "missing: no such file or directory")

    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        (root / "a" / "b").mkdir(parents=True)
        (root / "real").mkdir()
        (root / "real" / "hidden.dsl").write_text("hidden(m) <= {}\n", encoding="utf-8")
        caller = root / "a" / "caller.dsl"
        caller.write_text("caller(m) <= { callee(m) }\nselect { caller(box) }\n", encoding="utf-8")
        os.symlink("../real", root / "a" / "linked")
        failure(["a"], "a/caller.dsl:1:1: in rule caller: undefined call callee", cwd=root)

        callee = root / "a" / "b" / "callee.dsl"
        callee.write_text("\n  callee(m) <= { nixos.unsafe(m) ```nix\n./m.nix\n``` }\n", encoding="utf-8")
        tree = output(".", cwd=root)
        assert tree["sources"] == ["a/b/callee.dsl", "a/caller.dsl", "real/hidden.dsl"]
        # The imported file need not exist, because the compiler never reads it.
        assert places(tree["forward"]["unsafe"]) == [("a/b/callee.dsl", 2, 34)]
        assert by_name(tree)["callee"]["location"] == {"file": "a/b/callee.dsl", "line": 2, "column": 3}
        # A linked directory is not walked, but a linked source is an error.
        assert output("a", cwd=root)["sources"] == ["a/b/callee.dsl", "a/caller.dsl"]
        alias = root / "real" / "alias.dsl"
        alias.symlink_to(caller)
        for path in ("real", "real/alias.dsl"):
            failure([path], "real/alias.dsl: is a symbolic link", cwd=root)

        broken = root / "a" / "b" / "broken.dsl"
        broken.write_text("x(m) <= {\n  p(m) = }\n", encoding="utf-8")
        failure(["a"], "a/b/broken.dsl:2:10: unexpected", cwd=root)
        broken.unlink()

        # --source reads one file under a name that the report repeats exactly.
        copy = root / "copy.txt"
        copy.write_text(
            "named(m) <= { nixos.unsafe(m) ```nix\n./n.nix\n``` }\nselect { named(box) }\n", encoding="utf-8",
        )
        name = "/virtual/./dir/named.dsl"
        named = output("--props", "a", "--source", name, copy, cwd=root)
        assert named["sources"] == [name, "a/b/callee.dsl", "a/caller.dsl"]
        assert named["forward"]["unsafe"][0] == block(name, 1, 31, "./n.nix\n")
        assert by_name(named)["named"]["location"]["file"] == name
        assert output("--source", name, copy, cwd=root)["roots"] == [call("named", "box")]
        failure(
            ["--source", "a/caller.dsl", copy, "--props", "a"],
            "a/caller.dsl: given twice with different text", cwd=root,
        )


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 test/cli.py PURPOSES_EXECUTABLE")
    EXECUTABLE = Path(sys.argv[1]).resolve()
    main()
