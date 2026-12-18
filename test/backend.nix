{ pkgs, compile }:
let
  inherit (pkgs) lib;
  files = {
    "bluetooth.nix" = ./unsafe/bluetooth.nix;
    "audio.nix" = ./unsafe/audio.nix;
    "forced.nix" = ./unsafe/forced.nix;
  };
  plan =
    roots: extra:
    compile (
      {
        inherit pkgs roots;
        src = ./backend.dsl;
      }
      // extra
    );
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  selected = plan [
    "editor"
    "desktop"
  ] { };
  evaluate =
    modules:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = modules ++ [
        {
          options = {
            assertions = lib.mkOption { type = lib.types.listOf lib.types.attrs; };
            test.fonts = lib.mkOption { type = lib.types.listOf lib.types.str; };
            test.packages = lib.mkOption { type = lib.types.listOf lib.types.package; };
            test.bluetooth = lib.mkOption { type = lib.types.bool; };
            test.log = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
          };
        }
      ];
    }).config;
  passes = config: builtins.all (a: a.assertion) config.assertions;
  unsafeValues = config: { inherit (config.test) log bluetooth fonts; };
  good = evaluate [ selected.module ];
  changed = evaluate [
    selected.module
    {
      test.fonts = lib.mkForce [
        "a"
        "a"
        "b"
      ];
    }
  ];
  mapped = plan [
    "audio"
    "bluetooth"
  ] { unsafe = files; };
  resolved = plan [ "audio" ] { unsafe = name: ./unsafe + "/${name}"; };
  wired = evaluate [ mapped.module ];
  # Inline modules have no shared key, so only the plan keeps them from repeating.
  inline = evaluate [
    (plan
      [
        "audio"
        "bluetooth"
      ]
      {
        unsafe = {
          "bluetooth.nix".test.log = [ "bluetooth" ];
          "audio.nix".test.log = [ "audio" ];
        };
      }
    ).module
  ];
  forced = evaluate [ (plan [ "forced" ] { unsafe = files; }).module ];
  # Path modules share a key, so two plans that name one file include it once.
  twoPlans = evaluate [
    (plan [ "bluetooth" ] { unsafe = files; }).module
    resolved.module
  ];
in
assert selected.assumptions == [ "display" ];
assert selected.unsafe == [ ];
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
assert fails (
  plan [
    "editor"
    "other"
  ] { }
);
assert
  mapped.unsafe == [
    "audio.nix"
    "bluetooth.nix"
  ];
assert mapped.assumptions == [ ];
assert
  lib.sort lib.lessThan wired.test.log == [
    "audio"
    "bluetooth"
  ];
assert wired.test.bluetooth;
assert
  lib.sort lib.lessThan inline.test.log == [
    "audio"
    "bluetooth"
  ];
assert
  lib.sort lib.lessThan wired.test.fonts == [
    "a"
    "z"
  ];
assert passes wired;
assert unsafeValues (evaluate [ resolved.module ]) == unsafeValues wired;
assert !(fails mapped.module);
assert
  lib.sort lib.lessThan twoPlans.test.log == [
    "audio"
    "bluetooth"
  ];
assert
  forced.test.fonts == [
    "a"
    "b"
  ];
assert forced.test.log == [ "forced" ];
assert !(passes forced);
assert fails (plan [ "audio" ] { }).module;
assert fails (plan [ "audio" ] { unsafe = builtins.removeAttrs files [ "audio.nix" ]; }).module;
assert fails
  (plan [ "audio" ] { unsafe = name: if name == "audio.nix" then null else files.${name}; }).module;
assert fails (plan [ "audio" ] { unsafe = name: ./unsafe + "/missing-${name}"; }).module;
assert fails (plan [ "audio" ] { unsafe = ./unsafe; }).module;
pkgs.runCommand "purposes-backend" { } "touch $out"
