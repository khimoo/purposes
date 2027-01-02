# The files that define an option of a NixOS configuration. cli/purposes.py
# passes this text to `nix eval --apply`, so it cannot import other files.
{ host, option }:
configurations:
let
  inherit (builtins)
    attrNames
    concatMap
    elem
    filter
    head
    isAttrs
    tail
    ;
  configuration =
    configurations.${host} or (throw "purposes: the flake has no nixosConfigurations.${host}");
  isOption = node: node._type or null == "option";

  # The values that mkIf, mkMerge, mkForce and the like stand for.
  discharge =
    value:
    let
      type = value._type or null;
    in
    if !isAttrs value then
      [ value ]
    else if type == "merge" then
      concatMap discharge value.contents
    else if type == "if" then
      (if value.condition then discharge value.content else [ ])
    else if type == "override" || type == "order" then
      discharge value.content
    else
      [ value ];
  # Whether the value of a definition has an attribute at the path.
  holds =
    path: value:
    builtins.any (
      value:
      path == [ ] || (isAttrs value && value ? ${head path} && holds (tail path) value.${head path})
    ) (discharge value);

  # Whether a path leads to an option, into one, or to a set of options.
  leads =
    path: node:
    isOption node || path == [ ] || (node ? ${head path} && leads (tail path) node.${head path});

  # The evaluated submodule on the way to the path, which has options and a
  # module graph of its own. Null for options without submodules and for the
  # attributes that a submodule accepts without declaring them.
  enter =
    meta: path:
    if path == [ ] then
      null
    else if meta ? configuration then
      (if leads path meta.configuration.options then meta.configuration // { inherit path; } else null)
    else if meta ? attrs && meta.attrs ? ${head path} then
      enter meta.attrs.${head path} (tail path)
    else
      null;

  find =
    graph: path: node:
    let
      inner = enter (node.valueMeta
        or (throw "purposes: why --flake needs the module system of NixOS 25.11 or later")
      ) path;
    in
    if !isOption node then
      (
        if path == [ ] then
          {
            inherit graph;
            files = concatMap (name: (find graph [ ] node.${name}).files) (attrNames node);
          }
        else
          find graph (tail path) node.${head path}
      )
    else if path != [ ] && inner != null then
      find (graph ++ inner.graph) inner.path inner.options
    else
      {
        inherit graph;
        files = map (d: toString d.file) (filter (d: holds path d.value) node.definitionsWithLocations);
      };

  # The files of the modules that import a file, directly or not.
  importers =
    file: modules:
    concatMap (
      module:
      let
        below = importers file module.imports;
      in
      if module.disabled then
        [ ]
      else if module.file == file || below != [ ] then
        [ module.file ] ++ below
      else
        [ ]
    ) modules;

  unique = items: attrNames (builtins.groupBy (item: item) items);
  found = find configuration.graph option configuration.options;
in
if !leads option configuration.options then
  throw "purposes: ${host} has no option ${builtins.concatStringsSep "." option}"
else
  map (file: {
    inherit file;
    importers = filter (importer: importer != file) (unique (importers file found.graph));
  }) (unique found.files)
