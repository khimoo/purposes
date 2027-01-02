"""Command line for the Nix implementation of Purposes.

usage: purposes.py NIX_INSTANTIATE CLI_NIX [ARGUMENT]...

This wrapper reads files and arguments, and prints the answers as text or JSON.
nix/cli.nix does everything else, except that nix/definitions.nix looks into a
NixOS configuration for --flake.
"""
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile

USAGE = """\
usage: purposes (PATH | [--props PATH]... [--source NAME FILE]...)
                [--candidate CALL]... [--have REQUIREMENT]... [--facts JSON]
       purposes why HOST OPTION SOURCES [--user USER] [--flake FLAKE] [--facts JSON] [--json]
       purposes why (CALL | REQUIREMENT) SOURCES [--facts JSON] [--json]
       purposes remove CALL SOURCES [--facts JSON] [--json]
Selections come from select blocks in the DSL.
SOURCES is PATH, or any number of --props and --source.
why                name the rules and selected calls that need something
remove             show what the selection loses without one of its calls
--props PATH       read a file, or all .dsl files below a directory
--source NAME FILE read FILE as the source NAME
--facts JSON       add a nested object of input facts
--candidate CALL   include a call in the analysis without selecting it
--have REQUIREMENT suppose that a concrete setting holds
--user USER        look up OPTION in the home of USER on HOST
--flake FLAKE      evaluate HOST in FLAKE, and name the unsafe blocks and other modules that define OPTION
--json             write JSON instead of text"""

# Nix sorts attribute names. The output puts them in reading order.
ORDER = {name: index for index, name in enumerate((
    "sources", "roots", "candidates", "forward", "satisfied", "closure", "interior", "conflicts", "nodes",
    "kind", "host", "target", "requirement", "active", "removed", "kept", "root", "chain",
    "call", "location", "calls", "direct", "transitive", "reached", "covered",
    "name", "file", "line", "column", "scope", "op", "option", "args", "value", "values", "missing", "code", "ref",
    "settings", "unsafe", "external", "declaredBy", "requiredBy", "by",
))}


class Failure(Exception):
    """A diagnostic for standard error."""


@dataclass
class Arguments:
    """The command line. Nix checks the steps in order and stops at the first
    error, so an error found here becomes a step as well."""
    paths: list = field(default_factory=list)
    named: list = field(default_factory=list)
    steps: list = field(default_factory=list)
    question: dict = field(default_factory=dict)
    flake: str = None
    json: bool = False

    def stop(self, message):
        self.steps.append({"error": message})
        return self

    @property
    def stopped(self):
        return bool(self.steps) and "error" in self.steps[-1]


def parse_arguments(arguments):
    parsed = Arguments()
    words, options = [], {}
    command, leading = None, 0
    seen_facts = False
    rest = list(arguments)

    while rest:
        flag = rest.pop(0)
        if flag == "--props" and rest:
            parsed.paths.append(rest.pop(0))
        elif flag == "--source" and len(rest) >= 2:
            parsed.named.append((rest.pop(0), rest.pop(0)))
        elif flag in ("--candidate", "--have") and rest:
            parsed.steps.append({flag[2:]: rest.pop(0)})
        elif flag == "--facts" and rest:
            if seen_facts:
                return parsed.stop("--facts: given twice")
            seen_facts = True
            try:
                parsed.steps.append({"facts": parse_facts(rest.pop(0))})
            except ValueError:
                return parsed.stop("--facts: expected a JSON object of facts")
        elif flag == "--json":
            parsed.json = True
        elif flag in ("--user", "--flake") and rest and flag[2:] not in options:
            options[flag[2:]] = rest.pop(0)
        elif flag.startswith("--"):
            return parsed.stop(USAGE)
        elif command is None and flag in ("why", "remove"):
            command, leading = flag, len(words)
        elif command is None and words:
            return parsed.stop(USAGE)
        else:
            words.append(flag)

    sources = bool(parsed.paths or parsed.named)
    if command is None:
        if sources == bool(words) or options or parsed.json:
            return parsed.stop(USAGE)
        parsed.paths += words
        return parsed
    if any("facts" not in step for step in parsed.steps) or (sources and leading):
        return parsed.stop(USAGE)
    if leading:
        parsed.paths.append(words.pop(0))
    elif not sources and len(words) > 1:
        # A host and an option without a path look like a target with its path.
        if command == "why" and len(words) == 2 and not re.search(r"[(=]| has | in ", words[0]):
            return parsed.stop(f"why: no sources. Add PATH after {words[1]}, or use --props PATH.\n{USAGE}")
        parsed.paths.append(words.pop())

    if not parsed.paths and not parsed.named:
        return parsed.stop(USAGE)
    if command == "why" and len(words) == 2:
        parsed.flake = options.pop("flake", None)
        parsed.question = {"why": {"host": words[0], "option": words[1], **options}}
    elif len(words) != 1 or options:
        return parsed.stop(USAGE)
    else:
        parsed.question = {"why": {"target": words[0]}} if command == "why" else {"remove": words[0]}
    return parsed


def parse_facts(text):
    """Parse JSON without the forms that no DSL value can hold."""
    def unique(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError("duplicate key")
        return result

    def integer(digits):
        value = int(digits)
        if not -(2**63) <= value < 2**63:
            raise ValueError("integer out of range")
        return value

    def refuse(literal):
        raise ValueError(literal)

    facts = json.loads(
        text, object_pairs_hook=unique, parse_int=integer, parse_float=refuse, parse_constant=refuse,
    )

    def check(value):
        if value is None:
            raise ValueError("null")
        if isinstance(value, str):
            value.encode("utf-8")  # Refuses unpaired surrogates.
            if "\0" in value:
                raise ValueError("null character")
        elif isinstance(value, dict):
            for key, child in value.items():
                check(key)
                check(child)
        elif isinstance(value, list):
            for child in value:
                check(child)

    check(facts)
    return facts


def normalize(path):
    """Fold . and .. without reading the file system, as Nix does for paths."""
    absolute = path.startswith("/")
    kept = []
    for segment in path.split("/"):
        if segment in ("", "."):
            continue
        if segment == ".." and kept and kept[-1] != "..":
            kept.pop()
        elif segment != ".." or not absolute:
            kept.append(segment)
    return ("/" if absolute else "") + "/".join(kept)


def mode_of(path):
    try:
        return os.lstat(path or ".").st_mode
    except (FileNotFoundError, NotADirectoryError):
        return None
    except OSError as error:
        raise Failure(f"{path}: {error.strerror}") from error


def collect(path, given=True):
    """The sources under a path. A given file counts whatever its name."""
    mode = mode_of(path)
    if mode is None:
        if given:
            raise Failure(f"{path}: no such file or directory")
        return
    source = given or path.endswith(".dsl")
    if stat.S_ISLNK(mode):
        if source:
            raise Failure(f"{path}: is a symbolic link; give the file or directory it points to instead")
    elif stat.S_ISDIR(mode):
        try:
            names = sorted(os.listdir(path or "."))
        except OSError as error:
            raise Failure(f"{path}: {error.strerror}") from error
        for name in names:
            if not name.startswith("."):
                yield from collect(os.path.join(path, name), given=False)
    elif source:
        yield path


def read(name, file):
    try:
        text = Path(file or ".").read_bytes().decode("utf-8")
    except OSError as error:
        raise Failure(f"{file}: {error.strerror}") from error
    except UnicodeDecodeError as error:
        raise Failure(f"{file}: not valid UTF-8 at byte {error.start}") from error
    if "\0" in text:
        raise Failure(f"{file}: contains a null character")
    return {"name": name, "text": text}


def load(paths, named):
    files = sorted({file for path in paths for file in collect(normalize(path))})
    return [read(file, file) for file in files] + [read(name, file) for name, file in named]


def evaluate(nix, program, request):
    """Evaluate nix/cli.nix without a store and without the user's settings."""
    try:
        data = json.dumps(request, ensure_ascii=False).encode("utf-8")
    except UnicodeEncodeError as error:
        raise Failure("an argument is not valid UTF-8") from error
    with tempfile.TemporaryDirectory() as directory:
        file = Path(directory).resolve() / "request.json"
        file.write_bytes(data)
        environment = {
            **{key: value for key, value in os.environ.items() if not key.startswith("NIX_")},
            "NIX_CONF_DIR": directory,
            "NIX_USER_CONF_FILES": "",
        }
        result = subprocess.run(
            [nix, "--eval", "--strict", "--json", "--store", "dummy://", program, "--argstr", "request", str(file)],
            env=environment, capture_output=True, check=False,
        )
    if result.returncode != 0:
        raise Failure(result.stderr.decode("utf-8", "replace").rstrip("\n"))
    answer = json.loads(result.stdout)
    if "error" in answer:
        raise Failure(answer["error"])
    return answer["value"]


def definitions(nix, program, flake, host, path):
    """The files that define an option of a configuration in a flake, each with the files that import it."""
    command = Path(nix).with_name("nix")
    # JSON text has no control characters, so its quoted form is a Nix string once $ is escaped.
    arguments = json.dumps(json.dumps({"host": host, "option": path}), ensure_ascii=False).replace("$", r"\$")
    function = Path(program).with_name("definitions.nix").read_text(encoding="utf-8")
    result = subprocess.run(
        [
            command if command.exists() else "nix", "eval", "--extra-experimental-features", "nix-command flakes",
            "--no-write-lock-file", "--json", f"{flake}#nixosConfigurations",
            "--apply", f"({function}) (builtins.fromJSON {arguments})",
        ],
        capture_output=True, check=False,
    )
    if result.returncode != 0:
        raise Failure(result.stderr.decode("utf-8", "replace").rstrip("\n"))
    return json.loads(result.stdout)


def attribute(answer, found):
    """Assign the files that define an option to unsafe blocks, or else to modules outside the DSL."""
    def below_store(file):
        return re.sub(r"^/nix/store/[^/]+/", "", file)

    # The flake holds a copy of each DSL file, so the paths agree below its root.
    def among(files, place):
        full = os.path.abspath(show_place(place))
        return any(full.endswith("/" + below_store(file).lstrip("/")) for file in files)

    rules = [node["location"] for setting in answer["settings"] for node in setting["declaredBy"]]
    unsafe, external = [], set()
    for definition in found:
        files = [definition["file"], *definition["importers"]]
        blocks = [block for block in answer["hostUnsafe"] if among(files, block)]
        unsafe += blocks
        if not blocks and not any(among(files[:1], rule) for rule in rules):
            external.add(below_store(definition["file"]))
    answer["unsafe"] = [block for block in answer["hostUnsafe"] if block in unsafe]
    answer["external"] = sorted(external)


def ordered(value):
    if isinstance(value, dict):
        return {key: ordered(value[key]) for key in sorted(value, key=ORDER.__getitem__)}
    if isinstance(value, list):
        return [ordered(item) for item in value]
    return value


NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_-]*")


def show(value):
    """A value as the DSL spells it."""
    if isinstance(value, dict):
        return value["ref"]
    if isinstance(value, list):
        return f"[{', '.join(map(show, value))}]"
    return json.dumps(value, ensure_ascii=False)


def show_arguments(values):
    """Arguments, which are mostly names, without the quotes that those do not need."""
    def argument(value):
        bare = isinstance(value, str) and NAME.fullmatch(value) and value not in ("true", "false")
        return value if bare else show(value)

    return f"({', '.join(map(argument, values))})"


def show_call(call):
    return call["name"] + show_arguments(call["args"])


def show_setting(setting):
    relation = "=" if setting["op"] == "set" else "has"
    return f"{setting['option']}{show_arguments(setting['args'])} {relation} {show(setting['value'])}"


def show_place(place):
    return f"{place['file']}:{place['line']}:{place['column']}"


def show_block(block):
    return f"{block['scope']}.unsafe{show_arguments(block['args'])} at {show_place(block)}"


def show_node(node):
    return f"{show_call(node['call'])} at {show_place(node['location'])}"


def show_reason(entry):
    """The lines below an entry that say who needs it."""
    yield from (f"  declared by {show_node(node)}" for node in entry.get("declaredBy", []))
    if entry["requiredBy"]:
        yield "  required by:"
        yield from (f"    {' -> '.join(map(show_call, reason['chain']))}" for reason in entry["requiredBy"])


def show_why(answer):
    if answer["kind"] == "call":
        yield show_node(answer)
        if not answer["reached"]:
            covers = "but the selection covers" if answer["covered"] else "and the selection does not cover"
            yield f"  no selected call reaches it, {covers} its requirements"
        yield from show_reason(answer)
    elif answer["kind"] == "requirement":
        yield show_setting(answer["requirement"])
        if not answer["active"]:
            yield "  not required by the selection"
        yield from show_reason(answer)
    else:
        yield f"{answer['host']}: {answer['option']}"
        for setting in answer["settings"]:
            yield from ("", show_setting(setting), *show_reason(setting))
        for block in answer.get("unsafe", []):
            yield from ("", show_block(block), *show_reason(block))
        if answer.get("external"):
            yield from ("", "outside purposes DSL:", *(f"  {file}" for file in answer["external"]))
        if "unsafe" not in answer and not answer["settings"]:
            yield "  no rule declares this option"
            if answer["hostUnsafe"]:
                yield f"  Unsafe blocks on {answer['host']} may define it. Add --flake FLAKE to look inside them."
        elif not any(answer.get(part) for part in ("settings", "unsafe", "external")):
            yield "  nothing defines this option"


def show_remove(answer):
    yield f"remove {show_call(answer['target'])}"
    if not any(answer["removed"].values()):
        yield from ("", "nothing removed")
    for part in ("removed", "kept"):
        for name, title, line in (
            ("calls", "calls", show_node),
            ("settings", "settings", show_setting),
            ("unsafe", "unsafe blocks", show_block),
        ):
            entries = answer[part][name]
            if entries:
                yield from ("", f"{part} {title}:")
            for entry in entries:
                yield f"  {line(entry)}"
                yield from (f"    <- {show_call(root)}" for root in entry.get("by", []))


def main(nix, program, *arguments):
    if arguments == ("--help",):
        return USAGE
    parsed = parse_arguments(arguments)
    sources = []
    if not parsed.stopped:
        try:
            sources = load(parsed.paths, parsed.named)
        except Failure as failure:
            parsed.stop(str(failure))
    answer = evaluate(nix, program, {"sources": sources, "arguments": parsed.steps, **parsed.question})
    if parsed.flake is not None:
        attribute(answer, definitions(nix, program, parsed.flake, answer["host"], answer["path"]))
    if parsed.question and not parsed.json:
        return "\n".join((show_remove if "remove" in parsed.question else show_why)(answer))
    for internal in ("hostUnsafe", "path"):
        answer.pop(internal, None)
    return json.dumps(ordered(answer), ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    try:
        output = main(*sys.argv[1:])
    except Failure as error:
        sys.stderr.buffer.write(f"{error}\n".encode("utf-8", "replace"))
        sys.exit(1)
    sys.stdout.buffer.write(f"{output}\n".encode("utf-8"))
