{ pkgs, compile }:
let
  inherit (pkgs) lib;
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  sorted = lib.sort lib.lessThan;

  list =
    type:
    lib.mkOption {
      type = lib.types.listOf type;
      default = [ ];
    };
  scope = {
    fonts = list lib.types.str;
    packages = list lib.types.package;
    log = list lib.types.str;
    bluetooth = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };
    sysctl = lib.mkOption {
      type = lib.types.attrsOf lib.types.int;
      default = { };
    };
  };
  assertions = list lib.types.attrs;
  # A system whose homes are submodules, like Home Manager's NixOS module.
  systemFor =
    target: modules:
    lib.evalModules {
      specialArgs.pkgs = target;
      modules = modules ++ [
        {
          options = {
            inherit assertions;
            test = scope;
            users.users = lib.mkOption {
              type = lib.types.attrsOf (lib.types.submodule { options.extraGroups = list lib.types.str; });
              default = { };
            };
            home-manager.users = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submoduleWith {
                  specialArgs.pkgs = target;
                  modules = [ { options.test = scope; } ];
                }
              );
              default = { };
            };
          };
        }
      ];
    };
  evaluateFor = target: modules: (systemFor target modules).config;
  evaluate = evaluateFor pkgs;
  # A home that is evaluated on its own.
  evaluateHome =
    modules:
    (lib.evalModules {
      specialArgs = {
        inherit pkgs;
        name = "alice";
      };
      modules = modules ++ [
        {
          options = {
            inherit assertions;
            test = scope;
          };
        }
      ];
    }).config;
  passes = config: builtins.all (a: a.assertion) config.assertions;
  failures = config: map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);

  backend = compile { from = [ ./backend ]; };
  office = evaluate [ (backend.nixos "office") ];
  # The package set of the target, not of the compiler, resolves references.
  otherTarget = evaluateFor (
    pkgs
    // {
      hello = pkgs.git;
      git = pkgs.hello;
    }
  ) [ (backend.nixos "office") ];
  studio = evaluate [ (backend.nixos "studio") ];
  stage = evaluate [ (backend.nixos "stage") ];
  overridden = evaluate [ (backend.nixos "overridden") ];

  # Which files an unsafe block can reach.
  logOf = machine: from: sorted (evaluate [ ((compile { inherit from; }).nixos machine) ]).test.log;
  probe = logOf "lab";
  studioLog = logOf "studio";

  # A source tree in a store object of its own, as from another flake input. Its
  # rules.dsl and shared/relative.nix have the same relative paths as ours.
  foreignTree =
    /.
    + builtins.unsafeDiscardStringContext (
      builtins.path {
        path = ./foreign;
        name = "purposes-foreign";
      }
    );
  visitorLog = logOf "visitor";

  # Lists keep their order and types. A string stays data, whatever it spells in
  # Nix or in a shell.
  payload = [
    "\"; \${throw \"interpolated\"} ''\\ $(false) `false`"
    1
    "1"
    true
    [ "a" ]
  ];
  scoped = compile {
    from = [ ./scopes ];
    facts = { inherit payload; };
  };
  machine = name: evaluate [ (scoped.nixos name) ];
  family = machine "family";
  merged = machine "merged";
  notices = machine "notices";
  labels = machine "labels";
  forcedHome = machine "overridden";
  badges = machine "badges";
  badgesHome = evaluateHome [ (scoped.standalone "badges" "alice") ];

  sourceOf = text: builtins.unsafeDiscardStringContext (builtins.toFile "case.dsl" text);
  # One rule for machine m and user alice, from the given clauses.
  program =
    clauses:
    compile {
      from =
        /.
        + sourceOf ''
          case(m, u) <= {
            ${clauses}
          }
          select { case(m, alice) }
        '';
    };
  fence = code: "```nix\n${code}\n```";

  workstation =
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        ((import ../examples/users.nix { inherit compile; }).nixos "workstation")
        {
          options = {
            inherit assertions;
            programs = lib.mkOption { type = lib.types.attrs; };
            virtualisation = lib.mkOption { type = lib.types.attrs; };
            users.users = lib.mkOption { type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything); };
            home-manager.users = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submoduleWith {
                  specialArgs = { inherit pkgs; };
                  modules = [ { _module.freeformType = lib.types.attrsOf lib.types.anything; } ];
                }
              );
            };
          };
        }
      ];
    }).config;

  worldWith =
    server:
    compile {
      from = [ ./world ];
      facts = {
        address.server = server;
      };
    };
  world = worldWith "builder";
  client = evaluate [ (world.nixos "client") ];
  server = evaluate [ (world.nixos "server") ];
  mac = evaluateHome [ (world.standalone "mac" "alice") ];
in
# An exact list keeps its order and repetitions, and the assertions see a change.
assert
  office.test.fonts == [
    "a"
    "b"
    "a"
  ];
assert
  office.test.packages == [
    pkgs.hello
    pkgs.git
  ];
assert passes office;
assert
  !(passes (evaluate [
    (backend.nixos "office")
    {
      test.fonts = lib.mkForce [
        "a"
        "a"
        "b"
      ];
    }
  ]));
assert
  otherTarget.test.packages == [
    pkgs.git
    pkgs.hello
  ];
assert passes otherTarget;

# Rules that share a definition place it once, and it keeps its relative imports.
assert
  sorted studio.test.log == [
    "audio"
    "bluetooth"
    "relative"
  ];
assert
  sorted studio.test.fonts == [
    "a"
    "z"
  ];
assert studio.test.bluetooth && passes studio;
# Two blocks are two definitions, even with equal text. The module system still
# includes the path that both import once.
assert
  sorted stage.test.log == [
    "audio"
    "audio"
    "relative"
  ];
# The assertions check the value after an unsafe module has changed it.
assert
  overridden.test.fonts == [
    "a"
    "b"
  ];
assert overridden.test.log == [ "forced" ];
assert !(passes overridden);

# Only files that from covers are available, and none is imported by itself.
assert probe [ ./backend/audio/probe.dsl ] == [ "absent" ];
assert
  probe [
    ./backend/audio/probe.dsl
    ./backend/audio/neighbour.nix
  ] == [ "present" ];
assert probe [ ./backend ] == [ "present" ];
assert
  studioLog [
    ./backend/shared/relative.nix
    ./backend/audio/audio.nix
    ./backend/audio/audio.dsl
    ./backend/rules.dsl
  ] == sorted studio.test.log;
# Paths that overlap contribute each file once.
assert
  studioLog [
    ./backend/rules.dsl
    ./backend/audio
    ./backend
    ./backend/audio/audio.dsl
  ] == sorted studio.test.log;
assert fails (compile {
  from = [ ./missing ];
});
# Relative paths in a block start at its DSL file, in every form that Nix has for
# them. Text in a string or a comment that looks like a path stays as it is.
assert
  logOf "box" [
    (./paths + "/a b/paths.dsl")
    (./paths + "/a b/sub")
    ./paths/shared
  ] == sorted [
    "one"
    "one"
    "one"
    "one"
    "./sub/one.txt one \$\${./x} \${./x} world"
    "../shared \${./x} '' two"
    "2"
    "isolated"
    "context"
    "path"
    "module"
  ];
# A link is refused as a DSL file and as a file that a block imports.
assert fails (compile {
  from = [ ./links/source ];
});
assert fails (compile {
  from = [ ./links/module ];
});

# Trees share one namespace, but each keeps its own files.
assert
  visitorLog [
    foreignTree
    ./backend
  ] == [
    "audio"
    "bluetooth"
    "foreign"
    "relative"
  ];
assert
  visitorLog [
    ./backend
    foreignTree
  ] == visitorLog [
    foreignTree
    ./backend
  ];

# Each user reaches their own home, and shared system modules apply once.
assert family.home-manager.users.alice.test.fonts == [ "a" ];
assert family.home-manager.users.bob.test.fonts == [ "b" ];
# greet and greet_home hold separate blocks.
assert
  family.home-manager.users.alice.test.log == [
    "home of alice"
    "home of alice"
  ];
assert family.home-manager.users.bob.test.log == [ "home of bob" ];
assert builtins.elem pkgs.hello family.home-manager.users.alice.test.packages;
assert !(builtins.elem pkgs.hello family.home-manager.users.bob.test.packages);
assert family.test.log == [ "system" ];
assert family.test.bluetooth;
# A requirement and an unsafe block for an account meet at one option.
assert
  sorted family.users.users.alice.extraGroups == [
    "audio"
    "video"
  ];
assert !(family.users.users ? bob);
assert passes family;

# Requirements combine at their concrete paths, also from two different keys.
assert
  merged.test.fonts == [
    "a"
    "b"
  ];
assert merged.users.users.alice.extraGroups == [ "audio" ];
assert passes merged;
assert forcedHome.home-manager.users.alice.test.fonts == [ "b" ];
assert !(passes forcedHome);
assert
  sorted labels.home-manager.users.alice.test.fonts == [
    "alice"
    "shared"
  ];
assert
  sorted labels.home-manager.users.bob.test.fonts == [
    "bob"
    "shared"
  ];

# One block at one destination applies once per distinct list of values. A file
# that its code imports by path still applies once.
assert
  sorted notices.test.log == [
    "announce alice"
    "announce bob"
    "common"
  ];
# Values arrive in order, with their types, and before the module arguments.
assert
  sorted badges.home-manager.users.alice.test.log == [
    ''a of ["alice",2] in alice''
    ''b of ["alice",2] in alice''
    "common"
  ];
assert (machine "recorder").test.log == [ (builtins.toJSON payload) ];

# A standalone home receives the modules it would receive inside its machine.
assert sorted badgesHome.test.log == sorted badges.home-manager.users.alice.test.log;
assert !(passes (evaluateHome [ (scoped.standalone "overridden" "alice") ]));
# An unsafe block for the system alone is enough to refuse one.
assert fails (evaluateHome [ (scoped.standalone "notices" "alice") ]).test.log;

# A requirement needs a known scope, an option and the arguments of its scope.
assert !fails (program "nixos.test.bluetooth(m) = true, home.test.bluetooth(m, u) = true");
assert builtins.all (clauses: fails (program clauses)) [
  "custom.test.bluetooth(m) = true"
  "custom.test.bluetooth(m, u) = true"
  "nixos(m) = true"
  ''nixos.test.bluetooth("") = true''
  "nixos.test.bluetooth(m, u) = true"
  "home.test.bluetooth(m) = true"
];
# So does an unsafe block, except that it names no option.
assert
  !fails (
    program "nixos.unsafe(m) ${fence "{ }"}, home.unsafe(m, u) ${fence "{ }"}, account.unsafe(m, u) ${fence "{ }"}"
  );
assert builtins.all (clause: fails (program "${clause} ${fence "{ }"}")) [
  "custom.unsafe(m)"
  "custom.unsafe(m, u)"
  ''nixos.unsafe("")''
  "nixos.unsafe(1)"
  "home.unsafe(m)"
  ''home.unsafe(m, "")''
  "home.unsafe(m, [u])"
  "account.unsafe(m)"
];
# A quoted component is one attribute, and the assertions find it again.
assert
  let
    plan = program ''nixos.test.sysctl."vm.swappiness"(m) = 180'';
    change.test.sysctl."vm.swappiness" = lib.mkForce 60;
    swapping = evaluate [ (plan.nixos "m") ];
  in
  swapping.test.sysctl == {
    "vm.swappiness" = 180;
  }
  && passes swapping
  && !(passes (evaluate [
    (plan.nixos "m")
    change
  ]));
# Values conflict at one key, or at the option that two keys share.
assert builtins.all (clauses: fails (program clauses)) [
  ''nixos.test.fonts(m) = ["a"], nixos.test.fonts(m) = ["b"]''
  ''nixos.test.fonts(m) = ["a"], nixos.test.fonts(m) has "b"''
  ''nixos.test.sysctl.a(m) = 1, nixos.test.sysctl."a"(m) = 2''
  ''account.extraGroups(m, u) has "a", nixos.users.users.alice.extraGroups(m) = ["b"]''
];
# A block takes no package reference, and it must accept all of its values.
assert fails (program "nixos.unsafe(m, [pkgs.hello]) ${fence "packages: { }"}");
assert fails
  (evaluate [
    ((program "nixos.unsafe(m, 1) ${fence "{ }"}").nixos "m")
  ]).test.log;

# Only plain values and nested attribute sets of them can be facts.
assert builtins.all
  (
    value:
    fails (compile {
      from = [ ];
      facts.address.server = value;
    })
  )
  [
    null
    1.5
    ./scopes
    pkgs.hello
    "${pkgs.hello}"
    [ "${pkgs.hello}" ]
    [ { } ]
    (x: x)
  ];

# Without a selection or without sources, every module is empty.
assert builtins.all
  (
    from:
    let
      plan = compile { inherit from; };
      system = evaluate [ (plan.nixos "desktop") ];
    in
    system.assertions == [ ]
    && system.home-manager.users == { }
    && (evaluateHome [ (plan.standalone "desktop" "alice") ]).assertions == [ ]
  )
  [
    [ ]
    [ ./scopes/common.nix ]
    [ ../templates/nixos/props ]
  ];

# The example gives each user what their own calls ask for.
assert workstation.virtualisation.podman.enable;
assert workstation.users.users.alice.extraGroups == [ "podman" ];
assert !(workstation.users.users.bob ? extraGroups);
assert workstation.users.users.alice.linger && workstation.users.users.bob.linger;
assert workstation.home-manager.users.bob.programs.zsh.enable;
assert workstation.home-manager.users.alice.programs.git.settings.user.name == "alice";
assert workstation.home-manager.users.bob.programs.git.settings.user.name == "bob";
assert
  workstation.home-manager.users.alice.programs.neovim.plugins == [ pkgs.vimPlugins.telescope-nvim ];
assert !(workstation.home-manager.users.bob.programs ? neovim);
assert passes workstation;

# One call can configure two machines, and each receives only its own part.
assert
  sorted client.test.fonts == [
    "a"
    "builder"
  ];
assert !client.test.bluetooth;
assert passes client;
assert server.test.bluetooth;
assert server.test.fonts == [ ] && server.test.log == [ ];
assert server.home-manager.users == { } && server.users.users == { };
assert passes server;

# Homes on one machine stay apart. An unsafe block for a system takes the values
# after the machine, and one for a home takes none.
assert
  builtins.attrNames client.home-manager.users == [
    "alice"
    "bob"
  ];
assert client.home-manager.users.bob.test.fonts == [ "b" ];
assert client.home-manager.users.alice.test.log == [ "home of alice" ];
assert client.home-manager.users.bob.test.log == [ "home of bob" ];
assert
  sorted client.test.log == [
    "alice"
    "bob"
  ];
assert client.users.users.alice.extraGroups == [ "wheel" ];
assert !(client.users.users ? bob);

# The assertions cover the merged values of the system, its accounts and homes.
assert builtins.all
  (
    change:
    !(passes (evaluate [
      (world.nixos "client")
      change
    ]))
  )
  [
    { test.fonts = lib.mkForce [ "a" ]; }
    { users.users.alice.extraGroups = lib.mkForce [ ]; }
    { home-manager.users.bob.test.fonts = lib.mkForce [ ]; }
  ];

# A failed assertion names the rules whose demand no longer holds, in every scope.
assert
  failures (evaluate [
    (world.nixos "client")
    {
      test.fonts = lib.mkForce [ "a" ];
      users.users.alice.extraGroups = lib.mkForce [ ];
      home-manager.users.bob.test.fonts = lib.mkForce [ ];
    }
  ]) == [
    "purposes: home-manager.users.bob.test.fonts failed member (from tagged at ${toString ./world/rules.dsl}:22:1)"
    "purposes: test.fonts failed member (from use at ${toString ./world/rules.dsl}:15:1)"
    "purposes: users.users.alice.extraGroups failed member (from admin at ${toString ./world/rules.dsl}:21:1)"
  ];
assert
  failures forcedHome == [
    "purposes: home-manager.users.alice.test.fonts failed set (from font at ${toString ./scopes/rules.dsl}:6:1)"
  ];
assert
  failures (evaluateHome [ (scoped.standalone "overridden" "alice") ]) == [
    "purposes: test.fonts failed set (from font at ${toString ./scopes/rules.dsl}:6:1)"
  ];
# Two rules that agree on an exact list define it once, and both demand it. The
# module system attributes the definition to the first.
assert
  let
    source = sourceOf ''
      one(m) <= { nixos.test.fonts(m) = ["a", "b"] }
      two(m) <= { nixos.test.fonts(m) = ["a", "b"] }
      part(m) <= { "b" in nixos.test.fonts(m) }
      select { one(m), two(m), part(m) }
    '';
    plan = compile { from = /. + source; };
    system = systemFor pkgs [ (plan.nixos "m") ];
  in
  system.options.test.fonts.files == [ "${source}:1:1" ]
  &&
    system.config.test.fonts == [
      "a"
      "b"
    ]
  && passes system.config
  &&
    failures (evaluate [
      (plan.nixos "m")
      { test.fonts = lib.mkForce [ "b" ]; }
    ]) == [ "purposes: test.fonts failed set (from one at ${source}:1:1, two at ${source}:2:1)" ];
# The definitions that reach a home carry their place in the DSL too.
assert
  sorted (systemFor pkgs [ (scoped.nixos "overridden") ]).options.home-manager.users.files == [
    "${toString ./scopes/rules.dsl}:27:21"
    "${toString ./scopes/rules.dsl}:6:1"
  ];

# A home and the option that embeds it are one path, where requirements combine
# or conflict. Only the value from Nix differs between the two worlds.
assert client.home-manager.users.alice.test.fonts == [ "builder" ];
assert fails (worldWith "other");

# A standalone home cannot leave requirements of its machine unapplied, whether
# they concern the system or another home. Other machines do not matter.
assert mac.test.log == [ "home of alice" ];
assert mac.test.bluetooth && passes mac;
assert fails (evaluateHome [ (world.standalone "client" "alice") ]).test.log;
assert fails (evaluateHome [ (world.standalone "laptop" "alice") ]).test.log;
pkgs.runCommand "purposes-backend" { } "touch $out"
