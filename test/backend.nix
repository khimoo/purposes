{
  pkgs,
  compile,
  module,
  sources,
  sourceArguments,
}:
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
  ] { evidence = [ "display" ]; };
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

  # Several DSL files form one namespace; unsafe files resolve beside the DSL file that names them.
  project =
    props: purposes: extra:
    compile (
      {
        inherit pkgs props purposes;
      }
      // extra
    );
  tree = project [ ./props ./extra.dsl ] [ "extra" "audio" "mixer" ] { evidence = [ "display" ]; };
  # The same files listed again, in another order, under several entries.
  reordered = project [ ./extra.dsl ./props/net ./props ./props/base.dsl ] [ "mixer" "audio" "extra" ] { };
  built = evaluate [ tree.module ];
  sorted = lib.sort lib.lessThan;
  propsFiles = sources ./props;
  # The compiler's arguments carry the DSL files as their only store dependencies.
  argumentContext = builtins.attrNames (
    builtins.getContext (lib.concatStrings (sourceArguments propsFiles))
  );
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
assert
  map toString propsFiles == map toString [
    ./props/audio/audio.dsl
    ./props/audio/mixer.dsl
    ./props/base.dsl
    ./props/forced/forced.dsl
    ./props/net/bluetooth.dsl
    ./props/ui/nested/deep/display.dsl
    ./props/ui/other.dsl
  ];
assert builtins.length argumentContext == builtins.length propsFiles;
assert builtins.all (lib.hasSuffix "-purposes-source.dsl") argumentContext;
assert
  tree.unsafe == [
    ./props/audio/audio.nix
    ./props/audio/shared.nix
    ./props/net/shared.nix
  ];
assert tree.assumptions == [ "display" ];
assert
  sorted built.test.log == [
    "audio"
    "audio/shared"
    "extra"
    "net/shared"
    "relative"
  ];
assert
  built.test.fonts == [
    "a"
    "b"
    "a"
  ];
assert built.test.bluetooth;
assert passes built;
assert
  !builtins.any (node: builtins.elem node.call.name [
    "other"
    "absent"
    "forced"
  ]) tree.report.nodes;
assert reordered.unsafe == tree.unsafe;
assert reordered.report.sources == tree.report.sources;
assert reordered.report.forward == tree.report.forward;
assert reordered.report.nodes == tree.report.nodes;
assert (project ./props [ "editor" ] { }).unsafe == [ ];
assert fails (project [ ./props ] [ "editor" "other" ] { });
assert fails (project [ ./props ] [ "absent" ] { }).module;
assert fails (project [ ./missing ] [ "editor" ] { });
assert fails (project [ (toString ./extra.dsl) ] [ "extra" ] { });
assert fails (project [ ./props ] [ "audio" ] { unsafe = files; });
assert
  let
    empty = project [ ./missing ] [ ] { pkgs = throw "forced the compiler package set"; };
  in
  empty.module.imports == [ ]
  && empty.report.nodes == [ ]
  && empty.unsafe == [ ]
  && empty.assumptions == [ ]
  && empty.report.forward.facts == [ ];
assert
  let
    args = {
      from = ./backend.dsl;
      select = [ "desktop" ];
    };
    desktop = module pkgs;
    unchecked = plan [ "desktop" ] { };
  in
  unchecked.missingAssumptions == [ "display" ]
  && fails unchecked.module
  && fails (desktop (args // { evidence = [ "other" ]; }))
  && (evaluate [ (desktop (args // { evidence = [ "display" ]; })) ]).test.fonts == good.test.fonts;
assert fails (project [ ./links/module ] [ "linked" ] { }).module;
assert fails (project [ ./links/source ] [ "linked" ] { });
assert fails (project [ ./links/source/alias.dsl ] [ "linked" ] { });
assert
  let
    forcedProject = evaluate [ (project [ ./props ] [ "forced" ] { }).module ];
  in
  forcedProject.test.log == [ "forced" ] && !(passes forcedProject);
pkgs.runCommand "purposes-backend" { } "touch $out"
