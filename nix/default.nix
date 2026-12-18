{ lib }:
let
  compiler =
    pkgs:
    pkgs.runCommand "purposes" { nativeBuildInputs = [ pkgs.ghc ]; } ''
      mkdir -p "$out/bin"
      ghc --make -Wall -Werror -i${../src} -outputdir build ${../app/Main.hs} -o "$out/bin/purposes"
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

  # Nix concatenates repeated list definitions. Emit one definition per path,
  # including when several independently compiled selections share that path.
  definition =
    pkgs: facts:
    let
      inherit (builtins.head facts) path;
      values = op: lib.unique (map (f: f.value) (builtins.filter (f: f.op == op) facts));
      exact = values "set";
      members = values "member";
      first = builtins.head exact;
      compatible =
        members == [ ] || (builtins.isList first && builtins.all (x: builtins.elem x first) members);
      value =
        if exact == [ ] then
          members
        else if builtins.length exact == 1 && compatible then
          first
        else
          throw "purposes: conflicting requirements for ${lib.showOption path}";
    in
    lib.setAttrByPath path (resolve pkgs value);

  moduleFor =
    facts:
    { config, pkgs, ... }:
    let
      groups = lib.groupBy (
        f:
        assert lib.assertMsg (
          builtins.elem f.op [
            "set"
            "member"
          ]
          && f.path != [ ]
        ) "purposes: invalid fact";
        builtins.toJSON f.path
      ) facts;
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
        (map (definition pkgs) (builtins.attrValues groups))
        ++ [
          { assertions = map check facts; }
        ]
      );
    };

  compile =
    {
      pkgs,
      src,
      roots,
      # An attribute set or a function from each unsafe file name to its module.
      unsafe ? null,
    }:
    let
      output = pkgs.runCommand "purposes.json" { } ''
        ${compiler pkgs}/bin/purposes ${lib.escapeShellArg src} ${lib.escapeShellArgs roots} > "$out"
      '';
      report = builtins.fromJSON (builtins.readFile output);
      fact = f: f // { path = lib.splitString "." f.path; };
      lookup =
        name:
        if builtins.isFunction unsafe then
          unsafe name
        else if builtins.isAttrs unsafe then
          unsafe.${name} or null
        else
          null;
      implementations = map lookup report.forward.unsafe;
      absent =
        module:
        module == null
        || ((builtins.isPath module || builtins.isString module) && !builtins.pathExists module);
      missing = builtins.filter (name: absent (lookup name)) report.forward.unsafe;
    in
    assert lib.assertMsg (roots != [ ]) "purposes: select at least one root";
    assert lib.assertMsg (report.conflicts == [ ])
      "purposes: conflicts at ${lib.concatMapStringsSep ", " (c: c.path) report.conflicts}";
    assert lib.assertMsg (missing == [ ])
      "purposes: no module for ${
        lib.concatMapStringsSep ", " (name: "unsafe(\"${name}\")") missing
      }; pass unsafe as an attribute set or a function that maps each file name to an existing module";
    {
      inherit (report.forward) assumptions unsafe;
      module = {
        imports = [ (moduleFor (map fact report.forward.facts)) ] ++ implementations;
      };
    };
in
{
  inherit compiler compile moduleFor;
}
