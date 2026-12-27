"""Command line for the Nix implementation of Purposes.

usage: purposes.py NIX_INSTANTIATE CLI_NIX [ARGUMENT]...

This wrapper reads files and arguments. nix/cli.nix does everything else.
"""
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

USAGE = """\
usage: purposes (PATH | [--props PATH]... [--source NAME FILE]...)
                [--candidate CALL]... [--have REQUIREMENT]... [--facts JSON]
Selections come from select blocks in the DSL.
--props PATH       read a file, or all .dsl files below a directory
--source NAME FILE read FILE as the source NAME
--facts JSON       add a nested object of input facts
--candidate CALL   include a call in the analysis without selecting it
--have REQUIREMENT suppose that a concrete setting holds"""

# Nix sorts attribute names. The report puts them in reading order.
ORDER = {name: index for index, name in enumerate((
    "sources", "roots", "candidates", "forward", "satisfied", "closure", "interior", "conflicts", "nodes",
    "call", "location", "calls", "direct", "transitive", "settings", "unsafe",
    "name", "file", "line", "column", "scope", "op", "option", "args", "value", "values", "missing", "code", "ref",
))}


class Failure(Exception):
    """A diagnostic for standard error."""


def parse_arguments(arguments):
    """Return the paths, the named files and the steps that Nix has to check.

    Nix checks the steps in order and stops at the first error, so an error
    found here becomes a step as well.
    """
    paths, named, steps = [], [], []
    given = None
    seen_facts = False
    rest = list(arguments)

    def stop(message):
        return paths, named, [*steps, {"error": message}]

    while rest:
        flag = rest.pop(0)
        if flag == "--props" and rest:
            paths.append(rest.pop(0))
        elif flag == "--source" and len(rest) >= 2:
            named.append((rest.pop(0), rest.pop(0)))
        elif flag in ("--candidate", "--have") and rest:
            steps.append({flag[2:]: rest.pop(0)})
        elif flag == "--facts" and rest:
            if seen_facts:
                return stop("--facts: given twice")
            seen_facts = True
            try:
                steps.append({"facts": parse_facts(rest.pop(0))})
            except ValueError:
                return stop("--facts: expected a JSON object of facts")
        elif flag.startswith("--") or given is not None:
            return stop(USAGE)
        else:
            given = flag
    if (given is None) == (not paths and not named):
        return stop(USAGE)
    return ([given] if given is not None else paths), named, steps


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


def ordered(value):
    if isinstance(value, dict):
        return {key: ordered(value[key]) for key in sorted(value, key=ORDER.__getitem__)}
    if isinstance(value, list):
        return [ordered(item) for item in value]
    return value


def main(nix, program, *arguments):
    if arguments == ("--help",):
        return USAGE
    paths, named, steps = parse_arguments(arguments)
    sources = []
    if not steps or "error" not in steps[-1]:
        try:
            sources = load(paths, named)
        except Failure as failure:
            steps.append({"error": str(failure)})
    report = evaluate(nix, program, {"sources": sources, "arguments": steps})
    return json.dumps(ordered(report), ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    try:
        output = main(*sys.argv[1:])
    except Failure as error:
        sys.stderr.buffer.write(f"{error}\n".encode("utf-8", "replace"))
        sys.exit(1)
    sys.stdout.buffer.write(f"{output}\n".encode("utf-8"))
