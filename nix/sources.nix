{
  lib,
  pkgs,
  from,
  stage,
}:
let
  # Establish origin before copying individual files to the store. Outside a flake
  # absolute paths share the filesystem root, but only named inputs are copied.
  origin =
    file:
    if lib.hasPrefix "${builtins.storeDir}/" file then
      let
        parts = lib.splitString "/" (lib.removePrefix "${builtins.storeDir}/" file);
      in
      "${builtins.storeDir}/${builtins.head parts}/"
    else
      "/";
  relative =
    file:
    if dirOf file == builtins.storeDir then baseNameOf file else lib.removePrefix (origin file) file;

  collect =
    path:
    let
      type = if builtins.pathExists path then builtins.readFileType path else "missing";
    in
    if !builtins.isPath path then
      throw "purposes: from must contain Nix paths"
    else if type == "regular" then
      [ path ]
    else if type == "directory" then
      lib.concatMap (name: collect (path + "/${name}")) (
        builtins.filter (name: !lib.hasPrefix "." name) (builtins.attrNames (builtins.readDir path))
      )
    else
      throw "purposes: ${toString path} is ${type}, expected a regular file or directory";

  files = builtins.listToAttrs (
    map (p: lib.nameValuePair (toString p) p) (lib.concatMap collect (lib.toList from))
  );
  names = builtins.attrNames files;
  isDSL = lib.hasSuffix ".dsl";
  copy =
    file:
    builtins.path {
      path = files.${file};
      name = "purposes-source";
    };

  # Each fence has its own module file. Two users can import the same code
  # without either user's destination or values being baked into that file.
  generated = block: "${relative block.file}.${toString block.line}-${toString block.column}.nix";
  tree =
    root: blocks:
    let
      assets = builtins.filter (f: origin f == root && !isDSL f) names;
      entries =
        map (file: {
          dest = relative file;
          src = copy file;
        }) assets
        ++ lib.attrValues (
          builtins.listToAttrs (
            map (
              block:
              lib.nameValuePair (generated block) {
                dest = generated block;
                src = builtins.toFile "purposes-module.nix" block.code;
              }
            ) blocks
          )
        );
    in
    pkgs.runCommand "purposes-modules" {
      passAsFile = [ "manifest" ];
      manifest = builtins.toJSON (
        map (e: [
          e.src
          e.dest
        ]) entries
      );
    } ''${stage} < "$manifestPath"'';

  # The store name of a flake changes on unrelated edits. Give the compiler
  # stable relative names and restore the real locations in its report.
  dsl = builtins.filter isDSL names;
  roots = lib.unique (map origin dsl);
  labels = lib.listToAttrs (
    lib.imap0 (
      i: root: lib.nameValuePair root (if builtins.length roots == 1 then "" else "source-${toString i}/")
    ) roots
  );
  label = file: labels.${origin file} + relative file;
  byName = lib.listToAttrs (map (file: lib.nameValuePair (label file) file) dsl);
  locate = item: item // { file = byName.${item.file}; };
  leaves = req: req // { unsafe = map locate req.unsafe; };
in
{
  arguments = lib.concatMap (file: [
    "--source"
    (label file)
    (copy file)
  ]) dsl;
  restore =
    report:
    report
    // {
      sources = map (name: byName.${name}) report.sources;
      forward = leaves report.forward;
      interior = leaves report.interior;
      nodes = map (
        node:
        node
        // {
          location = locate node.location;
          direct = leaves node.direct;
          leaves = leaves node.leaves;
        }
      ) report.nodes;
    };
  # No compiler output is placed in the checkout. Keep the tree construction
  # lazy: inspecting facts and external requirements never evaluates user code.
  modules =
    blocks:
    let
      trees = lib.mapAttrs tree (lib.groupBy (block: origin block.file) blocks);
    in
    block: import "${trees.${origin block.file}}/${generated block}";
}
