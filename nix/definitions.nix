# cli/purposes.py passes this text to `nix eval --apply`, where pure evaluation
# forbids importing other files.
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

  definesPath =
    path: value:
    builtins.any (
      value:
      path == [ ] || (isAttrs value && value ? ${head path} && definesPath (tail path) value.${head path})
    ) (discharge value);

  reachesOption =
    path: node:
    isOption node
    || path == [ ]
    || (node ? ${head path} && reachesOption (tail path) node.${head path});

  enterSubmodule =
    meta: path:
    if path == [ ] then
      null
    else if meta ? configuration then
      (
        if reachesOption path meta.configuration.options then
          meta.configuration // { inherit path; }
        else
          null
      )
    else if meta ? attrs && meta.attrs ? ${head path} then
      enterSubmodule meta.attrs.${head path} (tail path)
    else
      null;

  find =
    graph: path: node:
    let
      inner = enterSubmodule (node.valueMeta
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
        files = map (d: toString d.file) (
          filter (d: definesPath path d.value) node.definitionsWithLocations
        );
      };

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
if !reachesOption option configuration.options then
  throw "purposes: ${host} has no option ${builtins.concatStringsSep "." option}"
else
  map (file: {
    inherit file;
    importers = filter (importer: importer != file) (unique (importers file found.graph));
  }) (unique found.files)
