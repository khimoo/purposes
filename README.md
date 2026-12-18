# Purposes

`purposes` compiles purpose declarations into a finite relation between concrete calls and their requirements.

The [mathematical specification](spec/semantics.md) defines requirements, conflicts and the Galois connection. Run `nix flake check` to run the library tests, the CLI tests, the [shared cases](spec/cases.json), and the Nix backend tests.

## Build and run

```sh
cabal build all
cabal test
cabal run purposes -- examples/purposes.dsl 'development("Iosevka")' \
  --candidate sync --have 'services.ssh.enable = true'
cabal run purposes -- --props test/props --props test/extra.dsl extra audio
cabal exec -- runghc -package=purposes examples/Library.hs
```

The CLI reads its sources from repeatable `--props PATH` options. `PATH` is a DSL file or a directory, as described in [Split rules across files](#split-rules-across-files). `--source NAME FILE` reads `FILE` as the source named `NAME`, so the report and its unsafe files use `NAME` as the path. Without `--props` or `--source`, the first argument is the `PATH`.

The other arguments are repeatable roots, `--candidate CALL`, and `--have FACT`. Supply at least one root or candidate. The CLI writes a JSON report with the sources, the forward requirements, satisfied calls, closure, interior, assignment conflicts, and grounded nodes. Each node reports the location of its rule as `file`, `line` and `column`, its direct calls, its direct requirements, and its transitive requirements. Assumptions and unsafe files have separate lists alongside facts.

## Declare purposes

Use `name(parameters) <= { clauses }` to define a rule. You can omit empty parentheses. Separate clauses with commas and use whitespace between tokens. A clause can call another rule, assign a value with `path = value`, require a member with `path has value` or `value in path`, assert `assume(value)`, or name a manual module with `unsafe("file.nix")`. Values include strings, integers with an optional minus sign, booleans, symbolic `pkgs.*` references, finite lists, and rule parameters. Write a list as `[value, ...]`. A list can hold any value, including parameters, `[]`, and other lists, as in `fonts.monospace = [font, "Noto Sans Mono"]`. Lists have no operations. See [purposes.dsl](examples/purposes.dsl) for a complete example.

`path = [a, b]` requires exactly that list: order and multiplicity matter. Membership requirements accumulate in a set and look only at top-level elements. An exact list satisfies a membership of each element it contains, so `p = [1, 2]` satisfies `p has 2`, and reports omit a membership that the list at the same path already contains. Assignments to the same path form a conflict when they require distinct values. An assignment also conflicts with a membership whose value it does not contain, including a scalar assignment. In the JSON report such a conflict lists those values under `missing`. To satisfy a purpose that requires an assumption or an unsafe file, supply it explicitly in `--have` or in the typed query's requirements.

## Split rules across files

The rules of all sources form one namespace. A rule can call a rule in any other file. There is no import syntax, and directories carry no meaning, except that each unsafe file lies beside the DSL file that names it.

A path given as a source is read whatever its name. A directory contributes every `.dsl` file below it, at any depth. The loaders skip entries whose names start with `.` and follow no symbolic link. A link given as a path, or a link whose name ends in `.dsl`, stops loading. Other links in a directory are ignored, including links to directories.

The loaders sort the sources by normalized path, and a file listed twice counts once. The order of the paths does not change the result. Every source must parse and validate, but a rule that no selected call reaches adds no requirement.

Two definitions of one name are an error. The error names each definition as `file:line:column`. Syntax errors and other rule errors also name their location.

## Mark manual modules

`unsafe("bluetooth.nix")` marks a requirement that a manually written module fulfills. The module is the file `bluetooth.nix` in the directory of the DSL file whose rule names it. The compiler never reads that file. It reports the file under `unsafe`, so the report lists every file whose correctness you must check yourself.

```text
bluetooth <= {
  hardware.bluetooth.enable = true,
  unsafe("bluetooth.nix")
}
```

The argument must be a string literal file name that ends in `.nix`. It cannot be a parameter or contain a directory. It starts with an ASCII letter, digit or `_` and contains only ASCII letters, digits, `.`, `_` and `-`. Rules cannot be named `unsafe`.

The report spells each unsafe file as the directory of its DSL file, a slash, and the name. The directory comes from the path you gave, so `--props props` gives `props/net/bluetooth.nix`, and `--props /etc/props` gives `/etc/props/net/bluetooth.nix`. A source path without a directory, such as `purposes.dsl`, gives the bare name `bluetooth.nix`. Text given to the library's `parse` also gives bare names.

Files with the same name in two directories are two files. A file that several rules or several DSL files in one directory name appears once. Unsafe files never conflict.

To supply an unsafe file as evidence, name it as the report spells it, for example `--have 'unsafe("props/net/bluetooth.nix")'`. An unsafe file and an assumption with the same text are distinct: `--have 'assume("bluetooth.nix")'` does not satisfy `unsafe("bluetooth.nix")`, and the reverse also fails.

## Use the library

```haskell
parse       :: Text -> Either ParseError Parsed
parseSource :: FilePath -> Text -> Either ParseError Parsed
validate    :: Parsed -> Either ValidationError Validated
instantiate :: Validated -> Query -> Either Error Grounded
relation    :: Grounded -> Connection Purposes Requirements
```

`parseSource` parses the text of the source at a path. Its rules carry locations in that source, and its unsafe files lie in the directory of that path. Combine the results of several sources with `(<>)` before `validate`. `ruleLocations` lists every definition with its `Location`, in declaration order. `ruleLocation` finds the location of a validated rule. `renderLocation` formats a location as `file:line:column`. `ruleNames` lists the rules a parsed source declares, in declaration order.

Use `parseName` and `parsePath` to construct names and paths. Build ground calls with `Call` and values such as `Number` or `Package`. Use `requirement` to build requirements from `Assign`, `Member`, `Assume`, or `Unsafe`. `Unsafe` takes an `UnsafeFile` from `parseUnsafeFile "props/net/bluetooth.nix"`, which accepts the spelling of a report. `unsafeFileText` returns that spelling, `unsafeFileDirectory` the directory, and `unsafeFileName` the name. Combine requirements with `(<>)` and use `mempty` for an empty set. `parseCall` and `parseFact` accept ground DSL expressions. [Library.hs](examples/Library.hs) runs the pipeline with a typed query.

Instantiating a query checks each root and candidate, then expands their dependencies. `groundedNodes` provides the resulting graph.

- `lower connection (rootPurposes grounded)` collects the roots' requirements.
- `upper connection (queryHave query)` finds calls whose requirements are all present.
- `closure` finds all calls satisfied by a selection's requirements. `interior` collects the requirements of all calls satisfied by a given set of requirements.

Use `selectPurposes` to check a custom set of calls against the grounded graph. `lower` raises `PurposeOutsideUniverse` if the selection contains a call outside that relation's graph. Use `purposeCalls`, `requirementFacts`, `requirementAssumptions`, `requirementUnsafe`, and `conflicts` to read results. Apply `requirementUnsafe` to `nodeFacts` for the files a call names directly and to `nodeLeaves` for the files it needs transitively. `conflictDetails` also gives each conflict's missing members.

The `Purposes.Project` module loads many sources into one namespace.

```haskell
collectSources :: [FilePath] -> IO (Either LoadError [FilePath])
readSource     :: FilePath -> FilePath -> IO (Either LoadError Source)
readSources    :: [FilePath] -> IO (Either LoadError [Source])
loadProject    :: [Source] -> Either ProjectError Project
```

`collectSources` applies the rules in [Split rules across files](#split-rules-across-files). `readSource name file` reads `file` as UTF-8 into a `Source` named `name`, for text that lies elsewhere, such as a copy in the Nix store. `readSources` reads each collected path under its own name. `loadProject` parses and validates the sources as one namespace, independent of their order. Read the result with `projectSources`, `projectParsed`, and `projectRules`. Each `ProjectError` shows as one line per location.

The `Galois` module also exposes the generic finite relation operations.

## Use a Nix module

Add `inputs.purposes.url = "github:khimoo/purposes";` to your flake. The compiler and Nix backend ship together. This repository defines the DSL, its semantics and the compiler report format.

Put DSL files, and the manual modules that they name, in a directory such as `props`.

```text
flake.nix
hosts/desktop/default.nix
props/
  network/access.dsl
  audio/audio.dsl
  audio/audio.nix
```

For example, `props/network/access.dsl` holds this rule.

```text
access(port) <= {
  services.openssh.enable = true,
  networking.firewall.allowedTCPPorts has port
}
```

Use the package set for the machine running the compiler. Add the resulting module to the target system.

```nix
let
  plan = inputs.purposes.lib.compile {
    inherit pkgs;
    props = [ ../../props ];
    purposes = [ "access(22)" "audio" ];
  };
in {
  imports = [ plan.module ];
}
```

`props` lists paths, as for `--props`. A single path also works. Each entry must be a Nix path, not a string. `purposes` lists the calls to select, in DSL syntax.

Pass `pkgs` from the flake's outputs scope. Reading the report uses import from derivation during evaluation. A conflict among the selected calls stops evaluation, and the message names each contributing rule's location. The module resolves package references with the target package set and checks the merged option values through assertions. Inspect `plan.assumptions` separately. The module cannot verify an external assumption.

Each unsafe file is the file beside the DSL file that names it. `plan.unsafe` lists the paths of the selected modules, and `plan.module` imports each of them once, from its original path. Relative imports inside a module work as in any other Nix file. Evaluation stops if a selected module does not exist or is not a regular file, such as a symbolic link. In a flake, Git must track the file. `plan.report` holds the compiler report, including the location of every selected rule.

The compiler receives a store copy of each DSL file on its own, named by the file's original path. The report therefore depends on the DSL files only, and the compiler never sees the rest of the directory.

### Compile a single file

The `src` form compiles one file. `roots` lists the calls to select. By default, unsafe files lie beside `src`. To place them elsewhere, pass `unsafe` as an attribute set or a function that maps each file name to a module.

```nix
plan = inputs.purposes.lib.compile {
  inherit pkgs;
  src = ./purposes.dsl;
  roots = [ "bluetooth" ];
  unsafe = name: ./unsafe + "/${name}";
  # or: unsafe = { "bluetooth.nix" = ./unsafe/bluetooth.nix; };
};
```

With `unsafe`, `plan.unsafe` lists the selected file names. Evaluation stops if a selected name has no module, the function returns `null`, or the module is a path that does not exist. Use paths rather than inline modules so that the module system also imports a file only once when several plans name it. The `unsafe` argument works only with `src`, because a name alone does not say which directory it comes from.

### Know what you trust

A DSL file is data. The compiler parses it and runs nothing in it. A rule can name only a file beside its own DSL file: the name grammar allows no directory, and the loaders follow no symbolic link.

An unsafe module is trusted code with the full power of the module system. The compiler detects no conflicts inside it. The assertions still check each declared fact on the final merged value, so a `lib.mkForce` that changes a declared setting fails them. They do not stop a module that redefines `assertions` or acts outside option values. Review every file in `plan.unsafe`.

### Build a custom planner

`lib.sources props` lists the DSL files of `props` by the rules above. `lib.sourceArguments files` gives the matching `--source` arguments for the CLI, or for your own program built on `readSource`. A report spells each unsafe file from the original path of its DSL file, so `dirOf` of the spelling names the directory of that DSL file and `baseNameOf` names the module.

`Purposes.JSON.jsonFacts` encodes the same facts as the CLI's `forward.facts`, `jsonUnsafe` encodes `forward.unsafe`, and `jsonLocation` encodes a node's `location`. Import the unsafe modules yourself. Split each dotted path into option segments before passing the facts to `lib.moduleFor`. Each fact carries an `op` of `set` or `member`, a `path`, and a `value`. Keep package references symbolic as `{"ref":"pkgs.git"}`. Pass one group of facts per module evaluation scope.
