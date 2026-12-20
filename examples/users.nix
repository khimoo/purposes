# One NixOS host whose users choose their own purposes.
# Pass compile from `inputs.purposes.lib.forSystem system`.
{ compile }:
let
  forUser = name: {
    system = [ ];
    account = [
      "users"
      "users"
      name
    ];
    hm = [
      "home-manager"
      "users"
      name
    ];
  };
in
compile {
  from = [ ./users.dsl ];
  selections = [
    {
      prefixes = forUser "alice";
      select = [
        "shell"
        "containers"
        "editor"
      ];
    }
    {
      prefixes = forUser "bob";
      select = [ "shell" ];
    }
  ];
}
