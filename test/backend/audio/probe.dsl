probe <= {
  unsafe ```nix
    {
      test.log = [ (if builtins.pathExists ./neighbour.nix then "present" else "absent") ];
    }
  ```
}
