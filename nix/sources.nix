# Reads the files that `from` covers and isolates them from their neighbours.
# Everything here happens during evaluation. No derivation is built.
{ lib, from }:
let
  inherit (builtins) head;
  rebase = import ./paths.nix;

  # Establish origin before filtering. Outside a flake, absolute paths share the
  # filesystem root, but only named inputs are copied.
  origin =
    file:
    if lib.hasPrefix "${builtins.storeDir}/" file then
      "${builtins.storeDir}/${head (lib.splitString "/" (lib.removePrefix "${builtins.storeDir}/" file))}"
    else
      "/";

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

  # The directories above a file, up to and including `base`.
  ancestors =
    base: file:
    let
      go = dir: [ dir ] ++ lib.optionals (dir != base && dir != "/") (go (dirOf dir));
    in
    go (dirOf file);
  within = dir: file: dir == "/" || lib.hasPrefix "${dir}/" file;

  # A copy of one source tree that holds only the covered files. The copy keeps
  # the directory of each DSL file, because relative paths start there.
  tree =
    root: members:
    let
      enclosing = dir: if builtins.all (within dir) members then dir else enclosing (dirOf dir);
      base = enclosing (dirOf (head members));
      kept = lib.genAttrs (
        lib.concatMap (ancestors base) members ++ builtins.filter (f: !isDSL f) members
      ) (_: true);
    in
    {
      inherit base;
      copy = builtins.path {
        name = "purposes-source";
        # A single file in the store has no directory of its own.
        path = if members == [ root ] then ./. else /. + base;
        filter =
          path: type:
          members != [ root ]
          && kept ? ${path}
          && (type != "symlink" || throw "purposes: ${path} is a symbolic link");
      };
    };
  trees = lib.mapAttrs tree (lib.groupBy origin names);

  # Path literal text for the directory of a file in its filtered tree. The
  # module is a file in the store, so the text starts from the store directory.
  directory =
    file:
    let
      inherit (trees.${origin file}) base copy;
      below = lib.removePrefix "/" (lib.removePrefix base (dirOf file));
      segment =
        name:
        if builtins.match "[a-zA-Z0-9._+-]+" name != null then
          name
        else
          "\${${lib.strings.escapeNixString name}}";
    in
    "./${baseNameOf copy}/"
    + lib.concatMapStrings (name: "${segment name}/") (
      builtins.filter (name: name != "") (lib.splitString "/" below)
    );
in
{
  sources = map (
    file:
    let
      text = builtins.readFile files.${file};
    in
    if builtins.hasContext text then
      throw "purposes: ${file} refers to a store path"
    else
      {
        name = file;
        inherit text;
      }
  ) (builtins.filter isDSL names);

  # The value of a block's code. The store file refers to the tree, so the files
  # that the code imports live as long as the module does.
  load =
    block: import (builtins.toFile "purposes-module.nix" (rebase (directory block.file) block.code));
}
