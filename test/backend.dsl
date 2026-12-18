editor <= { test.packages = [pkgs.hello, pkgs.git], test.fonts = ["a", "b", "a"] }
desktop <= { editor, test.fonts has "b", assume("display") }
other <= { test.fonts has "c" }
bluetooth <= { test.bluetooth = true, test.fonts has "a", unsafe("bluetooth.nix") }
audio <= { bluetooth, unsafe("audio.nix"), unsafe("bluetooth.nix") }
forced <= { editor, unsafe("forced.nix") }
