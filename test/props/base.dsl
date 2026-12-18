editor <= { test.packages = [pkgs.hello, pkgs.git], test.fonts = ["a", "b", "a"] }
desktop <= { editor, display, test.fonts has "b" }
absent <= { unsafe("absent.nix") }
