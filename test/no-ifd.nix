# Evaluates the backend and law tests with import from derivation forbidden, in
# a private store. The control shows that the same command rejects an IFD.
{ pkgs, self }:
let
  inherit (pkgs) lib;
  evaluate =
    expression:
    lib.removeSuffix "\n" ''
      nix-instantiate --eval --strict --read-write-mode --store "$TMPDIR/root" \
        --option allow-import-from-derivation false --option substitute false \
        --expr ${lib.escapeShellArg ''
          let
            pkgs = import ${pkgs.path} { system = "${pkgs.stdenv.hostPlatform.system}"; };
          in
          ${expression}
        ''}
    '';
in
pkgs.runCommand "purposes-no-ifd" { nativeBuildInputs = [ pkgs.nix ]; } ''
  export HOME="$TMPDIR" NIX_STATE_DIR="$TMPDIR/state" NIX_CONF_DIR="$TMPDIR"
  if ${evaluate ''import (pkgs.runCommand "ifd" { } "echo 1 > $out")''} 2> control; then
    echo "the control evaluated an IFD" >&2
    exit 1
  fi
  grep -q allow-import-from-derivation control || { cat control >&2; exit 1; }
  ${evaluate "(import ${self}/test/laws.nix { inherit pkgs; }).drvPath"}
  ${evaluate ''
    (import ${self}/test/backend.nix {
      inherit pkgs;
      inherit (import ${self}/nix { inherit (pkgs) lib; }) compile;
    }).drvPath''}
  touch "$out"
''
