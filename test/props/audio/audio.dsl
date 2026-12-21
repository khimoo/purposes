audio(m) <= { bluetooth(m),
  nixos.unsafe(m) ```nix
  import ./audio.nix
  ```,
  nixos.unsafe(m) ```nix
  import ./shared.nix
  ```
}
