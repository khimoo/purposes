{
  inputs = {
    # Match the release used by your existing configuration.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    purposes.url = "github:khimoo/purposes";
    purposes.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    inputs@{ nixpkgs, ... }:
    let
      system = "x86_64-linux";
      # The machine that evaluates this flake runs the compiler.
      purposes = inputs.purposes.lib.forSystem system;
      plan = purposes.compile {
        from = [ ./props ];
        select = [ ];
      };
    in
    {
      packages.${system}.purposes = inputs.purposes.packages.${system}.default;
      nixosConfigurations.local = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          ./configuration.nix
          plan.module
        ];
      };
    };
}
