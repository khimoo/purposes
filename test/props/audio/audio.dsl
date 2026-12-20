audio <= { bluetooth,
  unsafe ```nix
  import ./audio.nix
  ```,
  unsafe ```nix
  import ./shared.nix
  ```
}
