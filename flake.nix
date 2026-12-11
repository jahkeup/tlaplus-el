{
  description = "tlaplus.el - Emacs support for TLA+, PlusCal and the TLA+ tools";

  inputs = {
    # Rolling channel: newest Emacs and the TLA+ 1.8 toolchain.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Stable channel pinned for the oldest supported Emacs (30.x).
    nixpkgs-emacs30.url = "github:NixOS/nixpkgs/nixos-26.05";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-emacs30,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f system);

      perSystem =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          pkgs30 = nixpkgs-emacs30.legacyPackages.${system};

          # TLA+ tools: prefer the 1.8 series (tlc, tlasany, pcal, tlatex, tlarepl).
          tlaplus = pkgs.tlaplus18;

          version = "0.1.0";

          # Emacs with everything the test and lint targets need.
          mkEmacs =
            emacs:
            emacs.pkgs.withPackages (epkgs: [
              epkgs.package-lint
              (epkgs.treesit-grammars.with-grammars (g: [ g.tree-sitter-tlaplus ]))
            ]);

          emacs31 = mkEmacs pkgs.emacs;
          emacs30 = mkEmacs pkgs30.emacs;

          tlaplus-el = pkgs.emacs.pkgs.trivialBuild {
            pname = "tlaplus";
            inherit version;
            src = pkgs.lib.fileset.toSource {
              root = ./.;
              fileset = pkgs.lib.fileset.fileFilter (f: f.hasExt "el") ./.;
            };
          };

          # Run a make target hermetically against a given Emacs.
          mkCheck =
            name: emacs: target:
            pkgs.stdenvNoCC.mkDerivation {
              name = "tlaplus-el-${name}";
              src = ./.;
              nativeBuildInputs = [
                emacs
                tlaplus
                pkgs.gnumake
              ];
              dontConfigure = true;
              buildPhase = ''
                export HOME=$TMPDIR
                make ${target} EMACS=${emacs}/bin/emacs
              '';
              installPhase = "touch $out";
            };

          runner =
            name: emacs: target:
            pkgs.writeShellApplication {
              name = "tlaplus-el-${name}";
              runtimeInputs = [
                emacs
                tlaplus
                pkgs.gnumake
              ];
              text = ''make ${target} EMACS=${emacs}/bin/emacs "$@"'';
            };
        in
        {
          inherit
            pkgs
            tlaplus
            tlaplus-el
            emacs30
            emacs31
            mkCheck
            runner
            ;
        };
    in
    {
      packages = forAllSystems (
        system:
        let
          s = perSystem system;
        in
        {
          default = s.tlaplus-el;
          tlaplus-el = s.tlaplus-el;
          # Re-exported so projects can point `tlaplus-nix-installable'
          # at this flake, e.g. "github:jahkeup/tlaplus-el#tlaplus".
          tlaplus = s.tlaplus;
        }
      );

      checks = forAllSystems (
        system:
        let
          s = perSystem system;
        in
        {
          test-emacs30 = s.mkCheck "test-emacs30" s.emacs30 "test";
          test-emacs31 = s.mkCheck "test-emacs31" s.emacs31 "test";
          lint = s.mkCheck "lint" s.emacs31 "lint";
          build = s.tlaplus-el;
        }
      );

      apps = forAllSystems (
        system:
        let
          s = perSystem system;
          app = drv: {
            type = "app";
            program = "${drv}/bin/${drv.name}";
          };
        in
        {
          default = app (s.runner "test" s.emacs31 "test");
          test = app (s.runner "test" s.emacs31 "test");
          test-emacs30 = app (s.runner "test-emacs30" s.emacs30 "test");
          lint = app (s.runner "lint" s.emacs31 "lint");
          check = app (s.runner "check" s.emacs31 "check");
        }
      );

      devShells = forAllSystems (
        system:
        let
          s = perSystem system;
        in
        {
          default = s.pkgs.mkShell {
            packages = [
              s.emacs31
              s.tlaplus
              s.pkgs.gnumake
            ];
          };
          emacs30 = s.pkgs.mkShell {
            packages = [
              s.emacs30
              s.tlaplus
              s.pkgs.gnumake
            ];
          };
        }
      );

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
