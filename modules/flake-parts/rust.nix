# jackpkgs.rust: build a cargo workspace with Nix, and develop it with the
# same sources.
#
# What a consumer states: where the workspace is and which members to package.
# What the module hides: the toolchain platform (and its `cargoUseSystemLibs`
# opt-out), the workspace source set, the single vendored dependency tree,
# the per-crate `buildRustPackage` incantation, the clippy and test gates
# (`jackpkgs.checks.rust.*`, one derivation per check), and the devshell
# wiring that makes bare `cargo` read the same vendored sources.
# Design and rejected alternatives: docs/internal/designs/053-rust-flake-module.md
# and docs/internal/designs/058-rust-checks.md (the checks).
{jackpkgsInputs}: {
  inputs,
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.jackpkgs.rust;
  checksCfg = config.jackpkgs.checks.rust;
  rustLib = import ../../lib/rust-workspace.nix {inherit lib;};

  projectRoot = config.jackpkgs.projectRoot or inputs.self.outPath;
  workspace = rustLib.mkWorkspace {root = cfg.workspaceRoot;};

  # Where the workspace sits relative to the flake root, for the devshell,
  # which writes into the live checkout. A workspaceRoot outside the project
  # root cannot be mapped to a checkout path, so it is refused rather than
  # written to the wrong place.
  workspaceRel = let
    root = toString projectRoot;
    ws = toString cfg.workspaceRoot;
  in
    if ws == root
    then ""
    else if lib.hasPrefix "${root}/" ws
    then lib.removePrefix "${root}/" ws
    else throw "jackpkgs.rust.workspaceRoot (${ws}) is not inside jackpkgs.projectRoot (${root}); set jackpkgs.rust.devshell.vendoredSources = \"off\" or move the workspace under the project root.";

  sourceDirs = workspace.members ++ map (d: lib.removeSuffix "/" (lib.removePrefix "./" d)) cfg.extraSourceDirs;
in {
  imports = [
    jackpkgsInputs.flake-root.flakeModule
    # The clippy options moved to `jackpkgs.checks.rust.*`, beside the python
    # checks. Consumers (seven) already set the old paths, so each leaf stays
    # as an alias: setting both to different values is a module-system error.
    # flake-parts has no `warnings` sink, so the alias is silent; delete it
    # once seven migrates (ADR-058).
    (lib.mkAliasOptionModule ["jackpkgs" "rust" "clippy" "enable"] ["jackpkgs" "checks" "rust" "clippy" "enable"])
    (lib.mkAliasOptionModule ["jackpkgs" "rust" "clippy" "denyWarnings"] ["jackpkgs" "checks" "rust" "clippy" "denyWarnings"])
    (lib.mkAliasOptionModule ["jackpkgs" "rust" "clippy" "noiseNames"] ["jackpkgs" "checks" "rust" "noiseNames"])
  ];

  options = let
    inherit (lib) types mkOption mkEnableOption;
    inherit (jackpkgsInputs.flake-parts.lib) mkDeferredModuleOption;
  in {
    jackpkgs.rust = {
      enable = mkEnableOption "jackpkgs-rust (cargo workspace builds with a shared vendored dependency tree)" // {default = false;};

      workspaceRoot = mkOption {
        type = types.path;
        default = projectRoot;
        defaultText = "config.jackpkgs.projectRoot or inputs.self.outPath";
        description = ''
          Directory holding the root `Cargo.toml` and `Cargo.lock`. The root
          manifest must be a virtual workspace (`[workspace]` without
          `[package]`); `workspace.members` may use literal paths or a trailing
          `/*` segment. Members are derived from it, so adding a crate to the
          manifest needs no Nix edit.
        '';
      };

      extraSourceDirs = mkOption {
        type = types.listOf types.str;
        default = [];
        example = ["vendor/patched-dep"];
        description = ''
          Workspace-relative directories shipped whole into every build
          sandbox although they are not workspace members: excluded crates that
          members reach by path dependency. Cargo reads them while loading the
          workspace, so a missing one fails every build.
        '';
      };

      crates = mkOption {
        default = {};
        description = ''
          Workspace members to expose as `packages.<name>`. Every crate shares
          one vendored dependency tree (`packages.cargo-vendor-dir`) and one
          source set; only `buildAndTestSubdir` differs.
        '';
        example = lib.literalExpression ''
          { broker = { subdir = "crates/broker"; }; }
        '';
        type = types.attrsOf (types.submodule ({
          name,
          config,
          ...
        }: {
          options = {
            subdir = mkOption {
              type = types.str;
              description = ''
                Workspace-relative directory of the crate. Must be a member of
                the workspace; anything else is refused at evaluation time.
              '';
            };
            pname = mkOption {
              type = types.str;
              default = name;
              description = "Derivation `pname`. Defaults to the attribute name.";
            };
            version = mkOption {
              type = types.str;
              default = workspace.version config.subdir;
              defaultText = "the crate's `package.version` (resolving `version.workspace = true`)";
              description = "Derivation `version`.";
            };
            doCheck = mkOption {
              type = types.bool;
              default = true;
              description = "Run `cargo test` for the crate as part of the build.";
            };
            extraArgs = mkOption {
              type = types.attrsOf types.anything;
              default = {};
              example = {
                buildInputs = [];
                cargoBuildFlags = ["--features" "tls"];
              };
              description = ''
                Extra attributes merged over the `buildRustPackage` arguments
                (`nativeBuildInputs`, `postInstall`, `cargoBuildFlags`, ...).
                Take care overriding `src`, `cargoDeps` or `buildAndTestSubdir`:
                that leaves the shared source and vendor tree.
              '';
            };
          };
        }));
      };

      cargoLock.outputHashes = mkOption {
        type = types.attrsOf types.str;
        default = {};
        example = {"some-crate-0.1.0" = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";};
        description = ''
          Hashes for git dependencies in `Cargo.lock`, as for
          `rustPlatform.importCargoLock`. There is no `allowBuiltinFetchGit`:
          an unhashed git source fails evaluation instead of fetching.
        '';
      };

      devshell.vendoredSources = mkOption {
        type = types.enum ["git" "all" "off"];
        default = "git";
        description = ''
          Whether bare `cargo` in the devshell reads the vendored tree the Nix
          build uses, by writing a generated `.cargo/config.toml` (first line
          marks it generated; a hand-written one is never overwritten).

          - `git`: replace the git sources in `Cargo.lock`. Git dependencies are
            where a local build and the Nix build can diverge; crates.io is
            checksum-pinned by the lock, and leaving it live keeps `cargo add`
            and `cargo update` working.
          - `all`: also replace crates.io, so local builds are offline and
            byte-identical to Nix. `cargo add`/`cargo update` then cannot
            resolve new crates until the file is removed.
          - `off`: write nothing (delete a previously generated file yourself).

          Add `.cargo/` to `.gitignore`: the file holds a store path.
        '';
      };
    };

    jackpkgs.checks.rust = {
      enable =
        mkEnableOption ''
          the Rust checks (`checks.<system>.rust-clippy`, and `rust-test` when
          `test.enable`). Defaults to `jackpkgs.rust.enable`. Not gated by
          `jackpkgs.checks.enable`: this module is self-contained. Setting it
          while `jackpkgs.rust.enable` is false is refused at evaluation
        ''
        // {
          default = config.jackpkgs.rust.enable;
          defaultText = lib.literalExpression "config.jackpkgs.rust.enable";
        };

      noiseNames = mkOption {
        # uniq: the old `jackpkgs.rust.clippy.noiseNames` alias and this path
        # are two definitions of one value, so setting both is refused instead
        # of the lists being concatenated.
        type = types.uniq (types.listOf types.str);
        default = ["CHANGELOG.md" "LICENSE" "NOTICE"];
        description = ''
          File names left out of every Rust check's source (clippy and test
          share one cut), so editing them does not re-run checks that compile
          the whole workspace. Applies inside workspace members only; extra
          source directories ship whole. A name a crate `include_str!`s fails
          the build, which is the guard.
        '';
      };

      clippy = {
        enable = mkEnableOption "the `checks.<system>.rust-clippy` gate" // {default = true;};
        denyWarnings = mkOption {
          type = types.bool;
          default = true;
          description = "Pass `-D warnings`, so any diagnostic fails the check.";
        };
        extraArgs = mkOption {
          type = types.listOf types.str;
          default = [];
          example = ["--exclude" "noisy-crate"];
          description = ''
            Arguments added to `cargo clippy --offline --workspace ...`, before
            the `-- -D warnings` tail. Cost: clippy compiles the whole
            dependency tree in check mode, in a derivation of its own.
          '';
        };
      };

      test = {
        enable = mkEnableOption "the `checks.<system>.rust-test` gate (`cargo test --workspace`)";
        extraArgs = mkOption {
          type = types.listOf types.str;
          default = [];
          example = ["--" "--skip" "net_"];
          description = ''
            Arguments appended last to `cargo test --offline --workspace ...`,
            so arguments for the test harness need an explicit `--`. Off by
            default: the test check compiles the dependency tree again (code
            generation, not the check-mode build clippy does), and tests that
            need the network or a service fail in the Nix sandbox on Linux;
            skip those here and run them in the consumer's CI.
          '';
        };
      };
    };

    perSystem = mkDeferredModuleOption ({
      config,
      lib,
      pkgs,
      system,
      ...
    }: let
      fenixStable = jackpkgsInputs.fenix.packages.${system}.stable;
    in {
      options.jackpkgs.rust.toolchain = {
        cargo = mkOption {
          type = types.package;
          default = fenixStable.cargo;
          defaultText = "fenix stable cargo";
          description = "cargo used by builds and the devshell.";
        };
        rustc = mkOption {
          type = types.package;
          default = fenixStable.rustc;
          defaultText = "fenix stable rustc";
          description = "rustc used by builds and the devshell.";
        };
        clippy = mkOption {
          type = types.package;
          default = fenixStable.clippy;
          defaultText = "fenix stable clippy";
          description = "clippy for `checks.<system>.rust-clippy` and the devshell.";
        };
        rustfmt = mkOption {
          type = types.package;
          default = fenixStable.rustfmt;
          defaultText = "fenix stable rustfmt";
          description = "rustfmt for the devshell.";
        };
        rust-analyzer = mkOption {
          type = types.nullOr types.package;
          default = fenixStable.rust-analyzer;
          defaultText = "fenix stable rust-analyzer";
          description = "rust-analyzer for the devshell; null omits it.";
        };
        rust-src = mkOption {
          type = types.nullOr types.package;
          default = fenixStable.rust-src;
          defaultText = "fenix stable rust-src";
          description = "Standard library sources, exported as `RUST_SRC_PATH` in the devshell; null omits it.";
        };
      };

      options.jackpkgs.rust.toolchain.rustcVersion = mkOption {
        # A date (what `lib.getVersion` gives a fenix rustc) is unspellable.
        type = types.nullOr (types.strMatching "[0-9]+\\.[0-9]+(\\.[0-9]+)?");
        default =
          if config.jackpkgs.rust.toolchain.rustc.outPath == fenixStable.rustc.outPath
          then rustLib.manifestRustcVersion fenixStable.manifest
          else rustLib.semverOrNull (lib.getVersion config.jackpkgs.rust.toolchain.rustc);
        defaultText = "the release version of fenix stable's rustc, or the `rustc` package's own version when it is a plain `X.Y.Z`; null otherwise";
        example = "1.85.0";
        description = ''
          The version of `rustc`, compared with every workspace member's
          `rust-version` when the Rust checks are enabled (a member newer than
          this is refused at evaluation). Fenix names its derivations by release
          date, so the version cannot be read off a custom toolchain package: set
          this alongside `rustc`. Null skips the evaluation guard; cargo still
          refuses a member newer than the compiler when a check builds, because
          the checks never pass `--ignore-rust-version`.
        '';
      };

      options.jackpkgs.checks.rust = {
        buildInputs = mkOption {
          type = types.listOf types.package;
          default = [];
          description = "`buildInputs` of the Rust check derivations (system libraries a build script links).";
        };
        nativeBuildInputs = mkOption {
          type = types.listOf types.package;
          default = [];
          description = "`nativeBuildInputs` of the Rust check derivations (`protoc`, `pkg-config`, ...).";
        };
        env = mkOption {
          type = types.attrsOf types.str;
          default = {};
          example = {SQLX_OFFLINE = "true";};
          description = "Environment variables of the Rust check derivations.";
        };
      };

      options.jackpkgs.outputs.rustPlatform = mkOption {
        type = types.raw;
        readOnly = true;
        description = ''
          `makeRustPlatform` over `jackpkgs.rust.toolchain`, with
          `dontCargoUseSystemLibs = true` applied to `buildRustPackage`. Use it
          for builds the module does not describe (so they agree with it).
        '';
      };
      options.jackpkgs.outputs.rustWorkspaceSrc = mkOption {
        type = types.raw;
        readOnly = true;
        description = "Source set of the workspace: root manifest and lock, every member and `extraSourceDirs`.";
      };
      options.jackpkgs.outputs.rustCargoDeps = mkOption {
        type = types.raw;
        readOnly = true;
        description = "The vendored dependency tree every crate builds from (also `packages.cargo-vendor-dir`).";
      };
      options.jackpkgs.outputs.rustDevShell = mkOption {
        type = types.package;
        readOnly = true;
        description = "Rust devShell fragment (toolchain plus the vendored-source cargo config), included in `jackpkgs.shell.inputsFrom`.";
      };
    });
  };

  config = lib.mkMerge [
    # `checks` is forced by `nix flake check` and `nix flake show`, so the
    # refusal reaches the consumer there. Option types cannot make one
    # option's validity depend on another's value (ADR-058, tier 2).
    (mkIf (checksCfg.enable && !cfg.enable) {
      perSystem = _: {
        checks = throw "jackpkgs.checks.rust.enable is true but jackpkgs.rust.enable is false; set jackpkgs.rust.enable = true (the Rust checks build the workspace it describes) or jackpkgs.checks.rust.enable = false.";
      };
    })
    (mkIf cfg.enable {
    perSystem = {
      lib,
      config,
      ...
    }: let
      tc = config.jackpkgs.rust.toolchain;
      pkgs = config.jackpkgs.pkgs;
      lockFile = cfg.workspaceRoot + "/Cargo.lock";
      lockCheck =
        lib.assertMsg (builtins.pathExists lockFile)
        "jackpkgs.rust: ${toString lockFile} is missing; run `cargo generate-lockfile` and commit it (builds are offline and need the lock).";

      # nixpkgs 2074cc6 added `cargoUseSystemLibs` to cargoSetupHook. It exports
      # AWS_LC_SYS_USE_SYSTEM=1, OPENSSL_NO_VENDOR=1, ZSTD_SYS_USE_PKG_CONFIG=1
      # and similar into every build, so aws-lc-sys >= 0.42 (rustls) refuses to
      # build without a system AWS-LC. Nothing here asks for system libraries;
      # the hook's own opt-out keeps the vendored builds crates expect.
      base = pkgs.makeRustPlatform {
        inherit (tc) cargo rustc;
      };
      optOut = {dontCargoUseSystemLibs = true;};
      rustPlatform =
        base
        // {
          buildRustPackage = args:
            base.buildRustPackage (
              if builtins.isFunction args
              then finalAttrs: optOut // args finalAttrs
              else optOut // args
            );
        };

      # `workspaceRoot` is usually `inputs.self.outPath`, a string, so the
      # source is cut with `cleanSourceWith` (which takes either) rather than
      # `lib.fileset` (paths only). Kept: the root manifest and lock, every
      # member and extra source directory, and the directories leading to them.
      # Everything else in the checkout (docs, other languages, `target/`)
      # stays out, so editing it does not re-key a build.
      rootStr = toString cfg.workspaceRoot;
      relOf = path: lib.removePrefix "${rootStr}/" (toString path);
      within = dirs: rel: lib.any (d: rel == d || lib.hasPrefix "${d}/" rel) dirs;
      leadsTo = dirs: rel: lib.any (d: lib.hasPrefix "${rel}/" d) dirs;
      mkSrc = {
        noiseNames ? [],
      }:
        lib.cleanSourceWith {
          src = cfg.workspaceRoot;
          filter = path: type: let
            rel = relOf path;
          in
            rel
            == rootStr
            || rel == "Cargo.toml"
            || rel == "Cargo.lock"
            || (type == "directory" && leadsTo sourceDirs rel)
            || (within sourceDirs rel
              && !(within workspace.members rel && type != "directory" && builtins.elem (baseNameOf rel) noiseNames));
        };

      workspaceSrc = mkSrc {};

      # One source for every check: it drops files cargo never reads, so a
      # CHANGELOG edit does not re-key a check that compiles the whole
      # workspace. Extra source dirs ship whole (a vendored crate may
      # include_str! its README).
      checkSrc = mkSrc {noiseNames = checksCfg.noiseNames;};

      # One vendor tree for every crate, the clippy check and the devshell.
      # `packages.cargo-vendor-dir` is this derivation, so nix builds and local
      # `cargo` compile identical sources.
      vendor = rustPlatform.importCargoLock {
        inherit lockFile;
        inherit (cfg.cargoLock) outputHashes;
      };

      crateChecks =
        lib.mapAttrs (
          name: crate:
            workspace.assertMember {
              crate = name;
              inherit (crate) subdir;
            }
        )
        cfg.crates;

      mkCrate = name: crate:
        rustPlatform.buildRustPackage ({
            inherit (crate) pname version doCheck;
            src = workspaceSrc;
            cargoDeps = vendor;
            buildAndTestSubdir = crate.subdir;
          }
          // crate.extraArgs);

      # Each check is one derivation over the shared source cut, vendor tree and
      # toolchain, so a test-only change never re-runs clippy and a failure is
      # named by its output. `--offline` against the vendored tree means cargo
      # never fetches; network isolation of the code under test is not promised
      # (the darwin sandbox is off by default). Never `--ignore-rust-version`:
      # a toolchain older than a member's `rust-version` is refused at eval.
      psChecks = config.jackpkgs.checks.rust;
      mkCheck = {
        name,
        command,
        extraNativeBuildInputs ? [],
      }:
        pkgs.stdenv.mkDerivation ({
            pname = name;
            version = "0";
            src = checkSrc;
            cargoDeps = vendor;
            dontCargoUseSystemLibs = true;
            nativeBuildInputs = [rustPlatform.cargoSetupHook tc.cargo tc.rustc] ++ extraNativeBuildInputs ++ psChecks.nativeBuildInputs;
            inherit (psChecks) buildInputs;
            buildPhase = ''
              runHook preBuild
              ${command}
              runHook postBuild
            '';
            installPhase = ''
              runHook preInstall
              touch "$out"
              runHook postInstall
            '';
          }
          // lib.optionalAttrs (psChecks.env != {}) {inherit (psChecks) env;});

      clippyCheck = mkCheck {
        name = "rust-clippy";
        extraNativeBuildInputs = [tc.clippy];
        command = lib.concatStringsSep " " (
          ["cargo" "clippy" "--offline" "--workspace" "--all-targets" "--no-deps" "-j" ''"$NIX_BUILD_CORES"'']
          ++ map lib.escapeShellArg checksCfg.clippy.extraArgs
          ++ lib.optionals checksCfg.clippy.denyWarnings ["--" "-D" "warnings"]
        );
      };

      testCheck = mkCheck {
        name = "rust-test";
        command = lib.concatStringsSep " " (
          ["cargo" "test" "--offline" "--workspace" "-j" ''"$NIX_BUILD_CORES"'']
          ++ map lib.escapeShellArg checksCfg.test.extraArgs
        );
      };

      # Every member's effective `rust-version` against the toolchain's rustc.
      # Two independent inputs, so this is an eval refusal and not an option
      # type; a dependency's `rust-version` is cargo's to refuse at build time.
      rustcVersion = tc.rustcVersion;
      violations = lib.optionals (rustcVersion != null) (workspace.rustVersionViolations rustcVersion);
      versionCheck =
        lib.assertMsg (violations == [])
        ("jackpkgs.rust: the toolchain's rustc is ${rustcVersion}, older than the rust-version of "
          + lib.concatMapStringsSep "; " (v: "${v.member} (rust-version ${v.declared})") violations
          + ". Set jackpkgs.rust.toolchain.* (perSystem) to a newer toolchain or lower the member's rust-version; the checks never pass --ignore-rust-version.");

      cargoConfigText =
        if cfg.devshell.vendoredSources == "off"
        then ""
        else
          rustLib.cargoSourceConfig {
            inherit lockFile;
            vendorDir = vendor;
            mode = cfg.devshell.vendoredSources;
          };
      cargoConfigFile = pkgs.writeText "jackpkgs-rust-cargo-config.toml" ("# GENERATED by jackpkgs.rust — do not edit, do not commit.\n" + cargoConfigText);
      marker = "GENERATED by jackpkgs.rust";
      relPrefix = lib.optionalString (workspaceRel != "") "${workspaceRel}/";

      installOrRemove =
        if cargoConfigText == ""
        then ''rm -f "$jackpkgs_rust_cfg"''
        else ''
          mkdir -p "$(dirname "$jackpkgs_rust_cfg")"
          cmp -s ${cargoConfigFile} "$jackpkgs_rust_cfg" || install -m 0644 ${cargoConfigFile} "$jackpkgs_rust_cfg"
        '';

      # Writes (or removes) <workspace>/.cargo/config.toml in the live checkout.
      # flake-root prints nothing outside a flake tree; without the guard the
      # writes would target /.cargo. A workspace directory that does not exist
      # under the flake root (projectRoot set to a flake subdirectory) is
      # reported rather than created, since cargo would never read it there.
      vendoredSourcesHook = ''
        jackpkgs_rust_root="$(${lib.getExe config.flake-root.package} 2>/dev/null || true)"
        if [ -n "$jackpkgs_rust_root" ]; then
          jackpkgs_rust_cfg="$jackpkgs_rust_root/${relPrefix}.cargo/config.toml"
          if [ ! -d "$jackpkgs_rust_root/${relPrefix}." ]; then
            echo "warning: no workspace directory at $jackpkgs_rust_root/${relPrefix}; jackpkgs.projectRoot may differ from the flake root. Leaving vendored sources unwired." >&2
          elif [ -e "$jackpkgs_rust_cfg" ] && ! head -1 "$jackpkgs_rust_cfg" | grep -q '${marker}'; then
            echo "warning: $jackpkgs_rust_cfg is not generated by jackpkgs.rust; leaving it alone." >&2
            echo "warning: bare cargo will not read the vendored sources the Nix build uses." >&2
          else
            ${installOrRemove}
          fi
        fi
        unset jackpkgs_rust_root jackpkgs_rust_cfg
      '';

      devShell = pkgs.mkShell {
        packages =
          [tc.cargo tc.rustc tc.clippy tc.rustfmt]
          ++ lib.optional (tc.rust-analyzer != null) tc.rust-analyzer;
        env = lib.optionalAttrs (tc.rust-src != null) {
          RUST_SRC_PATH = "${tc.rust-src}/lib/rustlib/src/rust/library";
        };
        shellHook = lib.optionalString (cfg.devshell.vendoredSources != "off") vendoredSourcesHook;
      };
    in {
      # Forcing the assertions with the attribute set means a bad `subdir` or a
      # missing lock fails `nix flake show`, not only a build of one crate.
      packages =
        assert lockCheck;
        assert lib.all (x: x) (lib.attrValues crateChecks);
        assert lib.assertMsg (!(cfg.crates ? cargo-vendor-dir)) "jackpkgs.rust.crates: `cargo-vendor-dir` is reserved for the shared vendor tree.";
          lib.mapAttrs mkCrate cfg.crates // {cargo-vendor-dir = vendor;};

      # The lock and version assertions ride on the `checks` attrset, so a
      # missing lock or a too-old toolchain fails `nix flake check` and
      # `nix flake show`, not only a build of one check.
      checks = lib.optionalAttrs (checksCfg.enable && (checksCfg.clippy.enable || checksCfg.test.enable)) (
        assert lockCheck;
        assert versionCheck;
          lib.optionalAttrs checksCfg.clippy.enable {rust-clippy = clippyCheck;}
          // lib.optionalAttrs checksCfg.test.enable {rust-test = testCheck;}
      );

      jackpkgs.outputs = {
        inherit rustPlatform;
        rustWorkspaceSrc = workspaceSrc;
        rustCargoDeps = vendor;
        rustDevShell = devShell;
      };

      jackpkgs.shell.inputsFrom = [devShell];
    };
    })
  ];
}
