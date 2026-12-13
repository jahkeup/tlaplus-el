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

          # An alternative checker with TLC's command line, messages and exit
          # codes, held to the same contract by `make conformance'.
          tla-rs = pkgs.rustPlatform.buildRustPackage {
            pname = "tla-rs";
            version = "0.3.0";
            src = pkgs.fetchFromGitHub {
              owner = "bbcvc";
              repo = "tla-rs";
              rev = "v0.3.0";
              hash = "sha256-2fBkPQcS+Ubv66Ig0oEGGUsvAOeeo20Rsdk7niD4r6M=";
            };
            cargoHash = "sha256-yq1cOKKGMzRYJC5SG890wPoPOtU5SGEuLGYmeFMLyYA=";
            cargoBuildFlags = [
              "-p"
              "tla-tools"
            ];
            doCheck = false;
            meta = {
              description = "TLA+ model checker in Rust with TLC's interface";
              homepage = "https://github.com/bbcvc/tla-rs";
              license = pkgs.lib.licenses.mit;
              mainProgram = "tla-rs";
            };
          };

          # A Rust model checker and PlusCal translator with TLC's interface;
          # experimental, pinned, and gated by the conformance suite.
          everystate = pkgs.rustPlatform.buildRustPackage {
            pname = "everystate";
            version = "0.4.9";
            src = pkgs.fetchFromGitHub {
              owner = "mattzcarey";
              repo = "everystate";
              rev = "v0.4.9";
              hash = "sha256-1SB+Oox/edwf8FlIDRxReq/BWCWkbqDtWPB1nZ58AnA=";
            };
            cargoHash = "sha256-DzjCZS6aGHO81j2T0DWP5KH+u95oVT3ctvRuX/Ow2SM=";
            doCheck = false;
            meta = {
              description = "TLA+ model checker in Rust with TLC's interface";
              homepage = "https://github.com/mattzcarey/everystate";
              license = pkgs.lib.licenses.mit;
              mainProgram = "everystate";
            };
          };

          # Apalache, the symbolic model checker and type checker, from its
          # release (one platform-independent jar) run on JDK 25 as upstream
          # recommends. Mature, so it is part of every toolchain.
          apalache = pkgs.stdenvNoCC.mkDerivation rec {
            pname = "apalache";
            version = "0.63.0";
            src = pkgs.fetchurl {
              url = "https://github.com/apalache-mc/apalache/releases/download/v${version}/apalache-${version}.tgz";
              # sha256 a756e96a... as published in the release's sha256sum.txt
              hash = "sha256-p1bpavJJvzPNdilmeklHLLJqyCJ8SFg9oTm0FINNWd8=";
            };
            nativeBuildInputs = [ pkgs.makeWrapper ];
            dontBuild = true;
            installPhase = ''
              mkdir -p $out/libexec/apalache $out/bin
              cp -r bin lib $out/libexec/apalache/
              makeWrapper $out/libexec/apalache/bin/apalache-mc $out/bin/apalache-mc \
                --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.jdk25 ]}
            '';
            meta = {
              description = "Symbolic model checker and type checker for TLA+";
              homepage = "https://apalache-mc.org";
              license = pkgs.lib.licenses.asl20;
              mainProgram = "apalache-mc";
              sourceProvenance = [ pkgs.lib.sourceTypes.binaryBytecode ];
            };
          };

          # TeX for TLATeX: LaTeX, dvisvgm and the standalone class for
          # images, and the packages of Org's default LaTeX preamble.
          texlive = pkgs.texliveSmall.withPackages (
            ps: with ps; [
              standalone
              dvisvgm
              wrapfig
              capt-of
              ulem
            ]
          );

          # An Emacs with the lint and integration-test dependencies, plus
          # the tlaplus grammar built against that Emacs' own tree-sitter.
          mkToolchain = emacs: {
            emacs = emacs.pkgs.withPackages (epkgs: [
              epkgs.package-lint
              epkgs.auctex
            ]);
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
            apalache
            texlive
            pkgs.texinfo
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

          # A disposable, provisioned Emacs for evaluating the package: the
          # MELPA build, AUCTeX and the grammar, with the stable runtimes on
          # PATH. Its configuration, state, TMPDIR and a writable copy of the
          # examples live in one directory removed on exit (TLAPLUS_TRY_KEEP=1
          # keeps it), and it writes no backups, auto-saves or lock files.
          try-emacs = pkgs.emacs.pkgs.withPackages (epkgs: [
            tlaplus-melpa
            epkgs.auctex
            # A quiet, conventional starting point for the session's UI.
            epkgs.better-defaults
            (epkgs.treesit-grammars.with-grammars (g: [ g.tree-sitter-tlaplus ]))
          ]);
          try = pkgs.writeShellApplication {
            name = "tlaplus-emacs";
            runtimeInputs = [
              try-emacs
              tlaplus
              apalache
              texlive
              pkgs.coreutils
            ];
            text = ''
              state=$(mktemp -d "''${TMPDIR:-/tmp}/tlaplus-emacs.XXXXXX")
              cleanup() {
                if [ -n "''${TLAPLUS_TRY_KEEP:-}" ]; then
                  echo "tlaplus-emacs: kept $state" >&2
                else
                  rm -rf "$state"
                fi
              }
              trap cleanup EXIT
              mkdir -p "$state/init" "$state/tmp"
              cp ${./nix/try/early-init.el} "$state/init/early-init.el"
              cp ${./nix/try/init.el} "$state/init/init.el"
              cp -R ${./examples} "$state/demo"
              chmod -R u+w "$state/demo"
              export TMPDIR="$state/tmp"
              # Tools' caches and state (dvisvgm, TeX, fontconfig, ...) too.
              export XDG_CACHE_HOME="$state/xdg/cache" XDG_CONFIG_HOME="$state/xdg/config"
              export XDG_DATA_HOME="$state/xdg/data" XDG_STATE_HOME="$state/xdg/state"
              export TEXMFVAR="$state/texmf-var"
              export TLAPLUS_TRY_DIR="$state"
              if [ $# -eq 0 ]; then
                set -- "$state/demo/README.org"
              fi
              emacs --init-directory="$state/init" "$@"
            '';
          };

          # Run a make target hermetically against a toolchain, optionally
          # with extra packages and environment.
          mkCheck =
            name: tc: target:
            {
              extraInputs ? [ ],
              extraEnv ? { },
            }:
            pkgs.stdenvNoCC.mkDerivation (
              env tc
              // extraEnv
              // {
                name = "tlaplus-el-${name}";
                src = ./.;
                nativeBuildInputs = inputsFor tc ++ extraInputs;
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
            tc: extra:
            pkgs.mkShell (
              env tc
              // {
                packages = inputsFor tc ++ extra;
              }
            );
        in
        {
          inherit
            pkgs
            tlaplus
            tla-rs
            everystate
            apalache
            tlaplus-el
            tlaplus-melpa
            try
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
        # `tlaplus-emacs`: the disposable, provisioned Emacs (see apps.try).
        try = s.try;
        # Re-exported so projects can point `tlaplus-nix-installable' at
        # this flake, e.g. "github:jahkeup/tlaplus-el#tlaplus".
        tlaplus = s.tlaplus;
        tla-rs = s.tla-rs;
        everystate = s.everystate;
        apalache = s.apalache;
      });

      checks = forAllSystems (s: {
        # Apalache is in every toolchain, so its tests must not skip.
        test-emacs30 = s.mkCheck "test-emacs30" s.toolchains.emacs30 "info test" {
          extraEnv.TLAPLUS_CONFORMANCE_REQUIRE = "apalache";
        };
        test-emacs31 = s.mkCheck "test-emacs31" s.toolchains.emacs31 "info test" {
          extraEnv.TLAPLUS_CONFORMANCE_REQUIRE = "apalache";
        };
        compile-emacs30 = s.mkCheck "compile-emacs30" s.toolchains.emacs30 "compile" { };
        lint = s.mkCheck "lint" s.toolchains.emacs31 "compile lint" { };
        # checkdoc's wording rules differ between releases; lint on the floor too.
        lint-emacs30 = s.mkCheck "lint-emacs30" s.toolchains.emacs30 "compile lint" { };
        # The Info manual builds without warnings.
        info = s.mkCheck "info" s.toolchains.emacs31 "info" { };
        # The disposable session: works, and leaves HOME and TMPDIR clean.
        try = s.pkgs.runCommand "tlaplus-el-try" { } ''
          export HOME=$TMPDIR/home
          mkdir -p "$HOME"
          ${s.try}/bin/tlaplus-emacs --batch -l ${./nix/try/check.el}
          if [ -n "$(ls -A "$HOME")" ]; then
            echo "FAIL HOME was written to:"; ls -AR "$HOME"; exit 1
          fi
          for left in "$TMPDIR"/tlaplus-emacs.*; do
            if [ -e "$left" ]; then
              echo "FAIL session directory left behind:"; find "$left" | head -20; exit 1
            fi
          done
          echo "ok   HOME and TMPDIR left clean"
          touch $out
        '';
        # The whole installed stack, probed as users would with M-x tlaplus-doctor.
        doctor = s.mkCheck "doctor" s.toolchains.emacs31 "doctor" { };
        # Every implementation against TLA+ 1.8, failing if one is missing.
        conformance-tla-rs = s.mkCheck "conformance-tla-rs" s.toolchains.emacs31 "conformance" {
          extraInputs = [ s.tla-rs ];
          extraEnv.TLAPLUS_CONFORMANCE_REQUIRE = "tlc sany tla-rs";
        };
        conformance-everystate = s.mkCheck "conformance-everystate" s.toolchains.emacs31 "conformance" {
          extraInputs = [ s.everystate ];
          extraEnv.TLAPLUS_CONFORMANCE_REQUIRE = "tlc sany pcal everystate";
        };
        build = s.tlaplus-el;
        melpa = s.tlaplus-melpa;
      });

      apps = forAllSystems (s: {
        default = s.mkApp "check" s.toolchains.emacs31 "check";
        check = s.mkApp "check" s.toolchains.emacs31 "check";
        test = s.mkApp "test" s.toolchains.emacs31 "test";
        test-emacs30 = s.mkApp "test-emacs30" s.toolchains.emacs30 "test";
        lint = s.mkApp "lint" s.toolchains.emacs31 "lint";
        lint-emacs30 = s.mkApp "lint-emacs30" s.toolchains.emacs30 "lint";
        # nix run .#try [-- -nw | -- FILE...]: a disposable, provisioned Emacs.
        try = {
          type = "app";
          program = "${s.try}/bin/tlaplus-emacs";
        };
        conformance = s.mkApp "conformance" s.toolchains.emacs31 "conformance";
        doctor = s.mkApp "doctor" s.toolchains.emacs31 "doctor";
      });

      devShells = forAllSystems (s: {
        default = s.mkShell s.toolchains.emacs31 [ ];
        emacs30 = s.mkShell s.toolchains.emacs30 [ ];
        # With the alternative checkers too: NIX_SHELL=tla-rs scripts/nix-run make conformance
        tla-rs = s.mkShell s.toolchains.emacs31 [ s.tla-rs ];
        everystate = s.mkShell s.toolchains.emacs31 [ s.everystate ];
      });

      formatter = forAllSystems (s: s.pkgs.nixfmt);
    };
}
