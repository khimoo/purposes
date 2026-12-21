{ nixpkgs }:
let
  inherit (nixpkgs) lib;
  compiler =
    pkgs:
    pkgs.runCommand "purposes" { nativeBuildInputs = [ pkgs.ghc ]; } ''
      mkdir -p "$out/bin" "$out/libexec"
      ghc --make -Wall -Werror -i${../src} -outputdir build ${../app/Main.hs} -o "$out/bin/purposes"
      ghc --make -Wall -Werror -i${../src} -outputdir build -main-is Stage ${./Stage.hs} -o "$out/libexec/stage"
    '';

  # A package reference stays symbolic until the target module supplies pkgs.
  resolve =
    pkgs: value:
    if builtins.isList value then
      map (resolve pkgs) value
    else if !builtins.isAttrs value then
      value
    else if value ? ref && lib.hasPrefix "pkgs." value.ref then
      lib.getAttrFromPath (lib.splitString "." (lib.removePrefix "pkgs." value.ref)) pkgs
    else
      throw "purposes: invalid package reference";

  # Nix concatenates list definitions. Emit a single value for each concrete
  # option, even when different keys in the DSL denote that option.
  combined =
    settings:
    let
      inherit (builtins.head settings) path;
      values = op: lib.unique (map (s: s.value) (builtins.filter (s: s.op == op) settings));
      exact = values "set";
      members = values "member";
      first = builtins.head exact;
      compatible =
        members == [ ] || (builtins.isList first && builtins.all (x: builtins.elem x first) members);
    in
    if exact == [ ] then
      {
        inherit path;
        op = "member";
        value = members;
      }
    else if builtins.length exact == 1 && compatible then
      {
        inherit path;
        op = "set";
        value = first;
      }
    else
      throw "purposes: conflicting requirements for ${lib.showOption path}";

  # Package references and strings that carry store paths have no meaning outside
  # their package set.
  portable =
    value:
    builtins.isBool value
    || builtins.isInt value
    || (builtins.isString value && !builtins.hasContext value)
    || (builtins.isList value && builtins.all portable value);

  moduleFor =
    settings:
    { config, pkgs, ... }:
    let
      option = s: lib.setAttrByPath s.path (resolve pkgs s.value);
      check =
        s:
        let
          actual = lib.attrByPath s.path null config;
          expected = resolve pkgs s.value;
        in
        {
          assertion =
            if s.op == "member" then
              builtins.isList actual && builtins.all (member: builtins.elem member actual) expected
            else
              actual == expected;
          message = "purposes: ${lib.showOption s.path} failed ${s.op}";
        };
    in
    {
      config = lib.mkMerge (map option settings ++ [ { assertions = map check settings; } ]);
    };

  location = l: "${l.file}:${toString l.line}:${toString l.column}";

  unsafeModule =
    load: block:
    let
      # Keep concrete values out of the generated source file.
      apply =
        function: value:
        if lib.isFunction function then
          function value
        else
          throw "purposes: the unsafe block at ${location block} must accept ${toString (builtins.length block.args)} values";
      wrapper = {
        key = builtins.toJSON [
          (location block)
          block.path
          block.args
        ];
        _file = location block;
        imports = [ (lib.foldl' apply (load block) block.args) ];
      };
    in
    # A function also works for submodules using shorthandOnlyDefinesConfig.
    if block.path == [ ] then
      wrapper
    else
      { config = lib.setAttrByPath block.path ({ ... }: wrapper); };

  homeRoot = user: [
    "home-manager"
    "users"
    user
  ];

  # A scope consumes the leading arguments, a machine first, and places the
  # option or block below a root on that machine.
  scopes = {
    nixos = {
      arity = 1;
      root = _: [ ];
    };
    home = {
      arity = 2;
      root = args: homeRoot (builtins.elemAt args 1);
    };
    account = {
      arity = 2;
      root = args: [
        "users"
        "users"
        (builtins.elemAt args 1)
      ];
    };
  };

  target =
    name: args:
    let
      scope = scopes.${name} or (throw "purposes: unknown scope ${name}");
    in
    assert lib.assertMsg (
      builtins.length args >= scope.arity
      && builtins.all (v: builtins.isString v && v != "") (lib.take scope.arity args)
    ) "purposes: ${name} expects ${toString scope.arity} nonempty string arguments";
    {
      machine = builtins.head args;
      root = scope.root args;
      rest = lib.drop scope.arity args;
    };

  placeSetting =
    s:
    let
      segments = lib.splitString "." s.option;
      place = target (builtins.head segments) s.args;
      option = builtins.tail segments;
    in
    assert lib.assertMsg (
      place.rest == [ ] && option != [ ]
    ) "purposes: invalid option or argument count for ${s.option}";
    {
      inherit (s) op value;
      inherit (place) machine;
      path = place.root ++ option;
    };

  placeBlock =
    block:
    let
      place = target block.scope block.args;
    in
    assert lib.assertMsg (portable place.rest)
      "purposes: cannot pass package references to unsafe at ${location block}";
    block
    // {
      inherit (place) machine;
      path = place.root;
      args = place.rest;
    };

  checkInputs =
    value:
    if builtins.isAttrs value then
      !(value ? outPath) && !(value ? __toString) && builtins.all checkInputs (builtins.attrValues value)
    else
      portable value;

  compile =
    pkgs:
    {
      from,
      facts ? { },
    }:
    let
      sources = import ./sources.nix {
        inherit lib pkgs from;
        stage = "${compiler pkgs}/libexec/stage";
      };
      commandLine = sources.arguments ++ [
        "--facts"
        (builtins.toJSON facts)
      ];
      output = pkgs.runCommand "purposes.json" { } ''
        ${compiler pkgs}/bin/purposes ${lib.escapeShellArgs commandLine} > "$out"
      '';
      report = builtins.fromJSON (builtins.readFile output);
      forward =
        if sources.arguments == [ ] then
          {
            settings = [ ];
            unsafe = [ ];
          }
        else
          report.forward;
      byMachine = convert: items: lib.groupBy (item: item.machine) (map convert items);
      settings = byMachine placeSetting forward.settings;
      blocks = byMachine (b: placeBlock (sources.locate b)) forward.unsafe;
      mergeAt =
        machine: entries:
        let
          path = (builtins.head entries).path;
          matches =
            s:
            let
              item = placeSetting s;
            in
            item.machine == machine && item.path == path;
          origins = builtins.filter (n: builtins.any matches n.direct.settings) report.nodes;
          describe = n: "${n.call.name} at ${location (sources.locate n.location)}";
        in
        builtins.addErrorContext "while combining ${machine}.${lib.showOption path} from ${lib.concatMapStringsSep ", " describe origins}" (
          combined entries
        );
      merged = lib.mapAttrs (
        machine: entries:
        map (mergeAt machine) (builtins.attrValues (lib.groupBy (e: builtins.toJSON e.path) entries))
      ) settings;
      project =
        machine: root:
        let
          size = builtins.length root;
          relative =
            entry:
            assert lib.assertMsg (
              lib.take size entry.path == root
            ) "purposes: ${machine} has requirements outside ${lib.showOption root}";
            entry // { path = lib.drop size entry.path; };
          options = map relative (merged.${machine} or [ ]);
          modules = map relative (blocks.${machine} or [ ]);
          load = sources.modules modules;
        in
        builtins.deepSeq [ options modules ] {
          imports = lib.optional (options != [ ]) (moduleFor options) ++ map (unsafeModule load) modules;
        };
    in
    assert lib.assertMsg (builtins.isAttrs facts && checkInputs facts)
      "purposes: facts must be nested attribute sets of strings without store paths, integers, booleans or lists of these";
    builtins.deepSeq merged (
      builtins.deepSeq blocks {
        nixos = machine: project machine [ ];
        standalone = machine: user: project machine (homeRoot user);
      }
    );

in
{
  forSystem =
    system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      compiler = compiler pkgs;
      compile = compile pkgs;
    };
}
