{ lib }:
let
  program =
    name: main: pkgs:
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.ghc ]; } ''
      mkdir -p "$out/bin"
      ghc --make -Wall -Werror -i${../src} -outputdir build ${main} -o "$out/bin/${name}"
    '';
  compiler = program "purposes" ../app/Main.hs;
  checker = program "purposes-check" ../app/Check.hs;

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

  # The JSON form of facts that Purposes.Manifest reads. Package references and
  # strings that carry store paths have no meaning outside their package set.
  manifest =
    facts:
    let
      portable =
        value:
        builtins.isBool value
        || builtins.isInt value
        || (builtins.isString value && !builtins.hasContext value)
        || (builtins.isList value && builtins.all portable value);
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

  # The DSL files of props, ordered by path and each once. An entry is a file,
  # taken whatever its name, or a directory searched for *.dsl files. As in the
  # compiler's loader, entries whose names start with a dot are skipped and no
  # symbolic link is followed, so each unsafe module lies where its DSL file's
  # path says.
  sources =
    props:
    let
      fail = path: why: throw "purposes: ${toString path}: ${why}";
      walk =
        directory:
        let
          entries = builtins.readDir directory;
        in
        lib.concatMap (
          name:
          let
            path = directory + "/${name}";
            type = entries.${name};
          in
          if lib.hasPrefix "." name then
            [ ]
          else if type == "directory" then
            walk path
          else if !lib.hasSuffix ".dsl" name then
            [ ]
          else if type == "regular" then
            [ path ]
          else
            fail path "is a ${type}; a DSL file must be a regular file"
        ) (builtins.attrNames entries);
      given =
        path:
        let
          type = if builtins.pathExists path then builtins.readFileType path else "missing";
        in
        if !builtins.isPath path then
          throw "purposes: props must list paths, got a ${builtins.typeOf path}"
        else if type == "directory" then
          walk path
        else if type == "regular" then
          [ path ]
        else if type == "missing" then
          fail path "no such file or directory"
        else
          fail path "is a ${type}; give the file or directory it points to instead";
    in
    lib.attrValues (
      lib.listToAttrs (
        map (path: lib.nameValuePair (toString path) path) (lib.concatMap given (lib.toList props))
      )
    );

  # Compiler arguments for the files from sources. Each file enters the store
  # on its own, so the report depends on no other file, and keeps its original
  # path as its name, which places its unsafe files.
  sourceArguments = lib.concatMap (path: [
    "--source"
    (toString path)
    (builtins.path {
      inherit path;
      name = "purposes-source.dsl";
    })
  ]);

  # No roots means no source discovery, compiler build or import from derivation.
  emptyReport = rec {
    sources = [ ];
    roots = [ ];
    candidates = [ ];
    nodes = [ ];
    conflicts = [ ];
    satisfied = [ ];
    closure = [ ];
    forward = {
      facts = [ ];
      unsafe = [ ];
    };
    interior = forward;
  };

  compile =
    {
      pkgs,
      # DSL files and directories, as for sources.
      props ? null,
      # The calls to select, in DSL syntax.
      purposes ? null,
      # The single-file form: one DSL file, the calls to select, and optionally
      # an attribute set or a function from each unsafe file name to its module.
      src ? null,
      roots ? null,
      unsafe ? null,
    }:
    let
      files = sources (if props != null then props else [ src ]);
      selected = if purposes != null then purposes else roots;
      output = pkgs.runCommand "purposes.json" { } ''
        ${compiler pkgs}/bin/purposes ${lib.escapeShellArgs (sourceArguments files ++ selected)} > "$out"
      '';
      report = if selected == [ ] then emptyReport else builtins.fromJSON (builtins.readFile output);
      fact = f: f // { path = lib.splitString "." f.path; };

      # A call as the DSL spells it.
      spelled =
        call:
        let
          literal =
            value:
            if builtins.isList value then
              "[${lib.concatMapStringsSep ", " literal value}]"
            else if builtins.isAttrs value then
              value.ref
            else
              builtins.toJSON value;
        in
        if call.args == [ ] then
          call.name
        else
          "${call.name}(${lib.concatMapStringsSep ", " literal call.args})";
      nodes = lib.sort (a: b: spelled a.call < spelled b.call) report.nodes;

      # The report spells an unsafe file as the directory of the DSL file that
      # names it, a slash and the name.
      directories = lib.listToAttrs (
        map (path: lib.nameValuePair (toString (dirOf path)) (dirOf path)) files
      );
      beside = location: directories.${dirOf location} + "/${baseNameOf location}";
      lookup =
        name:
        if builtins.isFunction unsafe then
          unsafe name
        else if builtins.isAttrs unsafe then
          unsafe.${name} or null
        else
          null;
      resolve = location: if unsafe == null then beside location else lookup (baseNameOf location);

      at = location: "${location.file}:${toString location.line}:${toString location.column}";
      rulesWhere =
        holds:
        lib.concatStringsSep ", " (
          lib.unique (map (node: "${node.call.name} at ${at node.location}") (builtins.filter holds report.nodes))
        );
      declaredBy = location: rulesWhere (node: builtins.elem location node.direct.unsafe);
      problem =
        location:
        let
          module = resolve location;
          type = if builtins.pathExists module then builtins.readFileType module else "missing";
          name = "unsafe(\"${baseNameOf location}\") of ${declaredBy location}";
        in
        if unsafe != null then
          lib.optional (
            module == null
            || ((builtins.isPath module || builtins.isString module) && !builtins.pathExists module)
          ) "no module for ${name}; pass unsafe as an attribute set or a function that maps each file name to an existing module"
        else if type == "regular" then
          [ ]
        else if type == "missing" then
          [ "${toString module} does not exist; ${name} names a file beside its DSL file" ]
        else
          [ "${toString module} is a ${type}; ${name} must name a regular file beside its DSL file" ];
      problems = lib.concatMap problem report.forward.unsafe;
      conflictMessage =
        c:
        "${c.path} from ${rulesWhere (node: builtins.any (f: f.path == c.path) node.direct.facts)}";
    in
    assert lib.assertMsg ((props == null) != (src == null)) "purposes: pass either props or src";
    assert lib.assertMsg ((purposes == null) != (roots == null)) "purposes: pass either purposes or roots";
    assert lib.assertMsg (unsafe == null || props == null)
      "purposes: with props, each unsafe file is the one beside the DSL file that names it; unsafe applies only to src";
    assert lib.assertMsg (builtins.isList selected) "purposes: select a list of calls";
    assert lib.assertMsg (
      selected == [ ] || files != [ ]
    ) "purposes: no DSL files found for the selected calls";
    assert lib.assertMsg (report.conflicts == [ ])
      "purposes: conflicting requirements for ${lib.concatMapStringsSep "; " conflictMessage report.conflicts}";
    assert lib.assertMsg (problems == [ ]) "purposes: ${lib.concatStringsSep "; " problems}";
    {
      inherit report;
      # The facts of report.forward, in the order of the spelled calls that
      # declare them and then of each call's report.
      facts = map fact (
        builtins.filter (f: builtins.elem f report.forward.facts) (
          lib.unique (lib.concatMap (node: node.direct.facts) nodes)
        )
      );
      # The names of the selected rules and the rules they call.
      selected = lib.unique (lib.sort lib.lessThan (map (node: node.call.name) report.nodes));
      # What to review: with a resolver its keys, otherwise the module paths.
      unsafe = map (if unsafe == null then beside else baseNameOf) report.forward.unsafe;
      module = {
        imports =
          lib.optional (report.forward.facts != [ ]) (moduleFor (map fact report.forward.facts))
          ++ map resolve report.forward.unsafe;
      };
    };

  module =
    pkgs:
    {
      from,
      select,
    }:
    (compile {
      inherit pkgs;
      props = from;
      purposes = select;
    }).module;
in
{
  inherit
    module
    compiler
    compile
    moduleFor
    publicRequirements
    requirementsCheck
    sources
    sourceArguments
    ;
}
