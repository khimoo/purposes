foreign(m) <= {
  desktop(m),
  nixos.unsafe(m) ```nix
    import ./shared/relative.nix
  ```
}
select { foreign(visitor), audio(visitor) }
