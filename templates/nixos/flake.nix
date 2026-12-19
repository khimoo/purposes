{
  inputs = {
    # Match the release used by your existing configuration.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    purposes.url = "github:khimoo/purposes";
    purposes.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, purposes, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      packages.${system}.purposes = purposes.lib.compiler pkgs;
      nixosConfigurations.local = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          ./configuration.nix
          (purposes.lib.module pkgs {
            from = ./props;
            select = [ ];
          })
        ];
      };
    };
}
