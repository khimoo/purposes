{
  description = "Compile purpose declarations and check merged Nix options";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      systems = lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
        "x86_64-darwin"
      ];
    in
    {
      templates.default = {
        path = ./templates/nixos;
        description = "Add purposes alongside an existing NixOS configuration";
      };
      lib = import ./nix { inherit lib; };
      packages = systems (system: {
        default = self.lib.compiler nixpkgs.legacyPackages.${system};
      });
      checks = systems (system: {
        conformance =
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          pkgs.runCommand "purposes-conformance" { } ''
            ${pkgs.python3}/bin/python ${./test/conformance.py} ${
              self.packages.${system}.default
            }/bin/purposes ${./spec/cases.json}
            touch "$out"
          '';
        library =
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          pkgs.runCommand "purposes-library" { nativeBuildInputs = [ pkgs.ghc ]; } ''
            ghc --make -Wall -Werror -i${./src} -outputdir build ${./test/Library.hs} -o library-api
            ./library-api
            ghc --make -Wall -Werror -i${./src} -outputdir build ${./examples/Library.hs} -o example
            ./example
            touch "$out"
          '';
        cli =
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          pkgs.runCommand "purposes-cli" { LANG = "C.UTF-8"; } ''
            ${pkgs.python3}/bin/python ${self}/test/cli.py ${self.packages.${system}.default}/bin/purposes
            touch "$out"
          '';
        requirements = import ./test/requirements.nix {
          inherit (self.lib) compile publicRequirements requirementsCheck;
          pkgs = nixpkgs.legacyPackages.${system};
        };
        backend = import ./test/backend.nix {
          inherit (self.lib)
            compile
            module
            sources
            sourceArguments
            ;
          pkgs = nixpkgs.legacyPackages.${system};
        };
      });
    };
}
