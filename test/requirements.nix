{
  pkgs,
  compile,
  publicRequirements,
  requirementsCheck,
}:
let
  inherit (pkgs) lib;
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  fact = op: path: value: { inherit op path value; };
  plan =
    select:
    compile {
      from = [ ./backend ];
      inherit select;
    };
  user = plan [ "user" ];
  bluetooth = plan [ "bluetooth" ];
  empty = plan [ ];
  # What a home that is managed apart from the system asks of it.
  home = compile {
    from = [ ./mapped ];
    select = [
      "tools"
      ''join("audio")''
    ];
    args = {
      system.path = [ ];
      account.path = [
        "test"
        "accounts"
        "alice"
      ];
      hm.path = [
        "home-manager"
        "users"
        "alice"
      ];
    };
    localRoot = [
      "home-manager"
      "users"
      "alice"
    ];
  };
  publish = facts: paths: (publicRequirements { inherit facts paths; }).facts;
  secret = [
    "test"
    "secret"
  ];
  log = value: {
    op = "member";
    path = "test.log";
    inherit value;
  };
  check = facts: requirementsCheck { inherit pkgs facts; };
  option = [
    "test"
    "option"
  ];
  checks = {
    empty = requirementsCheck {
      pkgs = {
        inherit (pkgs) writeShellScript;
      };
      facts = [ ];
    };
    true = check [ (fact "set" option true) ];
    one = check [ (fact "set" option 1) ];
    text = check [ (fact "set" option "é\"\\\n😀") ];
    list = check [
      (fact "set" option [
        "a"
        "b"
      ])
    ];
    member = check [ (fact "member" option 1) ];
    both = check [
      (fact "set" [ "a" "x" ] true)
      (fact "member" [ "a" "y" ] 3)
    ];
    external = check home.external;
    published = check (
      builtins.filter (
        f:
        f.path != [
          "test"
          "packages"
        ]
      ) user.facts
    );
    manifest = pkgs.writeText "requirements.json" (
      builtins.toJSON (publicRequirements {
        inherit (user) facts;
        paths = [
          "test.bluetooth"
          "test.log"
          "test.fonts"
        ];
      })
    );
  };
  misspelled = pkgs.testers.testBuildFailure (check [ (fact "set" [ "not a name" ] true) ]);
in
# Facts are grouped by path. Members follow the calls, not their values, and no fact repeats.
assert
  user.facts == [
    (fact "set" [ "test" "bluetooth" ] true)
    (fact "set" [ "test" "fonts" ] [ "a" "b" "a" ])
    (fact "member" [ "test" "log" ] "b")
    (fact "member" [ "test" "log" ] "z")
    (fact "member" [ "test" "log" ] "m")
    (fact "set"
      [ "test" "packages" ]
      [
        { ref = "pkgs.hello"; }
        { ref = "pkgs.git"; }
      ]
    )
  ];
assert
  user.selected == [
    "editor"
    "shared"
    "user"
  ];
# An unsafe module is not a fact.
assert
  bluetooth.facts == [
    (fact "set" [ "test" "bluetooth" ] true)
    (fact "member" [ "test" "fonts" ] "a")
  ];
assert bluetooth.selected == [ "bluetooth" ];
assert empty.facts == [ ] && empty.selected == [ ];
# The facts of the home itself, such as its packages, stay out.
assert
  lib.sort (a: b: a.path < b.path) (
    publish home.external [
      "test.bluetooth"
      "test.accounts.alice.groups"
    ]
  ) == [
    {
      op = "member";
      path = "test.accounts.alice.groups";
      value = "audio";
    }
    {
      op = "set";
      path = "test.bluetooth";
      value = true;
    }
  ];
assert builtins.length home.external == 2;
# Only the exact listed paths are published.
assert
  publicRequirements { inherit (user) facts; } == {
    version = 1;
    facts = [ ];
  };
assert
  publish user.facts [
    "test"
    "test.lo"
    "test.log.x"
  ] == [ ];
assert
  publish user.facts [ "test.log" ] == map log [
    "b"
    "z"
    "m"
  ];
assert publish [ (fact "set" secret (throw "read a private value")) ] [ "test.log" ] == [ ];
assert
  publish [ (fact "set" secret true // { source = "private"; }) ] [ "test.secret" ] == [
    {
      op = "set";
      path = "test.secret";
      value = true;
    }
  ];
assert fails (publish user.facts [ "test.packages" ]);
assert fails (publish user.facts "test.log");
assert builtins.all (value: fails (publish [ (fact "set" secret value) ] [ "test.secret" ])) [
  null
  1.5
  { a = 1; }
  [ [ { ref = "pkgs.git"; } ] ]
  "${pkgs.hello}"
];
assert fails (publish [ (fact "unsafe" secret true) ] [ "test.secret" ]);
assert fails (publish [ (fact "set" [ "test.secret" ] true) ] [ "test.secret" ]);
assert fails (
  publish
    [
      (fact "set" secret true)
      (fact "set" secret 1)
    ]
    [ "test.secret" ]
);
assert fails (check user.facts).drvPath;
assert fails
  (check [
    (fact "set" secret [ 1 ])
    (fact "member" secret 2)
  ]).drvPath;
pkgs.runCommand "purposes-requirements" { } ''
  ${pkgs.python3}/bin/python ${./requirements.py} ${pkgs.writeText "checks.json" (builtins.toJSON checks)}
  grep -q 'path must be a dotted option path' ${misspelled}/testBuildFailure.log
  touch "$out"
''
