{
  description = "Internet speed test for the terminal, with a live speedometer";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      # The version lives in build.zig.zon; read it from there.
      zon = builtins.readFile ./build.zig.zon;
      version = builtins.head (builtins.match ".*[.]version = \"([^\"]+)\".*" zon);
    in
    {
      packages = forAllSystems (pkgs: rec {
        speedy = pkgs.stdenv.mkDerivation {
          pname = "speedy";
          inherit version;
          src = self;

          nativeBuildInputs = [ pkgs.zig.hook ];
          zigBuildFlags = [ "-Doptimize=ReleaseSafe" ];
          dontUseZigCheck = true;

          meta = {
            description = "Internet speed test for the terminal, with a live speedometer";
            homepage = "https://github.com/mwala-zm/speed";
            mainProgram = "speedy";
            platforms = systems;
          };
        };
        default = speedy;
      });
    };
}
