import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def run(*args, cwd=HERE, env=None):
    return subprocess.run(
        [str(EXECUTABLE), *map(str, args)],
        cwd=cwd,
        env={**os.environ, **(env or {})},
        capture_output=True,
        text=True,
        check=False,
    )


def output(*args, **where):
    result = run(*args, **where)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


def text(*args, **where):
    result = run(*args, **where)
    assert result.returncode == 0, result.stderr
    return result.stdout


def failure(args, message, **where):
    result = run(*args, **where)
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
        for check in (
            queries, values, world, unsafe_blocks, invalid_programs, arguments, reasons, removals, question_arguments,
        ):
            check(source)
    projects()
    flakes()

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


PURPOSES = """\
desk(m, u) <= { shell(m, u), web(server(web)), nixos.p."q.r"(m) = 1 }
laptop(m, u) <= {
  shell(m, u)
  fonts(m, u)
}
shell(m, u) <= {
  home.git.enable(m, u) = true
  account.extraGroups(m, u) has "wheel"
}
fonts(m, u) <= { shell(m, u), nixos.fonts(m) = [mono, sans], nixos.unsafe(m) ```nix
  { }
  ```
}
mono(m) <= { mono in nixos.fonts(m), custom.option(m) = 1, custom.unsafe(m) ```nix
  { }
  ```
}
web(m) <= { nixos.web.enable(m) = true }
idle(m) <= { nixos.web.enable(m) = true }
server(web) = oci
select { desk(box, alice), laptop(box, alice), mono(box), shell(box, alice), web(oci), laptop(pad, bob) }
"""


def node(source, line, *args):
    return {"call": call(*args), "location": {"file": str(source), "line": line, "column": 1}}


def reason(*chain):
    return {"root": chain[0], "chain": list(chain)}


def reasons(source):
    source.write_text(PURPOSES, encoding="utf-8")
    desk, laptop, shell = (call(name, "box", "alice") for name in ("desk", "laptop", "shell"))
    mono, fonts, web = call("mono", "box"), call("fonts", "box", "alice"), call("web", "oci")

    enabled = setting("set", "nixos.web.enable", ["oci"], True)
    from_web = {
        "declaredBy": [node(source, 18, "web", "oci")],
        "requiredBy": [reason(desk, web), reason(web)],
    }
    answer = output("why", "oci", "web.enable", source, "--json")
    assert answer == {
        "kind": "option", "host": "oci", "option": "web.enable", "settings": [{**enabled, **from_web}],
    }
    for same in (
        ("--json", source, "why", "oci", "web.enable"),
        ("why", "--props", source, "oci", "--json", "web.enable"),
        ("--source", source, source, "why", "oci", "web.enable", "--json"),
    ):
        assert output(*same) == answer, same
    assert text("why", "oci", "web.enable", source) == f"""\
oci: web.enable

nixos.web.enable(oci) = true
  declared by web(oci) at {source}:18:1
  required by:
    desk(box, alice) -> web(oci)
    web(oci)
"""

    def found(*args):
        return [(s["option"], s["args"], s["value"]) for s in output("why", *args, source, "--json")["settings"]]

    git = ("home.git.enable", ["box", "alice"], True)
    assert found("box", "git.enable", "--user", "alice") == [git]
    assert found("box", "home-manager.users.alice") == [git]
    assert found("box", "git.enable", "--user", "bob") == found("box", "git.enable") == []
    assert found("box", "users.users.alice.extraGroups") == [("account.extraGroups", ["box", "alice"], "wheel")]
    assert found("box", 'p."q.r"') == found("box", '"p"') == [('nixos.p."q.r"', ["box"], 1)]
    assert found("box", "p.q.r") == found("box", "option") == []
    assert found("oci", "web.enable.inner") == [("nixos.web.enable", ["oci"], True)]
    assert text("why", "box", "p.q.r", source) == """\
box: p.q.r
  no rule declares this option
  Unsafe blocks on box may define it. Add --flake FLAKE to look inside them.
"""
    assert "Unsafe" not in text("why", "oci", "p.q.r", source)

    wheel = output("why", 'account.extraGroups(box, alice) has "wheel"', source, "--json")
    assert wheel == {
        "kind": "requirement",
        "requirement": setting("member", "account.extraGroups", ["box", "alice"], "wheel"),
        "active": True,
        "declaredBy": [node(source, 6, "shell", "box", "alice")],
        "requiredBy": [reason(desk, shell), reason(laptop, shell), reason(shell)],
    }
    assert output(source, "why", "wheel in account.extraGroups(box, alice)", "--json") == wheel
    member = output("why", "nixos.fonts(box) has mono", "--props", source, "--json")
    assert member["declaredBy"] == [node(source, 10, "fonts", "box", "alice"), node(source, 14, "mono", "box")]
    assert member["requiredBy"] == [reason(laptop, fonts), reason(mono)]
    assert text("why", "nixos.fonts(box) has serif", source) == (
        'nixos.fonts(box) has "serif"\n  not required by the selection\n'
    )

    assert output("why", "web(oci)", source, "--json") == {
        "kind": "call", **node(source, 18, "web", "oci"),
        "reached": True, "covered": True, "requiredBy": from_web["requiredBy"],
    }
    for target, covered, line in (
        ("idle(oci)", True, "  no selected call reaches it, but the selection covers its requirements"),
        ("idle(box)", False, "  no selected call reaches it, and the selection does not cover its requirements"),
    ):
        answer = output("why", target, source, "--json")
        assert (answer["reached"], answer["covered"], answer["requiredBy"]) == (False, covered, [])
        assert text("why", target, source) == f"{target} at {source}:19:1\n{line}\n"
    failure(["why", "missing(box)", source], "undefined call missing")
    failure(["why", "idle(box) and", source], "why: expected '<host> <option>', a call, or a requirement")
    failure(["why", "box", "p..q", source], "why: option:1:3: unexpected")

    for clause, message in (
        ("nixos.web.enable(m, extra) = true", "invalid option or argument count for nixos.web.enable"),
        ("nixos(m) = true", "invalid option or argument count for nixos"),
        ("home.web.enable(m) = true", "home expects 2 nonempty string arguments"),
        ("home.unsafe(m) ```nix\n{ }\n```", "home expects 2 nonempty string arguments"),
    ):
        source.write_text(f"a(m) <= {{ {clause} }}\nselect {{ a(box) }}\n", encoding="utf-8")
        failure(["why", "box", "web.enable", source], f"why: {message}")
        assert output(source)["roots"] == [call("a", "box")]


def removals(source):
    source.write_text(PURPOSES, encoding="utf-8")
    desk, laptop, shell = (call(name, "box", "alice") for name in ("desk", "laptop", "shell"))
    mono, web = call("mono", "box"), call("web", "oci")
    nothing = {"calls": [], "settings": [], "unsafe": []}

    answer = output("remove", "laptop(box, alice)", source, "--json")
    assert answer == {
        "target": laptop,
        "removed": {
            "calls": [node(source, 10, "fonts", "box", "alice"), node(source, 2, "laptop", "box", "alice")],
            "settings": [setting("set", "nixos.fonts", ["box"], ["mono", "sans"])],
            "unsafe": [block(source, 10, 78, "  { }\n")],
        },
        "kept": {
            "calls": [{**node(source, 6, "shell", "box", "alice"), "by": [desk, shell]}],
            "settings": [{**setting("member", "nixos.fonts", ["box"], "mono"), "by": [mono]}],
            "unsafe": [],
        },
    }
    assert output("--props", source, "--json", "remove", "laptop(box,alice)") == answer
    assert text(source, "remove", "laptop(box, alice)") == f"""\
remove laptop(box, alice)

removed calls:
  fonts(box, alice) at {source}:10:1
  laptop(box, alice) at {source}:2:1

removed settings:
  nixos.fonts(box) = ["mono", "sans"]

removed unsafe blocks:
  nixos.unsafe(box) at {source}:10:78

kept calls:
  shell(box, alice) at {source}:6:1
    <- desk(box, alice)
    <- shell(box, alice)

kept settings:
  nixos.fonts(box) has "mono"
    <- mono(box)
"""

    assert output("remove", "desk(box, alice)", source, "--json") == {
        "target": desk,
        "removed": {
            "calls": [node(source, 1, "desk", "box", "alice")],
            "settings": [setting("set", 'nixos.p."q.r"', ["box"], 1)],
            "unsafe": [],
        },
        "kept": {
            **nothing,
            "calls": [
                {**node(source, 6, "shell", "box", "alice"), "by": [laptop, shell]},
                {**node(source, 18, "web", "oci"), "by": [web]},
            ],
        },
    }
    assert output("remove", "web(oci)", source, "--json") == {
        "target": web, "removed": nothing, "kept": {**nothing, "calls": [{**node(source, 18, "web", "oci"), "by": [desk]}]},
    }
    assert text("remove", "web(oci)", source) == f"""\
remove web(oci)

nothing removed

kept calls:
  web(oci) at {source}:18:1
    <- desk(box, alice)
"""
    gone = output("remove", "mono(box)", source, "--json")
    assert gone["removed"]["settings"] == [setting("set", "custom.option", ["box"], 1)]
    assert [entry["scope"] for entry in gone["removed"]["unsafe"]] == ["custom"]
    assert gone["kept"]["settings"] == [
        {**setting("member", "nixos.fonts", ["box"], "mono"), "by": [laptop]},
    ]

    failure(["remove", "fonts(box, alice)", source], 'remove: fonts("box", "alice") is not selected')
    failure(["remove", "nixos.p(box) = 1", source], "remove: call:1:")


def question_arguments(source):
    source.write_text("a(m) <= { nixos.x(m) = port(m) }\nselect { a(box) }\n", encoding="utf-8")
    facts = ["--facts", '{"port":{"box":1}}']
    assert output(*facts, "why", "box", "x", source, "--json")["settings"][0]["value"] == 1
    assert output("remove", "a(box)", *facts, source, "--json")["removed"]["settings"][0]["value"] == 1
    failure(["why", "box", "x", source, "--facts", "[]"], "--facts: ")
    failure(["why", "box", "x"], "--props PATH")
    for bad in (
        ["why"], ["remove"], ["why", "a(box)"], ["remove", "a(box)"], [source, "why"], [source, "remove"],
        ["why", "box", "x", "y", source], ["remove", "a(box)", "a(box)", source],
        ["--props", source, "why"], ["--props", source, "why", "box", "x", "y"],
        ["--props", source, "remove", "a(box)", source], ["--props", source, source, "why", "a(box)"],
        ["why", "a(box)", source, "--candidate", "a(box)"], ["remove", "a(box)", source, "--have", "x(box) = 1"],
        ["why", "a(box)", source, "--user", "alice"], ["remove", "a(box)", source, "--user", "alice"],
        ["why", "box", "x", source, "--user", "alice", "--user", "bob"], ["why", "box", "x", source, "--unknown"],
        ["why", "a(box)", source, "--flake", "."], ["remove", "a(box)", source, "--flake", "."],
        [source, "--json"], [source, "--user", "alice"], [source, "--flake", "."],
    ):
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


FLAKE = {
    "flake.nix": """
{
  outputs = _: let
    lib = import ./lib;
    plan = (import ./purposes { inherit lib; }).compile { from = [ ./props ./rules.dsl ]; };
  in {
    nixosConfigurations.box = lib.evalModules {
      specialArgs = { pkgs = { }; outside = ./outside.nix; };
      modules = [ ./options.nix ./host.nix (plan.nixos "box") ];
    };
  };
}
""",
    "options.nix": """
{ lib, ... }:
let
  inherit (lib) types;
  list = lib.mkOption { type = types.listOf types.str; default = [ ]; };
in
{
  options = {
    inherit list;
    group = { inherit list; unset = list; };
    empty = lib.mkOption { type = types.str; };
    assertions = lib.mkOption { type = types.listOf types.attrs; };
    sysctl = lib.mkOption { type = types.attrsOf types.int; default = { }; };
    settings = lib.mkOption {
      type = types.submodule { freeformType = types.attrsOf types.int; options = { inherit list; }; };
    };
    home-manager.users = lib.mkOption {
      type = types.attrsOf (types.submodule ({ name, ... }: {
        options = { inherit list; inner.${name} = list; };
      }));
    };
  };
}
""",
    "host.nix": """
{ lib, ... }:
{
  list = [ "host" ];
  sysctl = lib.mkMerge [ { a = 1; } { "a.b" = lib.mkIf false 1; } ];
  home-manager.users.alice = { ... }: { inner.alice = [ "host" ]; };
}
""",
    "outside.nix": """{ group.list = [ "outside" ]; }\n""",
    "rules.dsl": """\
select { rooted(box) }

rooted(m) <= { nixos.unsafe(m) ```nix
  { sysctl.rooted = 3; }
  ```
}
""",
    "props/rules.dsl": """\
all(m) <= { stated(m), direct(m), nested(m), outside(m), person(m, alice), person(m, bob), nixos.list(m) has all }
stated(m) <= { nixos.list(m) has stated, nixos.settings.declared(m) = 1 }
direct(m) <= { nixos.unsafe(m) ```nix
  { lib, ... }: {
    list = [ "direct" ];
    sysctl."a.b" = lib.mkForce 2;
    settings = { free = 1; list = [ "direct" ]; };
  }
  ```
}
nested(m) <= { nixos.unsafe(m) ```nix
  import ./modules
  ```
}
outside(m) <= { nixos.unsafe(m) ```nix
  { outside, ... }: { imports = [ outside ]; }
  ```
}
person(m, u) <= { home.unsafe(m, u, u) ```nix
  user: { list = [ user ]; inner.${user} = [ "rule" ]; }
  ```
}
select { all(box) }
""",
    "props/modules/default.nix": "{ imports = [ ../shared.nix ]; }\n",
    "props/shared.nix": """{ list = [ "shared" ]; home-manager.users.bob.list = [ "shared" ]; }\n""",
}


def flakes():
    if LIBRARY is None:
        print("skipped the flake test, which needs the lib directory of nixpkgs")
        return
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp).resolve() / "flake"
        shutil.copytree(LIBRARY, root / "lib")
        shutil.copytree(HERE.parent / "nix", root / "purposes")
        subprocess.run(["chmod", "-R", "u+w", root], check=True)
        for name, content in FLAKE.items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(content, encoding="utf-8")
        # The build sandbox of checks.cli has no Nix daemon, so the store is private.
        env = {
            "NIX_REMOTE": f"{temp}/store", "NIX_STATE_DIR": f"{temp}/state", "NIX_CONF_DIR": temp, "HOME": temp,
            "NIX_CONFIG": "substitute = false\nflake-registry =",
        }
        here = {"cwd": root, "env": env}

        def why(option, *args):
            answer = output("why", "box", option, "--props", "props", "--flake", ".", "--json", *args, **here)
            assert "candidateUnsafe" not in answer and "path" not in answer
            rules = [s["declaredBy"][0]["call"]["name"] for s in answer["settings"]]
            return rules, [b["declaredBy"][0]["call"] for b in answer["unsafe"]], answer["external"]

        direct, nested, outside = (call(name, "box") for name in ("direct", "nested", "outside"))
        alice, bob = (call("person", "box", name) for name in ("alice", "bob"))
        assert why("list") == (["all", "stated"], [direct, nested], ["host.nix"])
        assert why("group") == why("group.list")[:2] + (["options.nix"],)
        assert why("group.list") == ([], [outside], [])
        assert why("group.unset") == ([], [], ["options.nix"])
        assert why("empty") == ([], [], [])

        assert why("sysctl.a") == ([], [], ["host.nix"])
        assert why('sysctl."a.b"') == ([], [direct], [])
        assert why("settings.free") == ([], [direct], [])
        assert why("settings.declared") == (["stated"], [], [])
        assert why("settings.list") == ([], [direct], [])

        assert why("list", "--user", "alice") == ([], [alice], [])
        assert why("home-manager.users.bob.list") == ([], [nested, bob], [])
        assert why("inner.alice", "--user", "alice") == ([], [alice], ["host.nix"])

        answer = output("why", "box", "group.list", "--props", "props", "--flake", ".", "--json", **here)
        place = {"file": "props/rules.dsl", "line": 15, "column": 1}
        assert answer["unsafe"] == [{
            **block("props/rules.dsl", 15, 33, "  { outside, ... }: { imports = [ outside ]; }\n"),
            "declaredBy": [{"call": outside, "location": place}],
            "requiredBy": [reason(call("all", "box"), outside)],
        }]
        assert text("why", "box", "inner.alice", "--user", "alice", "rules.dsl", "--flake", "..", cwd=root / "props", env=env) == """\
box: home-manager.users.alice.inner.alice

home.unsafe(box, alice, alice) at rules.dsl:19:40
  declared by person(box, alice) at rules.dsl:19:1
  required by:
    all(box) -> person(box, alice)

outside purposes DSL:
  host.nix
"""
        assert text("why", "box", "empty", "props", "--flake", ".", **here) == "box: empty\n  nothing defines this option\n"

        above, below = ("rules.dsl", 3, 32), ("props/rules.dsl", 3, 32)
        blocks = places(output("--props", ".", **here)["forward"]["unsafe"])
        assert above in blocks and below in blocks
        archive = shutil.make_archive(f"{temp}/archive", "gztar", temp, "flake")
        for option, place in (("sysctl.rooted", above), ('sysctl."a.b"', below)):
            for flake in (".", f"file://{archive}"):
                answer = output("why", "box", option, "--props", ".", "--flake", flake, "--json", **here)
                assert (places(answer["unsafe"]), answer["external"]) == ([place], []), (option, flake)
        answer = output(
            "why", "box", "sysctl.rooted", "--props", ".", "--props", "../rules.dsl", "--flake", ".", "--json",
            cwd=root / "props", env=env,
        )
        assert (places(answer["unsafe"]), answer["external"]) == ([("../rules.dsl", 3, 32)], [])

        failure(["why", "box", "missing", "props", "--flake", "."], "box has no option missing", **here)
        failure(["why", "other", "list", "props", "--flake", "."], "no nixosConfigurations.other", **here)
        assert not (root / "flake.lock").exists()


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        raise SystemExit("usage: python3 test/cli.py PURPOSES_EXECUTABLE [NIXPKGS_LIB]")
    EXECUTABLE = Path(sys.argv[1]).resolve()
    LIBRARY = Path(sys.argv[2]) if len(sys.argv) == 3 else None
    main()
