audio(m) <= {
  bluetooth(m),
  nixos.unsafe(m) ```nix
    import ./audio.nix
  ```
}
mixer(m) <= { audio(m), bluetooth(m) }
twice(m) <= {
  nixos.unsafe(m) ```nix
    import ./audio.nix
  ```,
  nixos.unsafe(m) ```nix
    import ./audio.nix
  ```
}
select {
  audio(studio),
  mixer(studio),
  twice(stage)
}
