linked(m) <= {
  nixos.unsafe(m) ```nix
  import ./linked.nix
  ```
}
select { linked(desktop) }
