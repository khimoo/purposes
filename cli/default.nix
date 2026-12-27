{ pkgs }:
let
  inherit (pkgs) lib;
in
pkgs.writeShellScriptBin "purposes" ''
  exec ${lib.getExe pkgs.python3} -I ${./purposes.py} ${lib.getExe' pkgs.nix "nix-instantiate"} ${../nix}/cli.nix "$@"
''
