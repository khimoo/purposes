probe(m) <= {
  nixos.unsafe(m) ```nix
    {
      test.log = [ (if builtins.pathExists ./neighbour.nix then "present" else "absent") ];
    }
  ```
}
select { probe(lab) }
