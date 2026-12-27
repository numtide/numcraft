{
  description = "Numcraft - Numtide's Minecraft server";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      forAllSystems =
        f: lib.genAttrs lib.systems.flakeExposed (system: f nixpkgs.legacyPackages.${system});
      forCheckSystems = lib.genAttrs [ "x86_64-linux" ];
    in
    {
      packages = forAllSystems (pkgs: rec {
        server = pkgs.callPackage ./server/package.nix { };
        slack-bridge = pkgs.callPackage ./slack-bridge/package.nix { };
        client = pkgs.callPackage ./client/package.nix { };
        mrpack = pkgs.callPackage ./mrpack/package.nix { };
        update = pkgs.writers.writePython3Bin "numcraft-update" {
          flakeIgnore = [ "E501" ];
        } (builtins.readFile ./scripts/update.py);
        default = client;
      });

      checks = forCheckSystems (
        system:
        let
          args = {
            inherit self;
            pkgs = nixpkgs.legacyPackages.${system};
          };
        in
        {
          server-start = import ./checks/server-start args;
          management = import ./checks/management args;
        }
      );

      ci = forCheckSystems (
        system: removeAttrs self.packages.${system} [ "default" ] // self.checks.${system}
      );

      nixosModules.default = lib.modules.importApply ./nixos-module.nix { inherit self; };
    };
}
