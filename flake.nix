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
        backend = import ./test/backend.nix {
          inherit (self.lib) compile;
          pkgs = nixpkgs.legacyPackages.${system};
        };
      });
    };
}
