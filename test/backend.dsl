editor <= { test.packages = [pkgs.hello, pkgs.git], test.fonts = ["a", "b", "a"] }
desktop <= { editor, test.fonts has "b", assume("display") }
other <= { test.fonts has "c" }
