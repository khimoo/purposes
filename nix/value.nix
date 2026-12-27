# DSL values: strings, integers, booleans, lists and symbolic package references
# such as { ref = "pkgs.git"; }.
let
  inherit (builtins) isAttrs isList isString;

  segments = name: builtins.filter isString (builtins.split "\\." name);

  # Nix refuses to order values of different types. After encoding, `<` on lists
  # is a total order: by type first, then by content.
  encode =
    value:
    if isString value then
      [
        0
        value
      ]
    else if builtins.isInt value then
      [
        1
        value
      ]
    else if builtins.isBool value then
      [
        2
        (if value then 1 else 0)
      ]
    else if isAttrs value && builtins.attrNames value == [ "ref" ] && isString value.ref then
      [
        3
        (segments value.ref)
      ]
    else if isList value then
      [
        4
        (map encode value)
      ]
    else
      throw "purposes: a ${builtins.typeOf value} is not a DSL value";

  control = builtins.genList (n: builtins.fromJSON ''"${unicodeEscape (n + 1)}"'') 31;
  unicodeEscape =
    n: "\\u00${toString (n / 16)}${builtins.substring (n - n / 16 * 16) 1 "0123456789abcdef"}";

  quote =
    text:
    "\""
    +
      builtins.replaceStrings
        (
          [
            "\""
            "\\"
          ]
          ++ control
        )
        (
          [
            "\\\""
            "\\\\"
          ]
          ++ builtins.genList (n: unicodeEscape (n + 1)) 31
        )
        text
    + "\"";
in
{
  inherit encode quote segments;

  # Equal exactly for equal values.
  id = value: builtins.toJSON (encode value);

  sortOn =
    order: items:
    map (entry: entry.item) (
      builtins.sort (a: b: a.order < b.order) (
        map (item: {
          inherit item;
          order = order item;
        }) items
      )
    );

  show =
    let
      show =
        value:
        if isString value then
          quote value
        else if isList value then
          "[${builtins.concatStringsSep "," (map show value)}]"
        else
          value.ref or (builtins.toJSON value);
    in
    show;
}
