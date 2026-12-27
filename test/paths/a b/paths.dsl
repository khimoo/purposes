paths(m) <= {
  nixos.unsafe(m, "world") ```nix
    # A comment with ./quote" and '' stays a comment.
    who: { lib, ... }:
    let
      name = "one";
      x'' = 4 / 2; /* ./not"a path */
      read = file: lib.trim (builtins.readFile file);
    in
    {
      imports = [ ../shared/module.nix ];
      test.log = [
        (read ./sub/one.txt)
        (read ./sub/${name}.txt)
        (read sub/one.txt)
        (read ./${"sub"}/${name + (if true then ".txt" else "}")})
        "./sub/one.txt ${read ./sub/one.txt} $${./x} \${./x} ${who}"
        ''../shared ''${./x} ''' ${read ../shared/two.txt}''
        (toString x'')
        (if builtins.pathExists ./hidden.txt then "leak" else "isolated")
        (if builtins.hasContext "${./sub/one.txt}" then "context" else "none")
        (builtins.typeOf ./sub)
      ];
    }
  ```
}
select { paths(box) }
