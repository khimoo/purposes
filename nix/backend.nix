# Projects requirements onto the modules of concrete machines and homes.
{ lib }:
let
  algebra = import ./algebra.nix;
  value = import ./value.nix;
  inherit (import ./result.nix) orThrow;
  inherit (import ./scopes.nix) homeRoot projectBlock projectSetting;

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
      define =
        s:
        lib.setDefaultModuleLocation (showLocation (builtins.head s.origins).location) {
          config = lib.setAttrByPath s.path (resolve pkgs s.value);
        };
      check =
        s:
        let
          actual = lib.attrByPath s.path null config;
          expected = resolve pkgs s.value;
          has = member: builtins.isList actual && builtins.elem member actual;
          broken =
            if s.op == "member" then builtins.filter (o: !has (resolve pkgs o.value)) s.origins else s.origins;
        in
        {
          assertion = if s.op == "member" then builtins.all has expected else actual == expected;
          message = "purposes: ${lib.showOption s.path} failed ${s.op} (from ${showOrigins broken})";
        };
    in
    {
      imports = map define settings;
      config.assertions = map check settings;
    };

  showLocation = l: "${l.file}:${toString l.line}:${toString l.column}";
  showOrigins =
    origins:
    lib.concatStringsSep ", " (
      lib.unique (map (o: "${o.call.name} at ${showLocation o.location}") origins)
    );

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
      {
        _file = showLocation block;
        config = lib.setAttrByPath block.path ({ ... }: wrapper);
      };

  knownPlace =
    projection:
    let
      place = orThrow projection;
    in
    if place ? unknownScope then throw "purposes: unknown scope ${place.unknownScope}" else place;

  placeSetting =
    s:
    let
      place = knownPlace (projectSetting s);
    in
    {
      inherit (s) op value;
      inherit (place) machine;
      key = place.path;
    };

  placeBlock =
    block:
    let
      place = knownPlace (projectBlock block);
    in
    assert lib.assertMsg (portable place.args)
      "purposes: cannot pass package references to unsafe at ${showLocation block}";
    block // place;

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
      byOption = lib.groupBy (s: value.id s.key);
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
          show = lib.concatMapStringsSep ", " value.show;
        in
        "purposes: conflicting requirements for ${machine}.${lib.showOption conflict.key}: exactly ${show conflict.values}"
        + lib.optionalString (conflict.missing != [ ]) " without ${show conflict.missing}"
        + " from ${showOrigins directByOption.${machine}.${value.id conflict.key}}";

      placeDirect =
        node: map (s: placeSetting s // { inherit (node) call location; }) (algebra.settings node.direct);
      directByOption = lib.mapAttrs (_: byOption) (byMachine (lib.concatMap placeDirect nodes));

      # One definition per option. The module system concatenates lists, so a
      # second definition of an exact list would change it.
      definitions =
        machine:
        lib.mapAttrsToList (
          id: settings:
          let
            inherit (builtins.head settings) op key;
          in
          {
            inherit op;
            path = key;
            value = if op == "set" then (builtins.head settings).value else map (s: s.value) settings;
            origins = map (s: { inherit (s) call location value; }) (
              builtins.filter (s: s.op == op) directByOption.${machine}.${id}
            );
          }
        ) (byOption (algebra.settings (concrete.${machine} or algebra.empty)));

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
          options = map relative (definitions machine);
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
