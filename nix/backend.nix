# Projects requirements onto the modules of concrete machines and homes.
{ lib }:
let
  algebra = import ./algebra.nix;
  value = import ./value.nix;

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

  showLocation = l: "${l.file}:${toString l.line}:${toString l.column}";

  unsafeModule =
    load: block:
    let
      # Keep concrete values out of the generated source file.
      apply =
        function: value:
        if lib.isFunction function then
          function value
        else
          throw "purposes: the unsafe block at ${showLocation block} must accept ${toString (builtins.length block.args)} values";
      wrapper = {
        key = builtins.toJSON [
          (showLocation block)
          block.path
          block.args
        ];
        _file = showLocation block;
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
      segments = builtins.elemAt s.key 0;
      place = target (builtins.head segments) (builtins.elemAt s.key 1);
      option = builtins.tail segments;
    in
    assert lib.assertMsg (
      place.rest == [ ] && option != [ ]
    ) "purposes: invalid option or argument count for ${lib.concatStringsSep "." segments}";
    {
      inherit (s) op value;
      inherit (place) machine;
      key = place.root ++ option;
    };

  placeBlock =
    block:
    let
      place = target block.scope block.args;
    in
    assert lib.assertMsg (portable place.rest)
      "purposes: cannot pass package references to unsafe at ${showLocation block}";
    block
    // {
      inherit (place) machine;
      path = place.root;
      args = place.rest;
    };

in
{
  inherit portable;

  # `forward` is a requirement, `nodes` explain where its settings come from,
  # and `load` evaluates the code of a block.
  plan =
    {
      forward,
      nodes,
      load,
    }:
    let
      byMachine = lib.groupBy (item: item.machine);
      blocks = byMachine (map placeBlock (algebra.unsafeBlocks forward));

      # Two DSL keys can denote one option. Joining again, now with the concrete
      # path as the key, normalizes them together and reveals their conflicts.
      concrete = lib.mapAttrs (
        machine: settings: checked machine (algebra.joinAll (map algebra.setting settings))
      ) (byMachine (map placeSetting (algebra.settings forward)));

      checked =
        machine: requirement:
        let
          conflicts = algebra.conflicts requirement;
        in
        if conflicts == [ ] then
          requirement
        else
          throw (lib.concatMapStringsSep "\n" (describe machine) conflicts);
      describe =
        machine: conflict:
        let
          states =
            s:
            let
              place = placeSetting s;
            in
            place.machine == machine && place.key == conflict.key;
          origins = builtins.filter (n: builtins.any states (algebra.settings n.direct)) nodes;
          show = lib.concatMapStringsSep ", " value.show;
        in
        "purposes: conflicting requirements for ${machine}.${lib.showOption conflict.key}: exactly ${show conflict.values}"
        + lib.optionalString (conflict.missing != [ ]) " without ${show conflict.missing}"
        + " from ${
           lib.concatMapStringsSep ", " (n: "${n.call.name} at ${showLocation n.location}") origins
         }";

      # One definition per option. The module system concatenates lists, so a
      # second definition of an exact list would change it.
      definitions =
        requirement:
        lib.mapAttrsToList (_: settings: {
          inherit (builtins.head settings) op;
          path = (builtins.head settings).key;
          value =
            if (builtins.head settings).op == "set" then
              (builtins.head settings).value
            else
              map (s: s.value) settings;
        }) (lib.groupBy (s: value.id s.key) (algebra.settings requirement));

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
          options = map relative (definitions (concrete.${machine} or algebra.empty));
          modules = map relative (blocks.${machine} or [ ]);
        in
        builtins.deepSeq [ options modules ] {
          imports = lib.optional (options != [ ]) (moduleFor options) ++ map (unsafeModule load) modules;
        };
    in
    builtins.deepSeq [ concrete blocks ] {
      nixos = machine: project machine [ ];
      standalone = machine: user: project machine (homeRoot user);
    };
}
