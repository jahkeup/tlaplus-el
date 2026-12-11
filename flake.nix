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
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f (perSystem system));

      version = "0.1.0";

      perSystem =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          pkgs30 = nixpkgs-emacs30.legacyPackages.${system};

          # TLA+ tools: the 1.8 series (tlc, tlasany, pcal, tlatex, tlarepl).
          tlaplus = pkgs.tlaplus18;

          # An Emacs with the lint dependencies, plus the tlaplus grammar
          # built against that Emacs' own tree-sitter.
          mkToolchain = emacs: {
            emacs = emacs.pkgs.withPackages (epkgs: [ epkgs.package-lint ]);
            grammars = emacs.pkgs.treesit-grammars.with-grammars (g: [ g.tree-sitter-tlaplus ]);
          };

          toolchains = {
            emacs31 = mkToolchain pkgs.emacs;
            emacs30 = mkToolchain pkgs30.emacs;
          };

          # EMACS is set explicitly: an inherited value (e.g. when run from
          # inside Emacs) would otherwise win over the toolchain's Emacs.
          env = tc: {
            EMACS = "${tc.emacs}/bin/emacs";
            TLAPLUS_TREESIT_DIR = "${tc.grammars}/lib";
          };

          inputsFor = tc: [
            tc.emacs
            tlaplus
            pkgs.gnumake
          ];

          tlaplus-el = pkgs.emacs.pkgs.trivialBuild {
            pname = "tlaplus";
            inherit version;
            src = pkgs.lib.fileset.toSource {
              root = ./.;
              fileset = pkgs.lib.fileset.fileFilter (f: f.hasExt "el") ./.;
            };
            meta = {
              description = "TLA+ and PlusCal editing, checking and model running";
              license = pkgs.lib.licenses.gpl3Plus;
            };
          };

          # Built like MELPA does (package-build with our recipe), which
          # checks the recipe's file selection, -pkg.el and autoloads.
          tlaplus-melpa = pkgs.emacs.pkgs.melpaBuild {
            pname = "tlaplus";
            inherit version;
            src = ./.;
            recipe = ./recipes/tlaplus;
          };

          # Run a make target hermetically against a toolchain.
          mkCheck =
            name: tc: target:
            pkgs.stdenvNoCC.mkDerivation (
              env tc
              // {
                name = "tlaplus-el-${name}";
                src = ./.;
                nativeBuildInputs = inputsFor tc;
                dontConfigure = true;
                buildPhase = ''
                  export HOME=$TMPDIR
                  make ${target} EMACS=${tc.emacs}/bin/emacs
                '';
                installPhase = "touch $out";
              }
            );

          # `nix run .#<app>' from a checkout.
          mkApp =
            name: tc: target:
            let
              drv = pkgs.writeShellApplication {
                name = "tlaplus-el-${name}";
                runtimeInputs = inputsFor tc;
                runtimeEnv = env tc;
                text = ''make ${target} EMACS=${tc.emacs}/bin/emacs "$@"'';
              };
            in
            {
              type = "app";
              program = "${drv}/bin/tlaplus-el-${name}";
            };

          mkShell =
            tc:
            pkgs.mkShell (
              env tc
              // {
                packages = inputsFor tc;
              }
            );
        in
        {
          inherit
            pkgs
            tlaplus
            tlaplus-el
            tlaplus-melpa
            toolchains
            mkCheck
            mkApp
            mkShell
            ;
        };
    in
    {
      packages = forAllSystems (s: {
        default = s.tlaplus-el;
        tlaplus-el = s.tlaplus-el;
        melpa = s.tlaplus-melpa;
        # Re-exported so projects can point `tlaplus-nix-installable' at
        # this flake, e.g. "github:jahkeup/tlaplus-el#tlaplus".
        tlaplus = s.tlaplus;
      });

      checks = forAllSystems (s: {
        test-emacs30 = s.mkCheck "test-emacs30" s.toolchains.emacs30 "test";
        test-emacs31 = s.mkCheck "test-emacs31" s.toolchains.emacs31 "test";
        compile-emacs30 = s.mkCheck "compile-emacs30" s.toolchains.emacs30 "compile";
        lint = s.mkCheck "lint" s.toolchains.emacs31 "compile lint";
        build = s.tlaplus-el;
        melpa = s.tlaplus-melpa;
      });

      apps = forAllSystems (s: {
        default = s.mkApp "check" s.toolchains.emacs31 "check";
        check = s.mkApp "check" s.toolchains.emacs31 "check";
        test = s.mkApp "test" s.toolchains.emacs31 "test";
        test-emacs30 = s.mkApp "test-emacs30" s.toolchains.emacs30 "test";
        lint = s.mkApp "lint" s.toolchains.emacs31 "lint";
      });

      devShells = forAllSystems (s: {
        default = s.mkShell s.toolchains.emacs31;
        emacs30 = s.mkShell s.toolchains.emacs30;
      });

      formatter = forAllSystems (s: s.pkgs.nixfmt);
    };
}
