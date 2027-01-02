{
  description = "Compile purpose declarations and check merged Nix options";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      eachSystem =
        f:
        lib.genAttrs [
          "x86_64-linux"
          "aarch64-linux"
          "aarch64-darwin"
          "x86_64-darwin"
        ] (system: f nixpkgs.legacyPackages.${system});
    in
    {
      templates.default = {
        path = ./templates/nixos;
        description = "Add purposes alongside an existing NixOS configuration";
      };
      lib = import ./nix { inherit lib; };
      packages = eachSystem (pkgs: {
        default = import ./cli { inherit pkgs; };
      });
      checks = eachSystem (
        pkgs:
        let
          purposes = lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.default;
          python = lib.getExe pkgs.python3;
        in
        {
          conformance = pkgs.runCommand "purposes-conformance" { } ''
            ${python} ${./test/conformance.py} ${purposes} ${./spec/cases.json}
            touch "$out"
          '';
          cli = pkgs.runCommand "purposes-cli" { LANG = "C.UTF-8"; } ''
            ${python} ${self}/test/cli.py ${purposes} ${nixpkgs}/lib
            touch "$out"
          '';
          laws = import ./test/laws.nix { inherit pkgs; };
          backend = import ./test/backend.nix {
            inherit pkgs;
            inherit (self.lib) compile;
          };
          no-ifd = import ./test/no-ifd.nix { inherit pkgs self; };
        }
      );
    };
}
