# Purposes

Which settings can you remove when a machine stops serving a purpose?
With Purposes, you select what each machine and user needs and write down
sufficient conditions for each choice. The compiler follows those rules and
produces NixOS and Home Manager modules. When you remove a purpose, it computes
the requirements again from the remaining choices. You can ask before you edit
anything. `purposes why` names the choices behind a setting, and
`purposes remove` lists what one choice would take with it.

## Try it with your NixOS configuration

If you already have a flake, add these inputs.

```nix
purposes.url = "github:khimoo/purposes";
purposes.inputs.nixpkgs.follows = "nixpkgs";
```

Save a rule and a selection in `props/example.dsl`.

```text
example(m) <= { pkgs.hello in nixos.environment.systemPackages(m) }

select { example(desktop) }
```

In the `let` of your outputs, compile a plan.

```nix
plan = inputs.purposes.lib.compile { from = [ ./props ]; };
```

Then add `(plan.nixos "desktop")` to the `modules` list of your `nixosSystem`.
In a Git flake, add new files to the index before you evaluate.

If you only have `configuration.nix`, enable the Nix CLI and flakes, then
start in a new directory outside your live configuration.

```sh
nix flake new -t github:khimoo/purposes ./purposes-trial
cd purposes-trial
```

Copy your `configuration.nix`, hardware file and relative imports into the
directory, but no secrets, because Nix copies flake sources into its store.
Match the architecture and the nixpkgs release in the
[template](templates/nixos/flake.nix) to your system, and keep your
`system.stateVersion`. The template calls the machine `local` and selects
nothing. Change its selection to `select { example(local) }`, then evaluate
the system with its assertions. This leaves the running system untouched.

```sh
nix eval --raw .#nixosConfigurations.local.config.system.build.toplevel.drvPath
```

The compiler is written in Nix, so evaluation fetches no other compiler and
builds nothing. It also works where import from derivation (IFD) is disabled.

## Two reasons to install Git

Suppose a workstation is used for both development and code review.

```text
development(m) <= {
  version_control(m)
  pkgs.neovim in nixos.environment.systemPackages(m)
}
review(m) <= {
  version_control(m)
  pkgs.delta in nixos.environment.systemPackages(m)
}
version_control(m) <= { pkgs.git in nixos.environment.systemPackages(m) }

select {
  development(desktop)
  review(desktop)
}
```

Read the first rule from right to left. For any machine `m`, version control
and Neovim together suffice for development. You decide whether that is a
useful definition. To configure the machine, start on the left and follow
the rule to find what to request.

| Selected purposes | Packages requested by these rules |
| --- | --- |
| Development and review | Git, Neovim, delta |
| Review only | Git, delta |
| Development only | Git, Neovim |

To turn the workstation into a review machine, remove `development(desktop)`
from the selection. Ask first what that changes.
[purposes.dsl](examples/purposes.dsl) holds these rules.

```console
$ purposes remove 'development(desktop)' examples/purposes.dsl
remove development(desktop)

removed calls:
  development(desktop) at examples/purposes.dsl:5:1

removed settings:
  nixos.environment.systemPackages(desktop) has pkgs.neovim

kept calls:
  version_control(desktop) at examples/purposes.dsl:13:1
    <- review(desktop)
```

Git stays because review still needs it. You never have to maintain a separate
condition like `development || review` beside Git. The plan stops requesting
Neovim. Another module may still install it.

## Write the DSL

A DSL file holds facts, rules and selections in any order.

````text
# Facts describe the world that the rules can look up.
address(desktop) = "desktop.example"
builder(laptop) = desktop

ssh_server(m) <= { nixos.services.openssh.enable(m) = true }
remote_build(client) <= {
  ssh_server(builder(client))
  nixos.nix.distributedBuilds(client) = true
  nixos.unsafe(client, address(builder(client))) ```nix
    address: {
      nix.buildMachines = [ { hostName = address; system = "x86_64-linux"; } ];
    }
  ```
}
containers(m, u) <= {
  nixos.virtualisation.podman.enable(m) = true
  account.extraGroups(m, u) has "podman"
}

select {
  remote_build(laptop)
  containers(desktop, alice)
}
````

- **Rules.** `name(parameters) <= { clauses }` says that the clauses together suffice for `name`. A clause calls another rule, states a requirement or holds a [Nix module](#write-a-nix-module-in-a-rule). Rules cannot call each other in a cycle.
- **Requirements.** `option(m) = value` requires exactly that value. `option(m) has value` and `value in option(m)` both require a list member. The arguments of an option are strings, and there is at least one.
- **Facts.** `address(desktop) = "desktop.example"` gives a function one value for these string arguments. Look it up wherever a value can stand, and nest lookups as in `address(builder(client))`. Two different values for the same arguments are an error. So is a lookup that a selected call needs and no fact answers.
- **Selections.** `select { ... }` lists the calls to serve. They are the only roots. You can write several blocks, and their union counts.
- **Names.** The parameters in the head of a rule are variables. Any other bare name is a string, so `desktop` and `"desktop"` are identical. A misspelled parameter therefore becomes a string. Quote a string that has the same name as a parameter.
- **Values.** A value is a boolean, an integer, a string, a list such as `[22, 443]`, or a package such as `pkgs.git`. A package stays symbolic until the target configuration supplies its `pkgs`.
- **Layout.** Separate the items in braces or square brackets with newlines or commas, and arguments with commas. `#` starts a comment.

Equality is strict: the order and number of list elements matter. An exact list
satisfies `has` for each of its elements. Two exact values for one option
conflict if they differ. So do an exact value and a required member that it
lacks. Required members alone never conflict.

The [specification](spec/semantics.md#grammar) contains the full grammar.

### Options and their targets

The start of an option name says where the option lives. The arguments name the
target, and the backend consumes them.

| In a clause | Option that it sets |
| --- | --- |
| `nixos.services.openssh.enable(m)` | `services.openssh.enable` on machine `m` |
| `home.programs.git.enable(m, u)` | `programs.git.enable` in the home of `u` on `m` |
| `account.extraGroups(m, u)` | `users.users.<u>.extraGroups` on `m` |

As in Nix, quote a component that is not a DSL name:

````text
nixos.boot.kernel.sysctl."vm.swappiness"(m) = 180
````

The first component names the scope and takes no quotes.

Only the Nix backend gives these names a meaning. To the compiler, `m` and `u`
are ordinary arguments, so `shell(desktop, alice)` and `shell(desktop, bob)` are
simply two calls. If two clauses lead to one option on one machine, their
demands combine there, or conflict there.

### Split rules across files

All files share one namespace. A rule can call a rule in any other file, and
there is no import syntax. The order of the files does not matter. Defining a
rule twice is an error. Every file must be valid, but a rule that no selected
call reaches adds no requirement.

A directory contributes every `.dsl` file below it, at any depth, except entries
whose names start with `.`.

### Write a Nix module in a rule

An `unsafe` clause holds a Nix module between code fences. Any expression that
the target accepts as a module works, with the usual arguments.

````text
editor(m, u) <= {
  home.programs.neovim.enable(m, u) = true
  home.unsafe(m, u) ```nix
    { pkgs, ... }:
    {
      programs.neovim.plugins = [ pkgs.vimPlugins.telescope-nvim ];
    }
  ```
}
lingering(m, u) <= {
  nixos.unsafe(m, u, true) ```nix
    user: enabled: { users.users.${user}.linger = enabled; }
  ```
}
````

| Clause | Where the module applies |
| --- | --- |
| `nixos.unsafe(m)` | The top level of machine `m` |
| `home.unsafe(m, u)` | The home of `u` on `m` |
| `account.unsafe(m, u)` | `users.users.<u>` on `m` |

The backend consumes these arguments. It passes any further values to the code
one at a time, so the code must be a function that takes them and returns the
module. `lingering` repeats `u` this way because `nixos` consumes only `m`. The
values cannot contain `pkgs.*`. Use the `pkgs` argument of the module instead.

Nix passes the values as arguments and never pastes them into the code. DSL
names have no effect inside, and a string cannot become code.

To keep a longer module in its own file, write `import ./audio.nix` as the code.
The path starts at the directory of the DSL file, and [`from`](#use-the-plan-in-nix)
must cover the file.

The opening fence has at least three backticks, then `nix`, and ends its line.
The closing fence starts its own line with at least as many backticks. A comma
or a closing brace may follow it. If the code contains such a line, use a longer
fence.

A block applies once per target and list of values, however many calls lead to
it. Two blocks are separate even if their code is equal. To share a module, put
it in one rule and call that rule.

## Use the plan in Nix

`purposes.lib.compile` returns a plan. It takes no system, because it is a pure
Nix function.

```nix
plan = inputs.purposes.lib.compile {
  from = [ ./props ];
  facts = {
    address.desktop = "desktop.example";
    home_directory.desktop.alice = "/home/alice";
  };
};
```

**`from`** lists Nix paths of files and directories. It must cover everything
that an unsafe block reaches by a relative path. A `.dsl` file contributes its
declarations, and any other file keeps its place relative to them. No module
applies just because `from` covers it. Hidden entries inside directories are
skipped, so list such a file itself if you need it. A symbolic link stops
evaluation. A relative path cannot lead from one flake input to another.

**`facts`** is optional and adds facts that Nix already knows. The first
attribute is the function, and each nested attribute is one string argument.
`home_directory.desktop.alice` thus defines `home_directory(desktop, alice)`.
Each leaf is a boolean, an integer, a string or a list of these. Facts from Nix
and the DSL combine under the same rules.

**`plan.nixos`** takes a machine and returns its NixOS module, including the
homes of its users. If a rule uses `home`, import Home Manager's NixOS module
yourself.

```nix
nixosConfigurations.desktop = nixpkgs.lib.nixosSystem {
  system = "x86_64-linux";
  modules = [
    ./configuration.nix
    home-manager.nixosModules.home-manager
    (plan.nixos "desktop")
  ];
};
```

**`plan.standalone`** takes a machine and a user and returns the module of that
home alone.

```nix
homeConfigurations.alice = home-manager.lib.homeManagerConfiguration {
  pkgs = nixpkgs.legacyPackages.aarch64-darwin;
  modules = [
    ./home.nix
    (plan.standalone "macbook" "alice")
  ];
};
```

A standalone home cannot apply system settings. If the selection requires
anything else on `macbook`, such as a `nixos` or `account` option or another
user's home, evaluation stops.

Use the names from the DSL. A machine that no requirement mentions gets an empty
module, so a misspelled name has no effect. A conflict on any machine stops
every module of the plan.

[users.dsl](examples/users.dsl) and [users.nix](examples/users.nix) form a
complete example with two users on one machine.

**`purposes.lib.analyze`** takes the same arguments and returns the
[report](#read-the-full-report) of the command line as an attribute set. Its
optional lists `candidates` and `have` hold strings in the syntax of
`--candidate` and `--have`.

## Why the same rules answer two questions

For a concrete call `c`, let `r(c)` collect its direct requirements and
those of every call it makes. Combine requirements with a **join** `⊔`.
The join keeps both sets of demands and drops redundant ones. It is
associative, commutative and idempotent. Grouping rules, changing their order
or reaching Git twice therefore gives the same requirements. Contradictions
survive the join, so the compiler can report them.

Write `R ≤ T` when `T` covers every demand in `R`, or equivalently
`R ⊔ T = T`. Fix the finite set of calls reached from the selection and any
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

The command line reports both directions. [purposes.dsl](examples/purposes.dsl)
selects development and review on `desktop`. Ask about `editing`, which needs
only Neovim, without selecting it.

```sh
purposes examples/purposes.dsl --candidate 'editing(desktop)'
```

No selected call reaches `editing(desktop)`. Yet the report's `closure`, which
computes `G(F(S))`, includes it because development already requests Neovim.
Selecting `editing(desktop)` would change no requirement. If you deselect
development, that implication disappears.

The [specification](spec/semantics.md) defines requirements, conflicts and the
Galois connection.

## Use the command line

The CLI compiles DSL files without NixOS. Only `why --flake` evaluates a
configuration, and with it the code of `unsafe` blocks.

| Command | Answer |
| --- | --- |
| `purposes why HOST OPTION SOURCES` | The rules that set an option, and the selected calls that need them |
| `purposes why CALL SOURCES` | The selected calls that reach a call, and whether the selection covers it |
| `purposes why REQUIREMENT SOURCES` | The same as for an option, for one value or list member |
| `purposes remove CALL SOURCES` | What the selection loses without one of its calls, and what the others keep |
| `purposes SOURCES` | The [full report](#read-the-full-report) as JSON |

`SOURCES` is the path of one DSL file or directory. To read several, repeat
`--props PATH` instead. `why` and `remove` write text, or JSON with `--json`.

### Ask why a setting holds

Name a machine and an option path, as in your NixOS configuration.

```console
$ purposes why desktop services.openssh.ports examples/purposes.dsl
desktop: services.openssh.ports

nixos.services.openssh.ports(desktop) has 22
  declared by ssh_server(desktop, 22) at examples/purposes.dsl:16:1
  required by:
    backup(laptop) -> ssh_server(desktop, 22)
```

SSH listens on this port of the desktop because the laptop backs up to it. Each
line below `required by` starts at a selected call and follows the shortest way
to a rule that states the setting. A path such as `services.openssh` finds every
setting below it. For an option in a home, add `--user alice`.

An `unsafe` block hides from the DSL what it sets. To look inside, pass the flake
that holds the configuration.

```sh
purposes why desktop services.openssh.settings props --flake .
```

This evaluates the option in `nixosConfigurations.desktop`. The answer then also
lists the unsafe blocks that define the option, with the calls behind them, and
under `outside purposes DSL` the files of all other modules that define it. A
file that a block imports counts as that block. If no module sets the option, you
see the file with its default. The machine needs the same name in the DSL and in
the flake, and the flake needs NixOS 25.11 or later.

### See what a removal changes

`purposes remove CALL` compares the selection with and without one of its calls.
The [example above](#two-reasons-to-install-git) shows its output. The command
changes no file. To remove the call, edit your `select` block.

- **Removed** calls, settings and unsafe blocks are those that no other selected call needs, on any machine.
- **Kept** entries are those that the removed calls also needed. An arrow names each selected call that keeps an entry.

If one rule assigns a whole list and another requires a member of it, the list
can leave while the member stays. If another selected call reaches the one you
name, nothing leaves.

### Read the full report

```sh
nix run github:khimoo/purposes -- props
```

| Argument | Meaning |
| --- | --- |
| `PATH` | Read one DSL file or a directory |
| `--props PATH` | The same, repeatable, instead of `PATH` |
| `--source NAME FILE` | Read `FILE` and call it `NAME` in the output. Repeatable |
| `--facts JSON` | Add facts, nested as in the Nix `facts` argument |
| `--candidate CALL` | Include a call in the analysis without selecting it. Repeatable |
| `--have REQUIREMENT` | Suppose that this requirement holds. Repeatable |

`why` and `remove` take all of these except `--candidate` and `--have`.

```sh
purposes --props props --props extra.dsl \
  --facts '{"address":{"desktop":"desktop.example"}}' \
  --candidate 'editing(desktop)' \
  --have 'nixos.services.openssh.enable(desktop) = true'
```

The selection comes only from `select` blocks. `--have` takes one requirement
in the DSL's syntax, with concrete values. As in the DSL, quote a string that is
not a DSL name, as in `account.linger(desktop, "first.last") = true`.

The report answers these questions, where `S` is the selection and `H` holds the
requirements from `--have`.

| Field | Content |
| --- | --- |
| `forward` | `F(S)`: what the selection requires |
| `conflicts` | The contradictions in `forward` |
| `closure` | `G(F(S))`: the calls that the selection covers |
| `satisfied` | `G(H)`: the calls that `H` covers |
| `interior` | `F(G(H))`: the part of `H` that supports satisfied calls |
| `nodes` | Each reached call with its rule's location, the calls it makes, and its `direct` and `transitive` requirements |

Each set of requirements lists its `settings` and its `unsafe` blocks. An
`option` in the report has quotes where the DSL needs them. The CLI
reports conflicts and unknown scopes such as `custom.unsafe(m)` without failing.
The Nix backend rejects them. The CLI never probes the running host. `--have` cannot supply an unsafe block, so a
call that needs one is never `satisfied`.

## Who checks what

| Stage | What happens | Platform |
| --- | --- | --- |
| Compile | The compiler checks the rules, looks up facts, expands the selection and reports requirements | The machine that evaluates |
| Evaluate | The backend assigns requirements to targets and rejects conflicts. The module system merges all modules, resolves `pkgs.*` and checks assertions, which name the rules | Evaluated for the target |
| Build and activate | Nix builds the system, then you activate it | The target |

An x86-64 desktop can thus compile the plan for an ARM server. Only
`nixosSystem` needs the server's system. Create the plan in the outputs scope. Facts computed from the `config` of a system that the
plan configures make evaluation circular.

The requirements of a selection are a contract with the module system. The
backend derives assertions from them and checks the merged option values.
Suppose that another module forces the package list to exclude Git. The
assertion fails and names the rule that asked for Git.

```text
purposes: environment.systemPackages failed member (from version_control at /nix/store/...-source/props/rules.dsl:9:1)
```

You need no test that repeats each host's expected packages.

The contract is **monotone**. Selecting another call can add requirements, and
it never withdraws or changes one. The DSL therefore has no exclusion, no
override and no condition on other purposes. In return, each requirement has
selected calls that need it on their own. `why` can list all of them, `remove`
can tell what leaves with one of them, and both hold for every machine of the
program. A failed assertion can blame its rules for the same reason, because no
other rule could have lifted their demand.

Logic that depends on other options belongs in a NixOS or Home Manager module.
An `unsafe` block holds one, with `lib.mkIf`, `lib.mkDefault` and `lib.mkForce`.
The DSL knows which calls need the block, and `why --flake` finds out whether
the block defines an option. The [specification](spec/semantics.md#what-the-dsl-excludes)
shows what an override would break.

These points remain yours.

- **The rules.** You define what suffices for each purpose. A change to a rule also changes its assertions, so review the diff to catch a requirement removed by mistake.
- **The premises.** Selecting a purpose is your statement that the machine can serve it, for example that a display is connected. Nothing checks that statement.
- **Everything outside the plan.** NixOS defaults, other modules and the effects of enabling a service can still change. Whether a service works on your network needs its own test.
- **Unsafe blocks.** Treat a DSL file with an `unsafe` clause as Nix code. The compiler runs none of it, but evaluation runs every block that the selection reaches, with the full power of the module system. The compiler tracks which calls need a block and detects no conflicts inside it. The assertions catch a block that changes a declared requirement. They do not stop one that redefines `assertions` or acts outside option values. Review each reached block, the files it imports and the values it receives. A string that ends up in a shell script needs quoting there.
- **Secrets.** Put none in DSL files or `facts`. Nix copies flake sources and the resulting configuration into its store, where every local user can read them.

## Work on Purposes

```sh
nix run . -- examples/purposes.dsl
nix flake check
```

`nix flake check` runs these checks.

| Check | What it covers |
| --- | --- |
| `laws` | The laws of the join and the Galois connection, the answers of `why` and `remove`, and the diagnostics |
| `conformance` | The [shared cases](spec/cases.json) |
| `cli` | The command line, with `--flake` on a small configuration |
| `backend` | The modules for machines and homes |
| `no-ifd` | `laws` and `backend` evaluate with IFD disabled |

[AGENTS.md](AGENTS.md) explains which file implements which part of the model,
and which features the DSL excludes.
