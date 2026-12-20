# One NixOS host whose users choose their own purposes.
# Pass compile from `inputs.purposes.lib.forSystem system`.
{ compile }:
let
  forUser = name: {
    user = name;
    account.path = [
      "users"
      "users"
      name
    ];
    hm.path = [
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
      args = forUser "alice";
      select = [
        "shell"
        "containers"
        "editor"
        "git_identity"
        "lingering"
      ];
    }
    {
      args = forUser "bob";
      select = [
        "shell"
        "git_identity"
        "lingering"
      ];
    }
  ];
}
