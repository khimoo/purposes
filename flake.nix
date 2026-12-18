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
        backend = import ./test/backend.nix {
          inherit (self.lib) compile;
          pkgs = nixpkgs.legacyPackages.${system};
        };
      });
    };
}
