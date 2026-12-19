editor <= { test.packages = [pkgs.hello, pkgs.git], test.fonts = ["a", "b", "a"] }
desktop <= { editor, test.fonts has "b" }
other <= { test.fonts has "c" }
bluetooth <= { test.bluetooth = true, test.fonts has "a", unsafe("bluetooth.nix") }
audio <= { bluetooth, unsafe("audio.nix"), unsafe("bluetooth.nix") }
forced <= { editor, unsafe("forced.nix") }
shared(name) <= { test.bluetooth = true, test.log has name }
user <= { shared("z"), shared("b"), test.log has "m", test.fonts has "b", editor }
