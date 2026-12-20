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


def call(name, *args):
    return {"name": name, "args": list(args)}


def fact(op, path, value, segments=None):
    return {"op": op, "path": path, "segments": segments or path.split("."), "value": value}


def block(file, line, column, code, path=(), args=()):
    return {
        "file": str(file), "line": line, "column": column,
        "path": list(path), "args": list(args), "code": code,
    }


def places(entries):
    return [(entry["file"], entry["line"], entry["column"]) for entry in entries]


def leaves(facts=(), unsafe=()):
    return {"facts": list(facts), "unsafe": list(unsafe)}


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
    sync = fact("set", "services.rsyncd.enable", True)
    assert nodes["sync"]["direct"] == leaves([sync])
    assert nodes["sync"]["leaves"] == leaves([sync, *ssh_leaves])

    full = output(
        example, development, "sync", *ssh_facts,
        "--have", 'services.rsyncd.enable = true',
        "--have", 'terminal.font = "Iosevka"',
        "--have", "pkgs.neovim in environment.systemPackages",
    )
    assert full["forward"] == leaves([sync, *report["forward"]["facts"]])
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
    rejected(example, ["editor", "--have", 'assume("display")'], "unexpected")

    with tempfile.TemporaryDirectory() as temp:
        source = Path(temp) / "test.dsl"
        source.write_text(
            'a(x,y)<={b(x),b(y),n has -14, n has 3}\n'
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
            [fact("set", "p.q", "tab\t雪"), fact("set", "p.q", False),
             fact("member", "n", -14), fact("member", "n", 3)],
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
            'bluetooth <= { hw.bluetooth = true, unsafe ```nix\n'
            '  import ./bluetooth.nix\n'
            '  ``` }\n'
            'audio(x) <= { bluetooth,\n'
            '  hm.unsafe ```nix\n'
            '{ a = "${x} \\n 雪"; } # x\n'
            '  ```, unsafe ```nix\n'
            'import ./bluetooth.nix\n'
            '```,\n'
            '}\n'
            'desk <= { audio(1), audio(2), bluetooth }\n',
            encoding="utf-8",
        )
        enabled = fact("set", "hw.bluetooth", True)
        first = block(source, 1, 44, "  import ./bluetooth.nix\n")
        # The compiler passes on the code as it is, with the DSL parameter's name in it.
        hm = block(source, 5, 13, '{ a = "${x} \\n 雪"; } # x\n', ["hm"])
        # The same code in another place is another block.
        again = block(source, 7, 15, "import ./bluetooth.nix\n")
        report = output(source, "desk", "audio(1)")
        assert report["sources"] == [str(source)]
        # Two calls of one rule share its blocks.
        assert report["forward"] == leaves([enabled], [first, hm, again])
        assert report["conflicts"] == []
        nodes = {node["call"]["name"]: node for node in report["nodes"]}
        assert nodes["bluetooth"]["direct"] == leaves([enabled], [first])
        assert nodes["bluetooth"]["location"] == {"file": str(source), "line": 1, "column": 1}
        assert nodes["audio"]["direct"] == leaves(unsafe=[hm, again])
        assert nodes["audio"]["leaves"] == report["forward"]
        assert nodes["desk"]["direct"] == leaves()
        # No evidence on the command line covers a block.
        assert output(source, "desk", "--have", "hw.bluetooth = true")["satisfied"] == []
        rejected(source, ["desk", "--have", 'unsafe("bluetooth.nix")'], "unexpected")
        rejected(source, ["desk", "--have", "unsafe ```nix\n{ }\n```"], "unexpected")

        def code(text):
            source.write_text(text, encoding="utf-8")
            return [entry["code"] for entry in output(source, "a")["forward"]["unsafe"]]

        assert code("a<={unsafe ````nix\n''\n```\n```,\n''\n`````}") == ["''\n```\n```,\n''\n"]
        assert code("a<={unsafe\n\t``` nix \n{ }\n\t``` , unsafe```nix\n```}") == ["{ }\n", ""]
        # Other text after the backticks keeps the block open.
        assert code("a<={unsafe ```nix\n``` x\n ```\n}") == ["``` x\n"]
        assert code("a<={a.unsafe = 1, b.unsafe has 2, 3 in unsafe}") == []

        for rule, message in (
            ("unsafe<={}", "unsafe is reserved"),
            ('b<={unsafe("b.nix")}', "a ```nix block"),
            ("b(f)<={hm.unsafe(f)}", "a ```nix block"),
            ("b<={unsafe}", "a ```nix block"),
            ("b<={unsafe ``nix\n``}", "a ```nix block"),
            ("b<={unsafe ```\n{ }\n```}", "unexpected"),
            ("b<={unsafe ```nixos\n{ }\n```}", "unexpected"),
            ("b<={unsafe ```nix { }\n```}", "unexpected"),
            ("b<={\nunsafe ```nix\n{ }\n}", "opened on line 3 has no closing fence"),
            ("b<={unsafe ````nix\n{ }\n```}", "opened on line 2 has no closing fence"),
            ("a<={}", "duplicate rule"),
            ("b(p,p)<={}", "duplicate parameter"),
            ("b<={missing}", "undefined call"),
            # A premise the compiler cannot check is no clause, so it never passes silently.
            ('b<={assume("display")}', "undefined call assume"),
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

    named_arguments()
    argument_requirements()
    unsafe_arguments()
    projects()
    print("CLI verification passed")


def named_arguments():
    """--args fills @name in option paths and values before all comparisons."""
    with tempfile.TemporaryDirectory() as temp:
        source = Path(temp) / "test.dsl"
        source.write_text(
            'a <= { @hm.x.list = [1], 2 in @system.hm.list, p.q = pkgs.hm, @hm.unsafe ```nix\n'
            '{ }\n'
            '```, @system.deep.unsafe ```nix\n'
            '{ }\n'
            '```, unsafe ```nix\n'
            '{ }\n'
            '``` }\n'
            'b <= { @direct.x.list has 2, @direct.x.list has 1 }\n'
            'c(user) <= { hm.x = user, hm.y = @user, @user in hm.z, hm.l = [[@user], true] }\n'
            'd <= { c("literal"), leaf(@user), leaf([@user]) }\n'
            'leaf(v) <= { leaf has v }\n'
            'e <= { @option = 1 }\n'
            'f <= { @option has @option-value, @hm.unsafe = 2 }\n',
            encoding="utf-8",
        )
        user = ["home-manager", "users", "first.last"]
        args = json.dumps({
            "hm": {"path": user}, "direct": {"path": user}, "system": {"path": []},
            "option": {"path": ["one"]}, "option-value": [1, ["x", False]],
            "user": 'al"ice ${x}', "unused": [],
        })

        def bound(*rest):
            return output(source, *rest, "--args", args)

        path = "home-manager.users.first.last.x.list"
        exact = fact("set", path, [1], [*user, "x", "list"])
        member = fact("member", path, 2, [*user, "x", "list"])
        expected = leaves(
            [exact, fact("set", "p.q", {"ref": "pkgs.hm"}), fact("member", "hm.list", 2)],
            [block(source, 1, 74, "{ }\n", user), block(source, 3, 26, "{ }\n", ["deep"]),
             block(source, 5, 13, "{ }\n")],
        )
        report = bound("a")
        assert report["forward"] == expected
        assert report["nodes"][0]["direct"] == report["nodes"][0]["leaves"] == expected

        # Two arguments with one path name one option.
        both = bound("a", "b")
        assert both["conflicts"] == [{"path": path, "values": ["[1]"], "missing": ["2"]}]
        assert member in both["forward"]["facts"]

        # Evidence is concrete, and candidates are resolved before the reverse lookup.
        have = 'home-manager.users."first.last".x.list = [2, 1]'
        assert bound("--candidate", "b", "--have", have)["satisfied"] == [call("b")]
        assert bound("--candidate", "b", "--have", "direct.x.list = [2, 1]")["satisfied"] == []
        assert bound(
            "--candidate", "b", "--have", "home-manager.users.first.last.x.list = [2, 1]",
        )["satisfied"] == []

        # A path without @ stays as written, and a parameter can share an argument's name.
        name = 'al"ice ${x}'
        report = bound("d")
        assert report["forward"]["facts"] == [
            fact("set", "hm.l", [[name], True]), fact("set", "hm.x", "literal"),
            fact("set", "hm.y", name), fact("member", "hm.z", name),
            fact("member", "leaf", name), fact("member", "leaf", [name]),
        ]
        nodes = {node["call"]["name"]: node for node in report["nodes"]}
        assert nodes["d"]["calls"] == [call("c", "literal"), call("leaf", name), call("leaf", [name])]
        assert bound("e", "f")["forward"]["facts"] == [
            fact("set", "home-manager.users.first.last.unsafe", 2, [*user, "unsafe"]),
            fact("set", "one", 1), fact("member", "one", [1, ["x", False]]),
        ]

        root = ["--args", '{"option":{"path":[]}}']
        rejected(source, ["e", *root], f"{source}:12:8: @option is the root, which is no option")
        rejected(source, ["leaf(@user)", "--args", args], "@user has a value only inside a rule")
        rejected(source, ["b", "--have", "@hm.x = 1", "--args", args], "unexpected")
        rejected(source, ["b", "--prefixes", args], "usage:")
        for bad, message in (
            ("[]", "expected a JSON object"), ("{", "malformed or unsupported JSON"),
            ('{"hm":null}', "malformed or unsupported JSON"), ('{"hm":1.5}', "malformed or unsupported JSON"),
            ('{"hm":1,"hm":1}', "malformed or unsupported JSON"),
            ('{"hm":{}}', "hm: expected"), ('{"hm":{"path":"x"}}', "hm: expected"),
            ('{"hm":{"path":[1]}}', "hm: expected"), ('{"hm":{"path":[""]}}', "hm: expected"),
            ('{"hm":{"path":[],"x":1}}', "hm: expected"), ('{"hm":{"ref":"pkgs.x"}}', "hm: expected"),
            ('{"hm":[{"path":[]}]}', "hm: expected"), ('{"a.b":1}', "is not a name"), ('{"@a":1}', "is not a name"),
        ):
            rejected(source, ["b", "--args", bad], message)
        rejected(source, ["b", "--args", args, "--args", args], "given twice")

        for rule, message in (
            ("b<={x=@y.z}", "unexpected"), ("b<={@ y=1}", "unexpected"), ("b<={@y}", "unexpected"),
            ("b(@y)<={}", "unexpected"), ("b<={x.@y=1}", "unexpected"),
            ("b<={x=y}", "unbound parameter y; write @y for a named argument"),
            ("b<={x=@y, @y.z=1}", f"{source}:2:1: in rule b: @y is a Value at {source}:2:7 but a Path at {source}:2:11"),
            ("b<={c, x=@y} c<={@y.z=1}", "in rule b: @y is a Path"),
        ):
            source.write_text("a<={}\n" + rule, encoding="utf-8")
            rejected(source, ["a"], message)


def argument_requirements():
    """The report infers what each rule needs, and only reached rules need values."""
    with tempfile.TemporaryDirectory() as temp:
        source = Path(temp) / "test.dsl"
        source.write_text(
            'desktop <= { shell, plain }\n'
            'shell <= {\n'
            '  git(@user),\n'
            '  @hm.zsh = true,\n'
            '}\n'
            'git(name) <= { @hm.git = name }\n'
            'plain <= { x = 1 }\n'
            'unused <= { desktop, @other.unsafe([@extra]) ```nix\n'
            '{ }\n'
            '``` }\n'
            'other-use <= { @user.x = 1 }\n',
            encoding="utf-8",
        )
        shell = {"hm": "Path", "user": "Value"}
        args = ["--args", '{"user":"alice","hm":{"path":[]}}']
        report = output(source, "desktop", *args)
        assert {node["call"]["name"]: node["required"] for node in report["nodes"]} == {
            "desktop": shell, "shell": shell, "git": {"hm": "Path"}, "plain": {},
        }
        assert report["rules"] == [
            {"name": "desktop", "required": shell},
            {"name": "shell", "required": shell},
            {"name": "git", "required": {"hm": "Path"}},
            {"name": "plain", "required": {}},
            {"name": "unused", "required": {**shell, "other": "Path", "extra": "Value"}},
            {"name": "other-use", "required": {"user": "Path"}},
        ]
        # Introspection needs no values.
        assert output(source, "plain")["rules"] == report["rules"]

        chain = "called through desktop -> shell; desktop requires hm: Path, user: Value"
        for selection, given, message in (
            (["desktop"], "{}",
             f"{source}:3:7: in rule shell: missing argument user, expected a Value; {chain}"),
            (["desktop"], '{"user":{"path":["x"]}}',
             f"{source}:3:7: in rule shell: argument user is a Path, expected a Value; {chain}"),
            (["desktop"], '{"user":"alice"}',
             f"{source}:4:3: in rule shell: missing argument hm, expected a Path; {chain}"),
            (["git(1)"], '{"hm":["x"]}',
             f"{source}:6:16: in rule git: argument hm is a Value, expected a Path; git requires hm: Path"),
            (["plain", "--candidate", "shell"], "{}", "missing argument user"),
            # One argument cannot serve two selected rules that differ in its kind.
            (["desktop", "other-use"], args[1],
             f"{source}:11:16: in rule other-use: argument user is a Value, expected a Path"),
        ):
            rejected(source, [*selection, "--args", given], message)
        rejected(source, ["desktop"], "missing argument user")


def unsafe_arguments():
    """An unsafe block carries concrete values next to its unchanged code."""
    with tempfile.TemporaryDirectory() as temp:
        source = Path(temp) / "test.dsl"
        code = 'user: extra: { x = "${user}"; }\n'
        source.write_text(
            'a(p) <= { unsafe(@user, [p, 2, pkgs.hello]) ```nix\n' + code + '```,\n'
            '  @hm.unsafe(true) ```nix\n' + code + '``` }\n'
            'b <= { a("x"), a("y"), a("x") }\n'
            'c <= { hm.deep.unsafe() ```nix\n``` }\n',
            encoding="utf-8",
        )
        args = ["--args", '{"user":"alice","hm":{"path":["home"]}}']

        def first(value):
            return block(source, 1, 45, code, args=["alice", [value, 2, {"ref": "pkgs.hello"}]])

        second = block(source, 4, 20, code, ["home"], [True])
        report = output(source, "b", "c", *args)
        # Different values make different blocks. Equal ones are one block.
        assert report["forward"]["unsafe"] == [
            first("x"), first("y"), second, block(source, 8, 25, "", ["hm", "deep"]),
        ]
        direct = [node["direct"]["unsafe"] for node in report["nodes"] if node["call"]["name"] == "a"]
        assert direct == [[first("x"), second], [first("y"), second]]
        for rule, message in (
            ("a<={unsafe(x) ```nix\n``` }", "unbound parameter x"),
            ("a<={unsafe([x]) ```nix\n``` }", "unbound parameter x"),
            ("a<={unsafe(@x.y) ```nix\n``` }", "unexpected"),
            ("a<={unsafe(1 ```nix\n``` }", "unexpected"),
            ("a<={unsafe(@x) ```nix\n``` }", "missing argument x, expected a Value"),
        ):
            source.write_text(rule, encoding="utf-8")
            rejected(source, ["a"], message)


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
    assert report["forward"]["unsafe"] == [
        block("props/audio/audio.dsl", 2, 10, "  import ./audio.nix\n"),
        block("props/audio/audio.dsl", 5, 10, "  import ./shared.nix\n"),
        block("props/audio/mixer.dsl", 2, 10, "  import ./shared.nix\n"),
        block("props/net/bluetooth.dsl", 2, 10, "  import ./shared.nix\n"),
    ]
    assert report["conflicts"] == []
    nodes = {node["call"]["name"]: node for node in report["nodes"]}
    assert set(nodes) == {"extra", "desktop", "editor", "display", "audio", "mixer", "bluetooth"}
    assert nodes["display"]["location"] == {
        "file": "props/ui/nested/deep/display.dsl", "line": 1, "column": 1,
    }
    assert nodes["desktop"]["location"] == {"file": "props/base.dsl", "line": 2, "column": 1}
    assert places(nodes["mixer"]["direct"]["unsafe"]) == [("props/audio/mixer.dsl", 2, 10)]

    # The order and overlap of the given paths change nothing but the roots.
    reordered = output(
        "--props", "extra.dsl", "--props", "props/net", "--props", "./props",
        "--props", "props/../props/base.dsl", *reversed(selection),
    )
    assert reordered["roots"] == list(reversed(report["roots"]))
    assert {**reordered, "roots": None} == {**report, "roots": None}
    assert output("props", "editor")["sources"] == fixture[1:]

    # A rule nobody selects adds nothing, so its conflict stays out.
    conflict = output("--props", "props", "editor", "other")
    assert conflict["conflicts"] == [
        {"path": "test.fonts", "values": ['["a","b","a"]'], "missing": ['"c"']},
    ]
    # The compiler never reads the file that an unsafe block imports.
    assert output("--props", "props", "absent")["forward"]["unsafe"][0]["code"] == "  import ./absent.nix\n"

    duplicate = failure(["--props", "props", "--props", "duplicate", "editor"], "duplicate rule editor")
    assert duplicate.splitlines() == [
        "duplicate/editor.dsl:2:1: duplicate rule editor",
        "props/base.dsl:1:1: duplicate rule editor",
    ]
    failure(["--props", "missing", "editor"], "missing: no such file or directory")
    failure(["--props", "links/source", "linked"], "links/source/alias.dsl: is a symbolic link")
    failure(["--props", "links/source/alias.dsl", "linked"], "is a symbolic link")
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        (root / "a" / "b").mkdir(parents=True)
        (root / "real").mkdir()
        (root / "a" / "caller.dsl").write_text("caller <= { callee, unsafe ```nix\n./m.nix\n``` }\n", encoding="utf-8")
        (root / "real" / "hidden.dsl").write_text("hidden <= {}\n", encoding="utf-8")
        os.symlink("../real", root / "a" / "linked")
        failure(["--props", "a", "caller"], "a/caller.dsl:1:1: in rule caller: undefined call callee", cwd=root)
        (root / "a" / "b" / "callee.dsl").write_text("\n  callee <= { unsafe ```nix\n./m.nix\n``` }\n", encoding="utf-8")
        tree = output("--props", ".", "caller", cwd=root)
        # A linked directory is not walked.
        assert tree["sources"] == ["a/b/callee.dsl", "a/caller.dsl", "real/hidden.dsl"]
        assert places(tree["forward"]["unsafe"]) == [("a/b/callee.dsl", 2, 22), ("a/caller.dsl", 1, 28)]
        assert output("--props", "a", "caller", cwd=root)["sources"] == ["a/b/callee.dsl", "a/caller.dsl"]
        located = {n["call"]["name"]: n["location"] for n in tree["nodes"]}
        assert located["callee"] == {"file": "a/b/callee.dsl", "line": 2, "column": 3}

        (root / "a" / "b" / "broken.dsl").write_text("x <= {\n  p = }\n", encoding="utf-8")
        failure(["--props", "a", "caller"], "a/b/broken.dsl:2:7: unexpected", cwd=root)
        (root / "a" / "b" / "broken.dsl").unlink()

        # --source reads one file under a name that the report repeats exactly.
        copy = root / "copy.txt"
        copy.write_text('named <= { caller, unsafe ```nix\n./n.nix\n``` }\n', encoding="utf-8")
        named = output("--props", "a", "--source", "/virtual/./dir/named.dsl", copy, "named", cwd=root)
        assert named["sources"] == ["/virtual/./dir/named.dsl", "a/b/callee.dsl", "a/caller.dsl"]
        assert named["forward"]["unsafe"][0] == block("/virtual/./dir/named.dsl", 1, 27, "./n.nix\n")
        assert {n["call"]["name"]: n["location"]["file"] for n in named["nodes"]}["named"] == "/virtual/./dir/named.dsl"
        failure(
            ["--source", "a/caller.dsl", copy, "--props", "a", "caller"],
            "a/caller.dsl: given twice with different text", cwd=root,
        )


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 test/cli.py PURPOSES_EXECUTABLE")
    EXECUTABLE = Path(sys.argv[1]).resolve()
    main()
