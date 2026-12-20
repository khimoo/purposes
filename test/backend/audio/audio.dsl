audio <= {
  bluetooth,
  unsafe ```nix
    import ./audio.nix
  ```
}
mixer <= { audio, bluetooth }
twice <= {
  unsafe ```nix
    import ./audio.nix
  ```,
  unsafe ```nix
    import ./audio.nix
  ```
}
