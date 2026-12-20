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
In the `let` of your outputs, compile a plan. Pass the system of the machine
that evaluates the flake, because that machine runs the compiler.

```nix
purposes = inputs.purposes.lib.forSystem "x86_64-linux";
plan = purposes.compile {
  from = [ ./props ];
  select = [ ];
};
```

Then add `plan.module` to the `modules` list of your existing `nixosSystem`.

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

In your flake, select the purposes and add `plan.module` to the NixOS modules.

```nix
plan = purposes.compile {
  from = [ ./props ];
  select = [ "development" "review" ];
};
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

### Several selections, one system

Alice and Bob can select the same purpose on one machine and mean different
homes. A rule therefore writes `@hm.programs.git.enable`, and each selection says
what `@hm` stands for. Let `Eᵢ` be the map from names to values and paths for
selection `Pᵢ`, and let `r(E, c)` be the requirements of call `c` under `E`.
The requirement of the whole system is

```text
R = ⨆ᵢ ⨆ { r(Eᵢ, c) | c ∈ Pᵢ }
```

Take the pairs `(E, c)` as the purposes. The same `F` and `G` then work over
these pairs, so the connection survives. The compiler fills in `E` before it
compares anything. If two selections reach one option, their demands combine
there, or conflict there. The theory needs no notion of a host or a user.

A home that is managed apart from its system splits the same requirement.

```text
R = R_local ⊔ R_external
```

The home applies `R_local`. If the system publishes requirements `A`, the rest
holds when `R_external ≤ A`.

## What happens when

Each stage uses only what earlier stages fixed.

| Stage | What happens | Platform |
| --- | --- | --- |
| -1 | `forSystem system` provides the compiler | The machine that evaluates |
| 0 | You declare sources, selections and the values of free variables | None |
| 1 | The compiler expands rules, fills in free variables, and reports facts and unsafe blocks | The machine that evaluates |
| 2 | Nix combines the selections, and the module system merges modules, resolves `pkgs.*` and checks final values | The target |
| 3 and 4 | Nix builds the system, then you activate it | The target |

The compiler comes from the nixpkgs input of Purposes. The packages that your
rules name come from the `pkgs` of the configuration that imports `plan.module`.
An x86-64 desktop can thus compile the plan for an ARM server. Pass the
desktop's system to `forSystem` and the server's to `nixosSystem`. An overlay on
the target does not rebuild the compiler.

Create the plan in the outputs scope and choose `select` there. A selection
computed from the `config` of the system it configures makes evaluation
circular.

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

The CLI reads its sources from repeatable `--props PATH` options. `PATH` is a DSL file or a directory, as described in [Split rules across files](#split-rules-across-files). `--source NAME FILE` reads `FILE` as the source named `NAME`, and the report uses `NAME` unchanged. Without `--props` or `--source`, the first argument is the `PATH`.

`--args JSON` gives the values of free variables, such as `{"user":"alice","hm":{"path":["home-manager","users","alice"]}}`. See [Use free variables](#use-free-variables).

The other arguments are repeatable roots, `--candidate CALL`, and `--have FACT`. The paths in `--have` are concrete, and neither roots, candidates nor `--have` can use free variables. Quote a component that is not a DSL name, as in `users."first.last".enable = true`. Supply at least one root or candidate. The CLI writes a JSON report with the sources, the forward requirements, satisfied calls, closure, interior, assignment conflicts, and grounded nodes. Each node reports the location of its rule as `file`, `line` and `column`, the free variables that it needs under `required`, its direct calls, its direct requirements, and its transitive requirements. `rules` lists every loaded rule with its `name` and `required`, whether or not a root reaches it. Each set of requirements is an object with two lists, `facts` and `unsafe`. A fact gives its option path twice: `path` with dots, and `segments` as a list. An unsafe block gives its `file`, `line`, `column`, `path`, `args` and `code`.

## Declare purposes

Use `name(parameters) <= { clauses }` to define a rule. You can omit empty parentheses. Separate clauses with commas and use whitespace between tokens. A clause can call another rule, assign a value with `path = value`, require a member with `path has value` or `value in path`, or hold a Nix module in an [`unsafe` block](#write-a-nix-module-in-a-rule). Values include strings, integers with an optional minus sign, booleans, symbolic `pkgs.*` references, finite lists, rule parameters, and [free variables](#use-free-variables). Write a list as `[value, ...]`. A list can hold any value, including parameters, `[]`, and other lists, as in `fonts.monospace = [font, "Noto Sans Mono"]`. Lists have no operations. See [purposes.dsl](examples/purposes.dsl) for a complete example.

`path = [a, b]` requires exactly that list: order and multiplicity matter. Membership requirements accumulate in a set and look only at top-level elements. An exact list satisfies a membership of each element it contains, so `p = [1, 2]` satisfies `p has 2`, and reports omit a membership that the list at the same path already contains. Assignments to the same path form a conflict when they require distinct values. An assignment also conflicts with a membership whose value it does not contain, including a scalar assignment. In the JSON report such a conflict lists those values under `missing`.

## Split rules across files

The rules of all sources form one namespace. A rule can call a rule in any other file. There is no import syntax, and directories carry no meaning, except that a relative path in an unsafe block starts at the directory of its DSL file.

A directory contributes every `.dsl` file below it, at any depth. Entries whose names start with `.` are skipped, and no symbolic link is followed. The CLI reads a file given as a path whatever its name. It rejects a link given as a path or named `*.dsl`, and ignores other links in a directory. The Nix API also takes files that are not DSL, as described in [Choose the source files](#choose-the-source-files).

The loaders sort the sources by normalized path, and a file listed twice counts once. The order of the paths does not change the result. Every source must parse and validate, but a rule that no selected call reaches adds no requirement.

Two definitions of one name are an error. The error names each definition as `file:line:column`. Syntax errors and other rule errors also name their location.

## Use free variables

A path in a rule is the literal option path. A name with `@` is a free variable. The rule leaves it open, and the selection supplies it through `args`.

```text
git_identity <= {
  programs.git.enable = true,
  @hm.programs.git.settings.user.name = @user
}
```

```nix
args = {
  user = "alice";
  hm.path = [ "home-manager" "users" "alice" ];
};
```

Where a variable stands decides what it must be.

| In the DSL | Kind | In `args` |
| --- | --- | --- |
| `@hm.programs.git.enable`, `@hm.unsafe` | Path | `{ path = [ ... ]; }`, where `[ ]` is the root |
| `x = @user`, `x has @user`, `name(@user)`, `[@user]`, `unsafe(@user)` | Value | A boolean, an integer, a string, or a list of these |

With the values above, the second clause sets `home-manager.users.alice.programs.git.settings.user.name` to `"alice"`.

The names have no built-in meaning, and parameters are a separate namespace: `user` is a parameter and `@user` is a free variable. Every rule that a selection reaches sees the same variables. A rule also needs the variables of the rules it calls, and the compiler lists them all as `required`, for example `{"hm":"Path","user":"Value"}`. Using one name as both kinds in a rule and its callees is an error. A variable that a selected call needs and `args` lacks is an error at the place that uses it. You can supply variables that no rule uses.

Some things are not possible.

- A parameter cannot hold a path. Only a free variable can start an option path.
- A variable cannot stand in the middle of a path. `users.users.@user` is a syntax error, so supply a path such as `account.path = [ "users" "users" "alice" ];` and write `@account`.
- A call in `select` cannot use a free variable. Write the value itself.
- `args` cannot hold a package. Write `pkgs.*` in the rule instead.

## Write a Nix module in a rule

An `unsafe` clause holds a Nix module between code fences. Any expression that NixOS accepts as a module works, with the usual arguments.

````text
editor <= {
  @hm.programs.neovim.enable = true,
  @hm.unsafe ```nix
    { pkgs, ... }:
    {
      programs.neovim.plugins = [ pkgs.vimPlugins.telescope-nvim ];
    }
  ```
}
````

The path before `unsafe` says where the module applies, here in a user's home. A bare `unsafe` applies at the top level. The option there must accept a module.

To keep a longer module in its own file, import it. The path starts at the directory of the DSL file.

````text
audio <= {
  unsafe ```nix
    import ./audio.nix
  ```
}
````

The opening fence has at least three backticks, then `nix`, and ends its line. The closing fence stands on a line of its own with at least as many backticks. A comma or a closing brace may follow it. If the code contains such a line, use a longer fence.

To use values in the code, list them after `unsafe`. The code is then a function that takes them one at a time, in order, and returns the module.

````text
lingering <= {
  unsafe(@user, true) ```nix
    user: enabled:
    { lib, ... }:
    {
      users.users.${user}.linger = lib.mkDefault enabled;
    }
  ```
}
````

An imported file works the same way: with `import ./linger.nix`, the file holds the function. The values are free variables, parameters, literals and lists of these. The Nix API rejects a block whose values contain `pkgs.*`, because the target supplies its package set only to the module. Use the module's `pkgs` argument instead.

The compiler passes the code on without reading it. Nix passes the values as arguments and never pastes them into the code, so DSL names have no effect inside and a string cannot become code. Rules that share a call share its blocks, and each block applies once per destination and list of values. A block that takes `@user` therefore applies once for each user, even at the top level. Two blocks are separate even if their code is equal. If both import the same file, its definitions apply twice. To share a module, put it in one rule and call that rule.

Unsafe blocks never conflict. `--have` cannot supply one, so a call that needs a block never appears in `satisfied` on the command line.

## Use the library

```haskell
parse           :: Text -> Either ParseError Parsed
parseSource     :: FilePath -> Text -> Either ParseError Parsed
validate        :: Parsed -> Either ValidationError Validated
instantiate     :: Validated -> Query -> Either Error Grounded
instantiateWith :: Arguments -> Validated -> Query -> Either Error Grounded
relation        :: Grounded -> Connection Purposes Requirements
```

`parseSource` parses the text of the source at a path. Its rules and unsafe blocks carry locations in that source. Combine the results of several sources with `(<>)` before `validate`. `ruleLocations` lists every definition with its `Location`, in declaration order. `ruleLocation` finds the location of a validated rule. `renderLocation` formats a location as `file:line:column`. `ruleNames` lists the rules a parsed source declares, in declaration order.

Use `parseName` and `parsePath` to construct names and paths. Build ground calls with `Call` and values such as `Number` or `Package`. `pathSegments` returns the components of a path, and `pathText` joins them with dots. Use `requirement` to build requirements from `Assign`, `Member`, or `Unsafe`. `Unsafe` takes an `UnsafeModule` with the fields `unsafeLocation`, `unsafePath`, `unsafeArguments` and `unsafeCode`. Combine requirements with `(<>)` and use `mempty` for an empty set. `parseCall` and `parseFact` accept ground DSL expressions. [Library.hs](examples/Library.hs) runs the pipeline with a typed query.

`instantiateWith` takes a map from names to a `PathArgument` or a `ValueArgument`. `instantiate` supplies none. `ruleRequired` gives the kind of each variable that a rule and its callees need. Instantiating a query checks each root and candidate, then expands their dependencies. `groundedNodes` provides the resulting graph.

- `lower connection (rootPurposes grounded)` collects the roots' requirements.
- `upper connection (queryHave query)` finds calls whose requirements are all present.
- `closure` finds all calls satisfied by a selection's requirements. `interior` collects the requirements of all calls satisfied by a given set of requirements.

Use `selectPurposes` to check a custom set of calls against the grounded graph. `lower` raises `PurposeOutsideUniverse` if the selection contains a call outside that relation's graph. Use `purposeCalls`, `requirementFacts`, `requirementUnsafe`, and `conflicts` to read results. Apply `requirementUnsafe` to `nodeFacts` for the blocks a call holds directly and to `nodeLeaves` for the blocks it needs transitively. `conflictDetails` also gives each conflict's missing members.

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

## Use the Nix API

Add `inputs.purposes.url = "github:khimoo/purposes";` to your flake. The compiler and the Nix backend ship together.

Put DSL files, and the modules that they import, in a directory such as `props`.

```text
flake.nix
configuration.nix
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

Compile a plan in the outputs scope and add its module to the system.

```nix
let
  purposes = inputs.purposes.lib.forSystem "x86_64-linux";
  plan = purposes.compile {
    from = [ ./props ];
    select = [ "access(22)" "audio" ];
  };
in
nixpkgs.lib.nixosSystem {
  system = "aarch64-linux";
  modules = [ ./configuration.nix plan.module ];
}
```

`compile` takes these arguments.

| Argument | Meaning |
| --- | --- |
| `from` | Nix paths of DSL files, other files, and directories |
| `select` | The calls to select, in DSL syntax |
| `args` | Optional values of [free variables](#use-free-variables), for `select` |
| `selections` | A list of `{ select; args; }`, instead of `select` and `args` |
| `localRoot` | Optional option path of the only part that this configuration applies |

It returns these attributes.

| Attribute | Content |
| --- | --- |
| `module` | The module to import |
| `facts` | The combined requirements of all selections, with concrete paths |
| `selected` | The names of the selected rules and the rules they call |
| `unsafe` | The unsafe blocks to review, each with `path`, `file`, `line`, `column`, `args`, `code` and `module` |
| `external` | The facts outside `localRoot` |
| `plans` | One entry per selection with its own `report`, `selected`, `facts` and `unsafe` |

`plans` keeps the order of `selections`. The `report` of an entry is the compiler's JSON report, and its `nodes` show which call caused which requirement. Reading a report uses import from derivation (IFD) during evaluation. A selection with no calls reads no source, and a plan with only such selections builds no compiler.

A conflict stops evaluation, and the error trace names the rules that contribute. This includes a conflict between two selections that appears only at the concrete path. `plan.module` resolves package references with the target package set and checks the merged option values through assertions.

### Let each user choose

Give each user a selection with its own `args`.

```nix
let
  forUser = name: {
    user = name;
    account.path = [ "users" "users" name ];
    hm.path = [ "home-manager" "users" name ];
  };
in
purposes.compile {
  from = [ ./props ];
  selections = [
    { args = forUser "alice"; select = [ "shell" "editor" ]; }
    { args = forUser "bob"; select = [ "shell" ]; }
  ];
}
```

Both homes receive what `shell` asks of `@hm`. A requirement or an unsafe block without free variables applies once, even if both users need it. Two users who give one option different values, as in `services.x.owner = @user`, conflict. [users.nix](examples/users.nix) and [users.dsl](examples/users.dsl) form a complete example. Import Home Manager's NixOS module yourself.

### Choose the source files

`from` covers everything that an unsafe block can reach by a relative path. A directory contributes all files below it. A `.dsl` file contributes rules, and any other file keeps its place relative to them. A file that `from` does not cover is absent when the module runs, even if it lies beside the DSL file.

```nix
from = [
  ./props
  ./private/editor.dsl
  ./private/neovim.nix
];
```

No file applies just because `from` covers it. Only a selected unsafe block can import it.

Entries must be Nix paths, not strings. Entries whose names start with `.` are skipped inside directories, so list such a file itself if a module needs it. A symbolic link stops evaluation. In a flake, Git must track each file.

Order and repetition in `from` do not matter. Relative positions hold within one flake source or store path. Rules from another flake input join the same namespace, but a relative path cannot lead from one input to another. Nix writes the generated modules to its store and leaves your repository unchanged.

### Know what you trust

A DSL file can contain code. The compiler runs none of it, but evaluation runs the unsafe blocks that the selection reaches. Treat a DSL file with such a block as Nix code.

An unsafe module has the full power of the module system. The compiler detects no conflicts inside it. The assertions still check each declared fact on the final merged value, so a `lib.mkForce` that changes a declared setting fails them. They do not stop a module that redefines `assertions` or acts outside option values. Review every entry in `plan.unsafe` and the files that its code imports. Read its `args` too: a module decides what a value means, so a string that reaches a shell script needs quoting there.

Do not put secrets in `args`. The values appear in the compiler's command line and report, and every local user can read both in the Nix store.

### Check a home against the running system

A home that you manage apart from the system can depend on system settings. The system publishes some of its requirements in a file. Before the home activates, a check compares the home's requirements with that file. Each side compiles its own DSL files and selection. They can use different rule names, because the check compares only option paths and values.

Each fact in `plan.facts` and `plan.external` has an `op` of `set` or `member`, a `path` as a list of option segments, and a `value`. `lib.moduleFor` accepts the same form. The functions in this section do not depend on a system, so take them from `inputs.purposes.lib`.

In the system configuration, apply the plan and publish the paths that a home may depend on.

```nix
let
  plan = purposes.compile {
    from = [ ./props ];
    select = [ "foreign_binaries" ];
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

In the home's flake, set `localRoot` to the path that leads to this home. `plan.module` then applies only what lies below that path, with the path removed. The remaining facts are in `plan.external`.

```nix
let
  home = [ "home-manager" "users" "alice" ];
  plan = purposes.compile {
    from = [ ./props ];
    select = [ "python" ];
    args.hm.path = home;
    localRoot = home;
  };
in
home-manager.lib.homeManagerConfiguration {
  pkgs = nixpkgs.legacyPackages.x86_64-linux;
  modules = [
    ./home.nix
    plan.module
    ({ lib, pkgs, ... }: {
      home.activation.systemRequirements =
        let
          check = inputs.purposes.lib.requirementsCheck {
            inherit pkgs;
            facts = plan.external;
          };
        in
        lib.hm.dag.entryBefore [ "writeBoundary" ] ''
          ${check} /run/current-system/etc/purposes/requirements.json
        '';
    })
  ];
}
```

The check runs when the home activates, before it writes files. Pass the package set of the machine that activates the home. `requirementsCheck` builds its program for that machine. An unsafe block outside `localRoot` stops evaluation, because the check cannot compare code.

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
- Values can be booleans, integers, strings and lists of these. Publishing or requiring a package reference, an attribute set or a string with a store path stops evaluation. Unsafe blocks are not facts, so the check never covers what they set. State the settings that a home depends on as facts beside the `unsafe` clause.
- The result holds when the check runs. `/run/current-system` is the active system generation, so activate the system before the home. The check does not run again when you later switch or roll back the system.

## Migrate from `prefixes`

`prefixes` and `--prefixes` are gone, with no deprecation period. A path without `@` is now always literal.

| Before | Now |
| --- | --- |
| `hm.programs.git.enable` in a rule | `@hm.programs.git.enable` |
| `hm.unsafe` in a rule | `@hm.unsafe` |
| `system.services.x.enable` in a rule | `services.x.enable`, or `@system.services.x.enable` with `system.path = [ ];` |
| `prefixes = { hm = home; };` | `args = { hm.path = home; };` |
| `--prefixes '{"hm":["a"]}'` | `--args '{"hm":{"path":["a"]}}'` |
| `Prefixes`, `prefixes` in the Haskell library | `Arguments`, `PathArgument`, `ValueArgument` |
| `UnmappedPath` in the Haskell library | `InvalidArgument` |

Mark every old prefix in every DSL file that you load. The compiler cannot find one that you miss: `hm.programs.git.enable` without `@` now names an option `hm`, which the module system rejects only when a selected call reaches it. With `localRoot`, the fact lands in `plan.external` instead. Search the files for each old prefix, then evaluate with every purpose selected.

## Migrate from `lib.compile` and `unsafe("file.nix")`

The old names are gone, with no deprecation period.

| Before | Now |
| --- | --- |
| `lib.module pkgs { from; select; }` | `(purposes.compile { from; select; }).module` with `purposes = lib.forSystem system` |
| `lib.compile { pkgs; props; purposes; }` | `purposes.compile { from; select; }` |
| `lib.compile { pkgs; src; roots; }` | `purposes.compile { from = [ ./rules.dsl ]; select; }` |
| `unsafe` argument of `lib.compile` | Import the file in an unsafe block and cover it with `from` |
| `lib.compiler pkgs` | `packages.${system}.default` |
| `lib.sources`, `lib.sourceArguments` | Removed. Use `compile` |
| `plan.report` | `report` of each entry in `plan.plans` |
| Paths in `plan.unsafe` | Records with `file`, `line`, `column`, `path`, `code` and `module` |
| `unsafe("audio.nix")` in a rule | An unsafe block with `import ./audio.nix` |
| `UnsafeFile`, `parseUnsafeFile` in the Haskell library | `UnsafeModule` |

The module system included a file once however many rules named it. With `import ./audio.nix`, each block counts on its own. If several rules named one file, move the block to a rule that they all call.

## Migrate from `assume` and `evidence`

Earlier versions had an `assume(value)` clause and an `evidence` argument that acknowledged it. Both are gone, with no deprecation period. The check only compared the assumed values with a list that the caller supplied, so it could not show that a premise held.

| Removed | What happens now |
| --- | --- |
| `assume(value)` in a rule | `undefined call assume`, with the rule's location |
| `--have 'assume(value)'` | Parse error |
| `evidence` passed to `compile` | Nix reports an unexpected argument |
| `plan.assumptions`, `plan.missingAssumptions` | Missing attribute |
| `assumptions` in the JSON report | Absent from `forward`, `interior`, and each node's `direct` and `leaves` |
| `Assume`, `requirementAssumptions` in the Haskell library | Compile error |

Remove `assume` from every DSL file you load. Every source must validate, so a clause in a rule that nobody selects also stops a nonempty selection. For each clause, choose where the premise belongs.

1. **You know whether the machine meets it.** Delete the clause. Select the purpose only where the premise holds, and record the reason in a Nix comment beside the selection.
2. **The configuration should make it true.** Replace the clause with a setting such as `services.pipewire.enable = true`. This requests the setting. `assume` never did.
3. **It depends on another option, and the build should fail without it.** Replace the clause with an unsafe block that holds the check.

````text
presentation <= {
  unsafe ```nix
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
}
````

Then remove `evidence` from your Nix calls and every use of the removed attributes.

Deleting a clause removes a safeguard: a purpose whose premise fails now evaluates and builds without a message. It also weakens the rule, so `satisfied` and `closure` can include calls that they left out before. The requested settings, conflict detection, unsafe modules and option assertions stay the same.

`assume` is now an ordinary rule name. Do not define a rule such as `assume(x) <= {}` to silence the error, because it accepts every premise.
