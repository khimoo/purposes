editor(m) <= { nixos.test.packages(m) = [pkgs.hello, pkgs.git], nixos.test.fonts(m) = ["a", "b", "a"] }
desktop(m) <= { editor(m), display(m), nixos.test.fonts(m) has "b" }
