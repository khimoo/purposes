{ pkgs, compile }:
let
  inherit (pkgs) lib;
  plan =
    roots:
    compile {
      inherit pkgs roots;
      src = ./backend.dsl;
    };
  selected = plan [
    "editor"
    "desktop"
  ];
  evaluate =
    extra:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        selected.module
        {
          options = {
            assertions = lib.mkOption { type = lib.types.listOf lib.types.attrs; };
            test.fonts = lib.mkOption { type = lib.types.listOf lib.types.str; };
            test.packages = lib.mkOption { type = lib.types.listOf lib.types.package; };
          };
        }
        extra
      ];
    }).config;
  good = evaluate { };
  changed = evaluate {
    test.fonts = lib.mkForce [
      "a"
      "a"
      "b"
    ];
  };
in
assert selected.assumptions == [ "display" ];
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
assert builtins.all (a: a.assertion) good.assertions;
assert builtins.any (a: !a.assertion) changed.assertions;
assert
  !(builtins.tryEval (plan [
    "editor"
    "other"
  ])).success;
pkgs.runCommand "purposes-backend" { } "touch $out"
