{ pkgs, compile }:
let
  inherit (pkgs) lib;
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  rejected = plan: fails { inherit (plan) facts module; };
  count = value: lib.count (x: x == value);
  sorted = lib.sort lib.lessThan;
  fact = op: path: value: { inherit op path value; };

  scope =
    let
      list =
        type:
        lib.mkOption {
          type = lib.types.listOf type;
          default = [ ];
        };
    in
    {
      fonts = list lib.types.str;
      packages = list lib.types.package;
      log = list lib.types.str;
      bluetooth = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
    };
  assertions = lib.mkOption {
    type = lib.types.listOf lib.types.attrs;
    default = [ ];
  };
  # A system whose homes are submodules, like Home Manager's NixOS module.
  evaluateFor =
    target: modules:
    (lib.evalModules {
      specialArgs.pkgs = target;
      modules = modules ++ [
        {
          options = {
            inherit assertions;
            test = scope // {
              accounts = lib.mkOption {
                type = lib.types.attrsOf (
                  lib.types.submodule {
                    options.groups = lib.mkOption {
                      type = lib.types.listOf lib.types.str;
                      default = [ ];
                    };
                  }
                );
                default = { };
              };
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
    }).config;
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

  plan =
    select:
    compile {
      from = [ ./backend ];
      inherit select;
    };
  desktop = plan [
    "editor"
    "desktop"
  ];
  good = evaluate [ desktop.module ];
  changed = evaluate [
    desktop.module
    {
      test.fonts = lib.mkForce [
        "a"
        "a"
        "b"
      ];
    }
  ];
  # The package set of the target, not of the compiler, resolves references.
  otherTarget = evaluateFor (
    pkgs
    // {
      hello = pkgs.git;
      git = pkgs.hello;
    }
  ) [ desktop.module ];
  mixer = plan [
    "mixer"
    "audio"
  ];
  mixed = evaluate [ mixer.module ];
  audioRecord = lib.findFirst (
    u: lib.hasInfix "import ./audio.nix" u.code
  ) (throw "no record for audio.nix") mixer.unsafe;
  twice = plan [ "twice" ];
  twiceConfig = evaluate [ twice.module ];
  forced = evaluate [ (plan [ "forced" ]).module ];

  # Which files an unsafe block can reach.
  probe =
    from:
    (evaluate [
      (compile {
        inherit from;
        select = [ "probe" ];
      }).module
    ]).test.log;
  explicit = compile {
    from = [
      ./backend/shared/relative.nix
      ./backend/audio/audio.nix
      ./backend/audio/audio.dsl
      ./backend/rules.dsl
    ];
    select = [ "audio" ];
  };
  overlapping = compile {
    from = [
      ./backend/rules.dsl
      ./backend/audio
      ./backend
      ./backend/audio/audio.dsl
    ];
    select = [
      "audio"
      "mixer"
    ];
  };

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
  foreign =
    from:
    compile {
      inherit from;
      select = [
        "foreign"
        "audio"
      ];
    };
  foreignFirst = foreign [
    foreignTree
    ./backend
  ];
  foreignLast = foreign [
    ./backend
    foreignTree
  ];
  foreignConfig = evaluate [ foreignFirst.module ];

  home = name: [
    "home-manager"
    "users"
    name
  ];
  argsOf = name: {
    user = name;
    system.path = [ ];
    account.path = [
      "test"
      "accounts"
      name
    ];
    hm.path = home name;
  };
  as = name: select: {
    inherit select;
    args = argsOf name;
  };
  mapped =
    selections:
    compile {
      from = [ ./mapped ];
      inherit selections;
    };
  two = mapped [
    (as "alice" [
      "greet"
      "greet_home"
      ''font("a")''
      ''join("audio")''
    ])
    (as "bob" [
      "greet"
      ''font("b")''
    ])
  ];
  twoConfig = evaluate [ two.module ];
  twoHomes = twoConfig.home-manager.users;
  # The list comes from one selection and its members from others.
  merged = evaluate [
    (mapped [
      (as "alice" [ ''system_font("b")'' ])
      (as "bob" [ "system_fonts" ])
      (as "carol" [ ''system_font("b")'' ])
    ]).module
  ];
  # A variable and a literal path can lead to one option.
  aliased = evaluate [
    (mapped [
      (as "alice" [ ''join("audio")'' ])
      (as "bob" [ ''alice_groups("audio")'' ])
    ]).module
  ];
  forcedHome = evaluate [ (mapped [ (as "alice" [ "forced_home" ]) ]).module ];
  partlyEmpty = mapped [
    (as "alice" [ ])
    (as "bob" [ "tools" ])
  ];

  # Values distinguish uses of one block at one destination.
  announced = mapped [
    (as "alice" [
      "announce_twice"
      "badges"
    ])
    (as "bob" [ "announce" ])
    (as "alice" [
      "announce"
      ''badge("b")''
    ])
  ];
  announcedConfig = evaluate [ announced.module ];
  labelled = evaluate [
    (mapped [
      (as "alice" [ "labels" ])
      (as "bob" [ "labels" ])
    ]).module
  ];
  # A value stays data, whatever it spells in Nix.
  hostile = "\"; \${throw \"interpolated\"} ''\\";
  quoted = compile {
    from = [ ./mapped ];
    select = [ "announce" ];
    args.user = hostile;
  };
  withArgs =
    args:
    compile {
      from = [ ./mapped ];
      select = [ "announce" ];
      inherit args;
    };

  standalone =
    select:
    compile {
      from = [ ./mapped ];
      inherit select;
      args = argsOf "alice";
      localRoot = home "alice";
    };
  alone = standalone [
    "greet_home"
    ''join("audio")''
  ];
  aloneConfig = evaluateHome [ alone.module ];

  users = import ../examples/users.nix { inherit compile; };
in
assert desktop.unsafe == [ ];
assert
  desktop.selected == [
    "desktop"
    "editor"
  ];
assert builtins.length desktop.plans == 1;
assert
  good.test.fonts == [
    "a"
    "b"
    "a"
  ];
assert
  good.test.packages == [
    pkgs.hello
    pkgs.git
  ];
assert passes good;
assert !(passes changed);
assert
  otherTarget.test.packages == [
    pkgs.git
    pkgs.hello
  ];
assert passes otherTarget;
assert rejected (plan [
  "editor"
  "other"
]);

# Rules that share a definition place it once, and it keeps its relative imports.
assert
  sorted mixed.test.log == [
    "audio"
    "bluetooth"
    "relative"
  ];
assert
  sorted mixed.test.fonts == [
    "a"
    "z"
  ];
assert mixed.test.bluetooth && passes mixed;
assert builtins.length mixer.unsafe == 2;
assert audioRecord.path == [ ];
assert baseNameOf audioRecord.file == "audio.dsl";
assert builtins.isInt audioRecord.line && builtins.isInt audioRecord.column;
assert
  sorted (evaluate [ audioRecord.module ]).test.log == [
    "audio"
    "relative"
  ];
# Two blocks are two definitions, even with equal text. The module system still
# includes the path that both import once.
assert builtins.length twice.unsafe == 2;
assert count "audio" twiceConfig.test.log == 2;
assert count "relative" twiceConfig.test.log == 1;
# The assertions check the value after an unsafe module has changed it.
assert
  forced.test.fonts == [
    "a"
    "b"
  ];
assert forced.test.log == [ "forced" ];
assert !(passes forced);

# Only files that from covers are available, and none is imported by itself.
assert probe [ ./backend/audio/probe.dsl ] == [ "absent" ];
assert
  probe [
    ./backend/audio/probe.dsl
    ./backend/audio/neighbour.nix
  ] == [ "present" ];
assert probe [ ./backend ] == [ "present" ];
assert
  sorted (evaluate [ explicit.module ]).test.log == [
    "audio"
    "bluetooth"
    "relative"
  ];
assert overlapping.facts == mixer.facts;
assert builtins.length overlapping.unsafe == builtins.length mixer.unsafe;
assert sorted (evaluate [ overlapping.module ]).test.log == sorted mixed.test.log;
assert rejected (compile {
  from = [ ./missing ];
  select = [ "editor" ];
});
assert rejected (compile {
  from = [ ./links/source ];
  select = [ "linked" ];
});

# Trees share one namespace, but each keeps its own files.
assert
  sorted foreignConfig.test.log == [
    "audio"
    "bluetooth"
    "foreign"
    "relative"
  ];
assert
  sorted (evaluate [ foreignLast.module ]).test.log == sorted foreignConfig.test.log;

# Each selection reaches its own home, and shared system modules apply once.
assert twoHomes.alice.test.fonts == [ "a" ];
assert twoHomes.bob.test.fonts == [ "b" ];
# greet and greet_home hold separate blocks.
assert
  twoHomes.alice.test.log == [
    "home of alice"
    "home of alice"
  ];
assert twoHomes.bob.test.log == [ "home of bob" ];
assert builtins.elem pkgs.hello twoHomes.alice.test.packages;
assert !(builtins.elem pkgs.hello twoHomes.bob.test.packages);
assert twoConfig.test.log == [ "system" ];
assert twoConfig.test.bluetooth;
assert twoConfig.test.accounts.alice.groups == [ "audio" ];
assert !(twoConfig.test.accounts ? bob);
assert passes twoConfig;
assert builtins.elem (fact "set" (home "bob" ++ [
  "test"
  "fonts"
]) [ "b" ]) two.facts;
assert builtins.length (builtins.filter (u: u.path == [ ]) two.unsafe) == 1;
assert builtins.length (builtins.filter (u: u.path == home "alice") two.unsafe) == 2;
assert builtins.length (builtins.filter (u: u.path == home "bob") two.unsafe) == 1;
assert
  two.selected == [
    "font"
    "greet"
    "greet_home"
    "join"
    "tools"
  ];
assert
  map (p: p.selected) two.plans == [
    [
      "font"
      "greet"
      "greet_home"
      "join"
      "tools"
    ]
    [
      "font"
      "greet"
    ]
  ];
assert
  map (p: sorted (map (node: node.call.name) p.report.nodes)) two.plans
  == map (p: p.selected) two.plans;

# Requirements combine, and conflict, at their concrete paths.
assert
  merged.test.fonts == [
    "a"
    "b"
  ];
assert passes merged;
assert aliased.test.accounts.alice.groups == [ "audio" ];
assert passes aliased;
assert rejected (mapped [
  (as "alice" [ ''system_font("c")'' ])
  (as "bob" [ "system_fonts" ])
]);
assert rejected (mapped [
  (as "alice" [ ''join("audio")'' ])
  (as "bob" [ ''alice_groups("video")'' ])
]);
assert rejected (mapped [
  (as "alice" [ ''font("a")'' ])
  (as "alice" [ ''font("b")'' ])
]);
assert forcedHome.home-manager.users.alice.test.fonts == [ "b" ];
assert !(passes forcedHome);
assert rejected (compile {
  from = [ ./backend ];
  select = [ "editor" ];
  selections = [ ];
});

# One block at one destination applies once per distinct list of values. A file
# that its code imports by path still applies once.
assert
  sorted announcedConfig.test.log == [
    "announce alice"
    "announce bob"
    "common"
  ];
assert
  map (u: u.args) (builtins.filter (u: u.path == [ ]) announced.unsafe) == [
    [ "alice" ]
    [ "bob" ]
  ];
# The report tells which variables each call needs, with those of its callees.
assert
  (lib.findFirst (n: n.call.name == "badges") null (builtins.head announced.plans).report.nodes).required
  == {
    hm = "Path";
    user = "Value";
  };
# Values arrive in order, with their types, and before the module arguments.
assert
  sorted announcedConfig.home-manager.users.alice.test.log == [
    ''a of ["alice",2] in alice''
    ''b of ["alice",2] in alice''
    "common"
  ];
assert
  sorted (evaluate (map (u: u.module) (builtins.filter (u: u.path == [ ]) announced.unsafe))).test.log
  == sorted announcedConfig.test.log;
assert
  sorted (evaluate [ quoted.module ]).test.log == [
    "announce ${hostile}"
    "common"
  ];
assert
  sorted labelled.home-manager.users.alice.test.fonts == [
    "alice"
    "shared"
  ];
assert
  sorted labelled.home-manager.users.bob.test.fonts == [
    "bob"
    "shared"
  ];
assert rejected (mapped [
  (as "alice" [ "owner" ])
  (as "bob" [ "owner" ])
]);
assert (evaluate [ (mapped [ (as "bob" [ "owner" ]) ]).module ]).test.fonts == [ "bob" ];
assert rejected (mapped [ (as "alice" [ "package_argument" ]) ]);
assert rejected (mapped [ (as "alice" [ "too_many" ]) ]);

# Only plain values and paths can fill a variable.
assert builtins.all
  (
    value:
    rejected (withArgs {
      user = "alice";
      other = value;
    })
  )
  [
    null
    1.5
    ./mapped
    pkgs.hello
    "${pkgs.hello}"
    (x: x)
    { ref = "pkgs.hello"; }
    [ { path = [ ]; } ]
    [ "${pkgs.hello}" ]
    { path = "test"; }
    { path = [ "" ]; }
    { path = [ 1 ]; }
    {
      path = [ ];
      extra = true;
    }
  ];
assert
  !rejected (withArgs {
    user = "alice";
    other = [
      1
      true
      [ "a" ]
    ];
  });
assert rejected (compile {
  from = [ ./mapped ];
  selections = [ (as "alice" [ "announce" ]) ];
  args.user = "bob";
});

# A standalone home applies what lies below localRoot and hands over the rest.
assert aloneConfig.test.log == [ "home of alice" ];
assert aloneConfig.test.fonts == [ "a" ];
assert builtins.elem pkgs.hello aloneConfig.test.packages;
assert passes aloneConfig;
assert !aloneConfig.test.bluetooth;
assert builtins.length alone.external == 2;
assert builtins.elem (fact "set" [ "test" "bluetooth" ] true) alone.external;
assert builtins.elem (fact "member" [ "test" "accounts" "alice" "groups" ] "audio") alone.external;
assert (standalone [ ''font("a")'' ]).external == [ ];
assert rejected (standalone [ "greet" ]);

# An empty selection reads no source and builds no compiler.
assert builtins.all
  (
    empty:
    empty.facts == [ ]
    && empty.selected == [ ]
    && empty.unsafe == [ ]
    && (evaluate [ empty.module ]).assertions == [ ]
  )
  [
    (compile {
      from = [ ./missing ];
      select = [ ];
      args = throw "read the values of an empty selection";
    })
    (compile {
      from = [ ./missing ];
      selections = [ ];
    })
    (compile {
      from = [ ./missing ];
      selections = [ (as "alice" [ ]) ];
    })
  ];
assert
  map (p: p.selected) partlyEmpty.plans == [
    [ ]
    [ "tools" ]
  ];
assert !((evaluate [ partlyEmpty.module ]).home-manager.users ? alice);

assert builtins.elem (fact "member" [ "users" "users" "alice" "extraGroups" ] "podman") users.facts;
assert builtins.elem (fact "set" (home "bob" ++ [ "programs" "zsh" "enable" ]) true) users.facts;
assert builtins.elem (fact "set" (home "bob" ++ [ "programs" "git" "settings" "user" "name" ]) "bob") users.facts;
assert
  map (u: { inherit (u) path args; }) users.unsafe == [
    {
      path = [ ];
      args = [ "alice" ];
    }
    {
      path = home "alice";
      args = [ ];
    }
    {
      path = [ ];
      args = [ "bob" ];
    }
  ];
pkgs.runCommand "purposes-backend" { } "touch $out"
