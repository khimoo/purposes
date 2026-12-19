# Purposes

Which settings can you remove when a machine stops serving a purpose?
With Purposes, you select what the machine is for and write down sufficient
conditions for each choice. The compiler follows those rules and produces a
NixOS module. When you remove a purpose, it computes the requirements again
from the remaining choices.

## Try it with your NixOS configuration

If you already have a flake, keep its lock file and modules. Add
`inputs.purposes.url = "github:khimoo/purposes";` and
`inputs.purposes.inputs.nixpkgs.follows = "nixpkgs";` to your inputs.
Include `purposes` in your outputs arguments. Add this entry to the
`modules` list of your existing `nixosSystem`, using the package set of
the machine running the compiler. For example, set
`pkgs = nixpkgs.legacyPackages.x86_64-linux;` in the outputs scope when
compiling on x86-64 Linux.

```nix
(purposes.lib.module pkgs {
  from = ./props;
  select = [ ];
})
```

If you only have `configuration.nix`, enable the Nix CLI and flakes, then
start in a new directory outside your live configuration.

```sh
nix flake new -t github:khimoo/purposes ./purposes-trial
cd purposes-trial
```

The [template](templates/nixos/flake.nix) supplies a flake and
[one example](templates/nixos/props/example.dsl). Copy your existing
`configuration.nix`, hardware file and relative imports into the trial
directory, preserving their layout. Keep secrets out of the flake because
Nix copies its sources into the store. Match the template's architecture
and nixpkgs release to your system. Keep your existing `system.stateVersion`.
A different nixpkgs revision can change packages even with no purposes selected.

The template calls the configuration `local`. Evaluate it before selecting
anything. These commands leave the running system untouched.

```sh
nix eval --raw .#nixosConfigurations.local.config.system.path.drvPath
nix build --no-link .#purposes
```

With `select = [ ];`, Purposes contributes no definitions. It skips DSL
discovery and validation, compiler builds and import from derivation (IFD).
The second command optionally builds the compiler ahead of time. The first
build may fetch GHC and its dependencies. A nonempty selection still needs
IFD to read the compiler's report. Nix reuses the compiler across DSL edits.

Change the selection to `select = [ "example" ];` in the trial flake. The
example requests GNU Hello. Check the resulting packages and evaluate the
system with its assertions.

```sh
nix eval .#nixosConfigurations.local.config.environment.systemPackages \
  --apply 'ps: builtins.any (p: p.pname or "" == "hello") ps'
nix eval --raw .#nixosConfigurations.local.config.system.build.toplevel.drvPath
```

Clear the selection and repeat the first `system.path` evaluation to compare
with your starting point. In a Git flake, add new DSL and module files to
the index before evaluating.

## Two reasons to install Git

Suppose a workstation is used for both development and code review. Save
these rules in `props/work.dsl`.

```text
development <= { version_control, pkgs.neovim in environment.systemPackages }
review <= { version_control, pkgs.delta in environment.systemPackages }
version_control <= { pkgs.git in environment.systemPackages }
editing <= { pkgs.neovim in environment.systemPackages }
```

Read the first rule from right to left. For this workstation, version control
and Neovim together suffice for development. You decide whether that is a
useful definition. To configure the machine, start on the left and follow
the rule to find what to request.

In your flake, use the compiler machine's `pkgs` and include the result in
the target's NixOS modules.

```nix
(inputs.purposes.lib.module pkgs {
  from = ./props;
  select = [ "development" "review" ];
})
```

| Selected purposes | Packages requested by these rules |
| --- | --- |
| Development and review | Git, Neovim, delta |
| Review only | Git, delta |
| Development only | Git, Neovim |

To turn the workstation into a review machine, remove `"development"` from
the selection. Git stays because review still needs it. You never have to
maintain a separate condition like `development || review` beside Git.
The plan stops requesting Neovim. Another module may still install it.

## Why the same rules answer two questions

For a concrete call `c`, let `r(c)` collect its direct requirements and
those of every call it makes. Combine requirements with a **join** `⊔`.
The join keeps both sets of demands and drops redundant ones. For example,
a required list `[22, 443]` already guarantees membership of `22`. Knowing
both members would still leave their order and any extra ports open.

The join is associative, commutative and idempotent. Grouping rules, changing
their order or reaching Git twice gives the same requirements. Contradictions
survive the join. If two purposes demand different exact lists for the same
option, compilation for Nix fails and identifies the conflicting sources.

Write `R ≤ T` when `T` covers every demand in `R`, or equivalently
`R ⊔ T = T`. Fix the finite set of calls reached from the roots and any
candidates. Within that set, the compiler can answer both questions.

- **What do the selected calls require?** `F(S) = ⨆ { r(c) | c ∈ S }` combines the demands of the calls in `S`.
- **Which calls do given requirements cover?** `G(T) = { c | r(c) ≤ T }` finds every call whose demands are covered by `T`.

Together they form a **Galois connection**.

```text
F(S) ≤ T   ⇔   S ⊆ G(T)
```

The combined demands fit within `T` exactly when each selected call's demands
fit within it. So `F(S)` is the least requirement covering the selection
under your rules. This says nothing about the smallest possible OS installation.

Try asking about `editing` without selecting it.

```sh
purposes --props props development review --candidate editing
```

Neither root calls `editing`. Yet the report's `closure`, which computes
`G(F(S))`, includes it because development already requests Neovim. Adding
`editing` to the selection would change no requirement. With only `review`
selected, that implication disappears. The separate `satisfied` field
lists the calls covered by what you supply with `--have`. The compiler never
probes the running host.

## Who checks what

You choose the roots and define what suffices for each one. The compiler
checks the rule graph, combines the symbolic requirements and reports
conflicts. NixOS resolves packages and merges definitions from all modules.
Purposes derives assertions from the same requirements and checks them
against the merged option values. If another module forces the package
list to exclude Git, the membership assertion fails. You can rely on that
check without copying each host's expected package list into a test.

A change to the rule itself also changes the assertion. Review the rule
diff to catch a requirement removed by mistake. Options outside the plan
can change through NixOS defaults, other modules or the effects of enabling
a service. Pinning inputs helps reproduce a configuration. Whether a service
works on a particular network still needs its own test.

Use `unsafe` for a handwritten module you trust. The compiler tracks which
calls need it and cannot prove what the module or a shell script does.

The language has no clause for a premise about the world, such as a connected
display. Selecting a purpose is your statement that the machine can serve it.
Neither the compiler nor the NixOS module checks that statement.

The same separation works across users. For example,
[flake_public](https://github.com/khimoo/flake_public/blob/7e2e72970b1a167af53bb0cc424b368d1012247f/lib/configurations.nix)
compiles a plan per user. It combines machine requirements for NixOS and
keeps each user's Home Manager requirements separate. The prefixes
`nixos.` and `home.` are conventions of that repository. The DSL only needs
to know how to combine requirements within a plan.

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

The other arguments are repeatable roots, `--candidate CALL`, and `--have FACT`. Supply at least one root or candidate. The CLI writes a JSON report with the sources, the forward requirements, satisfied calls, closure, interior, assignment conflicts, and grounded nodes. Each node reports the location of its rule as `file`, `line` and `column`, its direct calls, its direct requirements, and its transitive requirements. Each set of requirements is an object with two lists, `facts` and `unsafe`.

## Declare purposes

Use `name(parameters) <= { clauses }` to define a rule. You can omit empty parentheses. Separate clauses with commas and use whitespace between tokens. A clause can call another rule, assign a value with `path = value`, require a member with `path has value` or `value in path`, or name a manual module with `unsafe("file.nix")`. Values include strings, integers with an optional minus sign, booleans, symbolic `pkgs.*` references, finite lists, and rule parameters. Write a list as `[value, ...]`. A list can hold any value, including parameters, `[]`, and other lists, as in `fonts.monospace = [font, "Noto Sans Mono"]`. Lists have no operations. See [purposes.dsl](examples/purposes.dsl) for a complete example.

`path = [a, b]` requires exactly that list: order and multiplicity matter. Membership requirements accumulate in a set and look only at top-level elements. An exact list satisfies a membership of each element it contains, so `p = [1, 2]` satisfies `p has 2`, and reports omit a membership that the list at the same path already contains. Assignments to the same path form a conflict when they require distinct values. An assignment also conflicts with a membership whose value it does not contain, including a scalar assignment. In the JSON report such a conflict lists those values under `missing`. To satisfy a purpose that requires an unsafe file, supply the file explicitly in `--have` or in the typed query's requirements.

## Split rules across files

The rules of all sources form one namespace. A rule can call a rule in any other file. There is no import syntax, and directories carry no meaning, except that each unsafe file lies beside the DSL file that names it.

A path given as a source is read whatever its name. A directory contributes every `.dsl` file below it, at any depth. The loaders skip entries whose names start with `.` and follow no symbolic link. A link given as a path, or a link whose name ends in `.dsl`, stops loading. Other links in a directory are ignored, including links to directories.

The loaders sort the sources by normalized path, and a file listed twice counts once. The order of the paths does not change the result. Every source must parse and validate, but a rule that no selected call reaches adds no requirement.

Two definitions of one name are an error. The error names each definition as `file:line:column`. Syntax errors and other rule errors also name their location.

## Mark manual modules

`unsafe("bluetooth.nix")` marks a requirement that a manually written module fulfills. The module is the file `bluetooth.nix` in the directory of the DSL file whose rule names it. The compiler never reads that file. The report lists the entry file under `unsafe`. Review it and any code it imports.

```text
bluetooth <= {
  hardware.bluetooth.enable = true,
  unsafe("bluetooth.nix")
}
```

The argument must be a string literal file name that ends in `.nix`. It cannot be a parameter or contain a directory. It starts with an ASCII letter, digit or `_` and contains only ASCII letters, digits, `.`, `_` and `-`. Rules cannot be named `unsafe`.

The report spells each unsafe file as the directory of its DSL file, a slash, and the name. The directory comes from the path you gave, so `--props props` gives `props/net/bluetooth.nix`, and `--props /etc/props` gives `/etc/props/net/bluetooth.nix`. A source path without a directory, such as `purposes.dsl`, gives the bare name `bluetooth.nix`. Text given to the library's `parse` also gives bare names.

Files with the same name in two directories are two files. A file that several rules or several DSL files in one directory name appears once. Unsafe files never conflict.

To supply an unsafe file in a reverse query, name it as the report spells it, for example `--have 'unsafe("props/net/bluetooth.nix")'`. This affects only `satisfied` and `interior`. It does not check the file.

## Use the library

```haskell
parse       :: Text -> Either ParseError Parsed
parseSource :: FilePath -> Text -> Either ParseError Parsed
validate    :: Parsed -> Either ValidationError Validated
instantiate :: Validated -> Query -> Either Error Grounded
relation    :: Grounded -> Connection Purposes Requirements
```

`parseSource` parses the text of the source at a path. Its rules carry locations in that source, and its unsafe files lie in the directory of that path. Combine the results of several sources with `(<>)` before `validate`. `ruleLocations` lists every definition with its `Location`, in declaration order. `ruleLocation` finds the location of a validated rule. `renderLocation` formats a location as `file:line:column`. `ruleNames` lists the rules a parsed source declares, in declaration order.

Use `parseName` and `parsePath` to construct names and paths. Build ground calls with `Call` and values such as `Number` or `Package`. Use `requirement` to build requirements from `Assign`, `Member`, or `Unsafe`. `Unsafe` takes an `UnsafeFile` from `parseUnsafeFile "props/net/bluetooth.nix"`, which accepts the spelling of a report. `unsafeFileText` returns that spelling, `unsafeFileDirectory` the directory, and `unsafeFileName` the name. Combine requirements with `(<>)` and use `mempty` for an empty set. `parseCall` and `parseFact` accept ground DSL expressions. [Library.hs](examples/Library.hs) runs the pipeline with a typed query.

Instantiating a query checks each root and candidate, then expands their dependencies. `groundedNodes` provides the resulting graph.

- `lower connection (rootPurposes grounded)` collects the roots' requirements.
- `upper connection (queryHave query)` finds calls whose requirements are all present.
- `closure` finds all calls satisfied by a selection's requirements. `interior` collects the requirements of all calls satisfied by a given set of requirements.

Use `selectPurposes` to check a custom set of calls against the grounded graph. `lower` raises `PurposeOutsideUniverse` if the selection contains a call outside that relation's graph. Use `purposeCalls`, `requirementFacts`, `requirementUnsafe`, and `conflicts` to read results. Apply `requirementUnsafe` to `nodeFacts` for the files a call names directly and to `nodeLeaves` for the files it needs transitively. `conflictDetails` also gives each conflict's missing members.

The `Purposes.Project` module loads many sources into one namespace.

```haskell
collectSources :: [FilePath] -> IO (Either LoadError [FilePath])
readSource     :: FilePath -> FilePath -> IO (Either LoadError Source)
readSources    :: [FilePath] -> IO (Either LoadError [Source])
loadProject    :: [Source] -> Either ProjectError Project
```

`collectSources` applies the rules in [Split rules across files](#split-rules-across-files). `readSource name file` reads `file` as UTF-8 into a `Source` named `name`, for text that lies elsewhere, such as a copy in the Nix store. `readSources` reads each collected path under its own name. `loadProject` parses and validates the sources as one namespace, independent of their order. Read the result with `projectSources`, `projectParsed`, and `projectRules`. Each `ProjectError` shows as one line per location.

`Purposes.Manifest` reads the file that `lib.publicRequirements` produces. `parseManifest` returns its `Requirements` or a `ManifestError`. `unmet required available` lists the required facts that the available requirements do not imply.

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

Pass `pkgs` from the flake's outputs scope. Reading the report uses import from derivation during evaluation. A conflict among the selected calls stops evaluation, and the message names each contributing rule's location. The module resolves package references with the target package set and checks the merged option values through assertions. An empty `purposes` or `roots` list returns an empty report and module.

Each unsafe file is the file beside the DSL file that names it. `plan.unsafe` lists the paths of the selected modules, and `plan.module` imports each of them once, from its original path. Relative imports inside a module work as in any other Nix file. Evaluation stops if a selected module does not exist or is not a regular file, such as a symbolic link. In a flake, Git must track the file. `plan.report` holds the compiler report, including the location of every selected rule.

The compiler receives a store copy of each DSL file and its original path. The path appears in diagnostics. A new flake store path can cause a fresh report even if the DSL text stays the same.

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

### Check a home against the running system

A home that you manage apart from the system can depend on system settings. The system publishes some of its requirements in a file. Before the home activates, a check compares the home's requirements with that file. Each side compiles its own DSL files and selection. They can use different rule names, because the check compares only option paths and values.

The plan has two attributes for this.

- `plan.facts` lists the combined requirements of the selection. Each fact has an `op` of `set` or `member`, a `path` as a list of option segments, and a `value`. `lib.moduleFor` accepts the same form. The facts are those of `plan.report.forward.facts`, without repeats, ordered by the spelling of the calls that declare them.
- `plan.selected` lists the names of the selected rules and the rules they call, sorted and without arguments. Use it to look up a service. The check does not use it.

In the system configuration, apply the plan and publish the paths that a home may depend on.

```nix
let
  plan = inputs.purposes.lib.compile {
    inherit pkgs;
    props = [ ./props ];
    purposes = [ "foreign_binaries" ];
  };
in {
  imports = [ plan.module ];
  environment.etc."purposes/requirements.json".text = builtins.toJSON (
    inputs.purposes.lib.publicRequirements {
      inherit (plan) facts;
      paths = [ "programs.nix-ld.enable" ];
    }
  );
}
```

In the home configuration, select the facts that the system must supply and run the check before the activation script crosses Home Manager's write boundary. The check is a program that takes the path of the published file.

```nix
let
  check = inputs.purposes.lib.requirementsCheck {
    inherit pkgs;
    facts = [
      {
        op = "set";
        path = [ "programs" "nix-ld" "enable" ];
        value = true;
      }
    ];
  };
in {
  home.activation.systemRequirements = lib.hm.dag.entryBefore [ "writeBoundary" ] ''
    ${check} /run/current-system/etc/purposes/requirements.json
  '';
}
```

In practice, take `facts` from the home's own plan instead of writing them by hand. If your DSL marks system settings with a prefix such as `nixos.`, filter `plan.facts` by that prefix. Purposes gives prefixes no meaning. The published paths and the required paths must spell them the same way, and `lib.moduleFor` needs the paths without them.

Some versions of `home-manager switch` update the profile before they run the activation script. To catch a mismatch before the profile changes, build the check and pass it the file first.

```sh
check=$(nix build --no-link --print-out-paths .#requirements-check)
"$check" /run/current-system/etc/purposes/requirements.json
```

This assumes that your flake exposes the result of `requirementsCheck` as the package `requirements-check`.

The check succeeds only if the published requirements imply every required fact. A published list `[1, 2]` implies that `1` is a member. Two published members do not imply a list. `true` and `1` differ, and so do lists in another order. The check fails if the file is missing, malformed, contradictory or of an unknown version. It also fails on any fact it does not understand. Its messages name option paths but no values. With `facts = [ ]` the check succeeds without reading the file or building the checker.

**What gets published.** `paths` defaults to the empty list, and each entry must match a whole path. `"services"` does not publish `services.openssh.enable`. A listed path that no selected call requires adds nothing, so check the spelling. The file lies in the Nix store, where every local user can read it. Do not list a path whose value is private.

**What you trust.** The file states what the system's purposes required when it was built. Pass `publicRequirements` only facts that the same configuration also applies through `plan.module` or `lib.moduleFor`, because those add the assertions on the final values. The check does not probe the system. It cannot notice a stopped service, a setting changed by hand, or an unsafe module that removes the assertions.

**What it cannot see.**

- Only requirements of selected purposes count. An option that is on by default, or that another module sets, is missing from the file. Select a purpose that requires it.
- Values can be booleans, integers, strings and lists of these. Publishing or requiring a package reference, an attribute set or a string with a store path stops evaluation. `unsafe` modules are not facts, so the check never covers what they set. State the settings that a home depends on as facts beside the `unsafe` clause.
- The result holds when the check runs. `/run/current-system` is the active system generation, so activate the system before the home. The check does not run again when you later switch or roll back the system.

### Build a custom planner

`lib.sources props` lists the DSL files of `props` by the rules above. `lib.sourceArguments files` gives the matching `--source` arguments for the CLI, or for your own program built on `readSource`. A report spells each unsafe file from the original path of its DSL file, so `dirOf` of the spelling names the directory of that DSL file and `baseNameOf` names the module.

`Purposes.JSON.jsonFacts` encodes the same facts as the CLI's `forward.facts`, `jsonUnsafe` encodes `forward.unsafe`, and `jsonLocation` encodes a node's `location`. If you bypass `plan.module`, import the unsafe modules yourself. Split each dotted path into option segments before passing the facts to `lib.moduleFor`. Each fact carries an `op` of `set` or `member`, a `path`, and a `value`. Keep package references symbolic as `{"ref":"pkgs.git"}`. Pass one group of facts per module evaluation scope.

## Migrate from `assume` and `evidence`

Earlier versions had an `assume(value)` clause and an `evidence` argument that acknowledged it. Both are gone, with no deprecation period. The check only compared the assumed values with a list that the caller supplied, so it could not show that a premise held.

| Removed | What happens now |
| --- | --- |
| `assume(value)` in a rule | `undefined call assume`, with the rule's location |
| `--have 'assume(value)'` | Parse error |
| `evidence` passed to `lib.module` or `lib.compile` | Nix reports an unexpected argument |
| `plan.assumptions`, `plan.missingAssumptions` | Missing attribute |
| `assumptions` in the JSON report | Absent from `forward`, `interior`, and each node's `direct` and `leaves` |
| `Assume`, `requirementAssumptions` in the Haskell library | Compile error |

Remove `assume` from every DSL file you load. Every source must validate, so a clause in a rule that nobody selects also stops a nonempty selection. For each clause, choose where the premise belongs.

1. **You know whether the machine meets it.** Delete the clause. Select the purpose only where the premise holds, and record the reason in a Nix comment beside the selection.
2. **The configuration should make it true.** Replace the clause with a setting such as `services.pipewire.enable = true`. This requests the setting. `assume` never did.
3. **It depends on another option, and the build should fail without it.** Replace the clause with `unsafe("needs-graphics.nix")` and write the check in that module.

```nix
{ config, ... }:
{
  assertions = [
    {
      assertion = config.hardware.graphics.enable;
      message = "presentation needs hardware.graphics.enable";
    }
  ];
}
```

Then remove `evidence` from your Nix calls and every use of the removed attributes.

Deleting a clause removes a safeguard: a purpose whose premise fails now evaluates and builds without a message. It also weakens the rule, so `satisfied` and `closure` can include calls that they left out before. The requested settings, conflict detection, unsafe modules and option assertions stay the same.

`assume` is now an ordinary rule name. Do not define a rule such as `assume(x) <= {}` to silence the error, because it accepts every premise.
