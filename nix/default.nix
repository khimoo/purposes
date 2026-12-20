{ nixpkgs }:
let
  inherit (nixpkgs) lib;
  program =
    name: main: extras: pkgs:
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.ghc ]; } ''
      mkdir -p "$out/bin"
      ghc --make -Wall -Werror -i${../src} -outputdir build ${main} -o "$out/bin/${name}"
      ${extras}
    '';
  compiler = program "purposes" ../app/Main.hs ''
    mkdir -p "$out/libexec"
    ghc --make -Wall -Werror -i${../src} -outputdir build -main-is Stage ${./Stage.hs} -o "$out/libexec/stage"
  '';
  checker = program "purposes-check" ../app/Check.hs "";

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

  # The facts by path, so that each group concerns one option.
  grouped =
    facts:
    builtins.attrValues (
      lib.groupBy (
        f:
        assert lib.assertMsg (
          builtins.elem f.op [
            "set"
            "member"
          ]
          && f.path != [ ]
        ) "purposes: invalid fact";
        builtins.toJSON f.path
      ) facts
    );

  # The combined requirement of one path: its exact value, or its members.
  combined =
    facts:
    let
      inherit (builtins.head facts) path;
      values = op: lib.unique (map (f: f.value) (builtins.filter (f: f.op == op) facts));
      exact = values "set";
      members = values "member";
      first = builtins.head exact;
      compatible =
        members == [ ] || (builtins.isList first && builtins.all (x: builtins.elem x first) members);
    in
    if exact == [ ] then
      map (value: {
        op = "member";
        inherit path value;
      }) members
    else if builtins.length exact == 1 && compatible then
      [
        {
          op = "set";
          inherit path;
          value = first;
        }
      ]
    else
      throw "purposes: conflicting requirements for ${lib.showOption path}";

  # Nix concatenates repeated list definitions. Emit one definition per path,
  # including when several independently compiled selections share that path.
  definition =
    pkgs: facts:
    let
      requirements = combined facts;
      first = builtins.head requirements;
      value = if first.op == "set" then first.value else map (f: f.value) requirements;
    in
    lib.setAttrByPath first.path (resolve pkgs value);

  # Package references and strings that carry store paths have no meaning outside
  # their package set.
  portable =
    value:
    builtins.isBool value
    || builtins.isInt value
    || (builtins.isString value && !builtins.hasContext value)
    || (builtins.isList value && builtins.all portable value);

  # The JSON form of facts that Purposes.Manifest reads.
  manifest =
    facts:
    let
      dotted =
        path:
        assert lib.assertMsg (builtins.all (
          name: builtins.isString name && name != "" && !lib.hasInfix "." name
        ) path) "purposes: ${lib.showOption path} has no dotted spelling";
        lib.concatStringsSep "." path;
    in
    {
      version = 1;
      facts = map (
        f:
        assert lib.assertMsg (portable f.value)
          "purposes: ${lib.showOption f.path}: a requirement shared between configurations holds only booleans, integers, strings and lists of these";
        {
          inherit (f) op value;
          path = dotted f.path;
        }
      ) (lib.concatMap combined (grouped facts));
    };

  # The facts at the listed dotted paths, ready for builtins.toJSON.
  publicRequirements =
    {
      facts,
      paths ? [ ],
    }:
    assert lib.assertMsg (
      builtins.isList paths && builtins.all builtins.isString paths
    ) "purposes: paths must list dotted option paths";
    manifest (builtins.filter (f: builtins.elem (lib.concatStringsSep "." f.path) paths) facts);

  # A program that takes the path of a manifest and succeeds when the manifest
  # covers facts. Without facts it reads nothing and builds no checker.
  requirementsCheck =
    { pkgs, facts }:
    if facts == [ ] then
      pkgs.writeShellScript "purposes-requirements-check" "exit 0"
    else
      let
        required = pkgs.writeText "purposes-required.json" (builtins.toJSON (manifest facts));
        check = "${checker pkgs}/bin/purposes-check ${required}";
      in
      pkgs.writeTextFile {
        name = "purposes-requirements-check";
        executable = true;
        text = ''
          #!${pkgs.runtimeShell}
          exec ${check} "$@"
        '';
        # Requirements cover themselves, so this fails only if they are invalid.
        checkPhase = "${check} ${required}";
      };

  moduleFor =
    facts:
    { config, pkgs, ... }:
    let
      check =
        f:
        let
          actual = lib.attrByPath f.path null config;
          expected = resolve pkgs f.value;
        in
        {
          assertion =
            if f.op == "member" then
              builtins.isList actual && builtins.elem expected actual
            else
              actual == expected;
          message = "purposes: ${lib.showOption f.path} failed ${f.op}";
        };
    in
    {
      config = lib.mkMerge (
        (map (definition pkgs) (grouped facts))
        ++ [
          { assertions = map check facts; }
        ]
      );
    };

  # No roots means no source discovery, compiler build or import from derivation.
  emptyReport = rec {
    sources = [ ];
    roots = [ ];
    candidates = [ ];
    nodes = [ ];
    rules = [ ];
    conflicts = [ ];
    satisfied = [ ];
    closure = [ ];
    forward = {
      facts = [ ];
      unsafe = [ ];
    };
    interior = forward;
  };

  # The values of free variables for the compiler. An attribute set is a path only
  # if path is its one attribute, so that a derivation never passes for one.
  # toJSON would also accept floats, null, Nix paths and derivations.
  arguments =
    args:
    let
      component = s: builtins.isString s && s != "" && !builtins.hasContext s;
      isPath =
        value:
        builtins.isAttrs value
        && builtins.attrNames value == [ "path" ]
        && builtins.isList value.path
        && builtins.all component value.path;
      check =
        name: value:
        lib.assertMsg (isPath value || portable value)
          "purposes: args.${name} must be a boolean, an integer, a string without store paths, a list of these, or { path = [ ... ]; } with nonempty names";
    in
    assert lib.assertMsg (builtins.isAttrs args) "purposes: args must be an attribute set";
    assert builtins.all (name: check name args.${name}) (builtins.attrNames args);
    builtins.toJSON args;

  # Resolve destinations before combining selections. Keep the original source
  # locations on the report for diagnostics, even after paths converge.
  selection =
    pkgs: sources:
    {
      select,
      args ? { },
    }:
    let
      commandLine =
        sources.arguments
        ++ [
          "--args"
          (arguments args)
        ]
        ++ select;
      output = pkgs.runCommand "purposes.json" { } ''
        ${compiler pkgs}/bin/purposes ${lib.escapeShellArgs commandLine} > "$out"
      '';
      report =
        if select == [ ] then
          emptyReport
        else
          sources.restore (builtins.fromJSON (builtins.readFile output));
      fact = f: {
        inherit (f) op value;
        path = f.segments;
      };
    in
    assert lib.assertMsg (
      builtins.isList select && builtins.all (s: builtins.isString s && !lib.hasPrefix "-" s) select
    ) "purposes: select must list calls";
    assert lib.assertMsg (
      select == [ ] || sources.arguments != [ ]
    ) "purposes: no DSL files found for the selected calls";
    {
      inherit report;
      selected = lib.unique (map (n: n.call.name) report.nodes);
      facts = lib.unique (lib.concatMap (node: map fact node.direct.facts) report.nodes);
      unsafe = report.forward.unsafe;
    };

  location = l: "${l.file}:${toString l.line}:${toString l.column}";
  # A collision can involve different invocations of the compiler. Check the
  # combined concrete paths before importing even the first hand-written module.
  merge =
    plans: group:
    let
      path = (builtins.head group).path;
      atPath = node: builtins.any (f: f.segments == path) node.direct.facts;
      origins = lib.concatMap (
        p: map (n: "${n.call.name} at ${location n.location}") (builtins.filter atPath p.report.nodes)
      ) plans;
    in
    builtins.addErrorContext "while combining ${lib.showOption path} from ${lib.concatStringsSep ", " origins}" (
      combined group
    );

  compile =
    pkgs:
    {
      from,
      select ? null,
      args ? { },
      selections ? null,
      localRoot ? [ ],
    }:
    let
      inputs = if selections == null then [ { inherit select args; } ] else selections;
      sources = import ./sources.nix {
        inherit lib pkgs from;
        stage = "${compiler pkgs}/libexec/stage";
      };
      raw = map (selection pkgs sources) inputs;
      facts = lib.concatMap (merge raw) (grouped (lib.concatMap (p: p.facts) raw));
      blocks = lib.unique (lib.concatMap (p: p.unsafe) raw);
      load = sources.modules blocks;
      # The generated file stays free of values, which Nix passes as arguments.
      apply =
        block:
        lib.foldl' (
          function: value:
          if lib.isFunction function then
            function value
          else
            throw "purposes: the unsafe block at ${location block} must be a function of its ${toString (builtins.length block.args)} values"
        ) (load block) block.args;
      withModule = block: block // { module = apply block; };
      plans = map (p: p // { unsafe = map withModule p.unsafe; }) raw;
      isLocal = entry: lib.take (builtins.length localRoot) entry.path == localRoot;
      relative = entry: lib.drop (builtins.length localRoot) entry.path;
      partition = builtins.partition isLocal facts;
      localFacts = map (f: f // { path = relative f; }) partition.right;
      outside = builtins.filter (b: !isLocal b) blocks;
      # Values exist before the target supplies pkgs, so none can name a package.
      symbolic = builtins.filter (b: !portable b.args) blocks;
      # A function also works for submodules using shorthandOnlyDefinesConfig.
      place =
        block:
        let
          path = relative block;
          wrapper = {
            key = builtins.toJSON [
              (location block)
              path
              block.args
            ];
            _file = location block;
            imports = [ block.module ];
          };
        in
        if path == [ ] then wrapper else { config = lib.setAttrByPath path ({ ... }: wrapper); };
    in
    assert lib.assertMsg (
      (select == null) != (selections == null) && (selections == null || args == { })
    ) "purposes: pass select with optional args, or selections";
    assert lib.assertMsg (
      builtins.isList inputs
      && builtins.isList localRoot
      && builtins.all (s: builtins.isString s && s != "") localRoot
    ) "purposes: selections must be a list and localRoot must be a path of attribute names";
    assert lib.assertMsg (outside == [ ])
      "purposes: cannot check external unsafe modules at ${
        lib.concatMapStringsSep ", " location outside
      }";
    assert lib.assertMsg (symbolic == [ ])
      "purposes: cannot pass a package reference to the unsafe modules at ${
        lib.concatMapStringsSep ", " location symbolic
      }; use the pkgs argument of each module";
    builtins.deepSeq facts {
      inherit plans facts;
      selected = lib.sort lib.lessThan (lib.unique (lib.concatMap (p: p.selected) plans));
      external = partition.wrong;
      unsafe = map withModule blocks;
      module.imports =
        lib.optional (localFacts != [ ]) (moduleFor localFacts) ++ map (b: place (withModule b)) blocks;
    };
in
{
  inherit moduleFor publicRequirements requirementsCheck;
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
