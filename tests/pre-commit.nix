{
  lib,
  inputs,
}: let
  system = "x86_64-linux";
  flakeParts = inputs.flake-parts.lib;
  libModule = import ../modules/flake-parts/lib.nix {jackpkgsInputs = inputs;};
  pkgsModule = import ../modules/flake-parts/pkgs.nix {jackpkgsInputs = inputs;};
  checksModule = import ../modules/flake-parts/checks.nix {jackpkgsInputs = inputs;};
  preCommitModule = import ../modules/flake-parts/pre-commit.nix {jackpkgsInputs = inputs;};

  # Stubs module: declares only options that aren't covered by the real modules
  # but are needed to evaluate cleanly in the test harness.
  optionsModule = {lib, ...}: let
    inherit (lib) mkOption types;
  in {
    options.jackpkgs = {
      python = {
        enable = mkOption {
          type = types.bool;
          default = false;
        };

        environments = mkOption {
          type = types.attrsOf (types.submodule {
            options = {
              editable = mkOption {
                type = types.bool;
                default = false;
              };
              includeGroups = mkOption {
                type = types.nullOr types.bool;
                default = null;
              };
            };
          });
          default = {};
        };
      };

      nodejs.enable = mkOption {
        type = types.bool;
        default = false;
      };

      pulumi.enable = mkOption {
        type = types.bool;
        default = false;
      };

      outputs = {
        pythonEnvironments = mkOption {
          type = types.attrsOf types.unspecified;
          default = {};
        };
        pythonDefaultEnv = mkOption {
          type = types.nullOr types.package;
          default = null;
        };
        nodeModules = mkOption {
          type = types.nullOr types.package;
          default = null;
        };
      };
    };
  };

  evalFlake = modules:
    flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      # Import real checksModule so jackpkgs.checks options are declared and
      # pre-commit.nix can read checksCfg = config.jackpkgs.checks correctly.
      imports = [optionsModule libModule pkgsModule checksModule] ++ modules ++ [preCommitModule];
    };

  evalFlakeWithoutChecks = modules:
    flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [optionsModule libModule pkgsModule] ++ modules ++ [preCommitModule];
    };

  getPerSystemCfg = modules: (evalFlake modules).config.perSystem system;
  getPerSystemCfgWithoutChecks = modules: (evalFlakeWithoutChecks modules).config.perSystem system;

  getHooks = modules: (getPerSystemCfg modules).pre-commit.settings.hooks;
  getHooksWithoutChecks = modules: (getPerSystemCfgWithoutChecks modules).pre-commit.settings.hooks;

  dummyNodeModules = builtins.derivation {
    name = "dummy-node-modules";
    inherit system;
    builder = "/bin/sh";
    args = ["-c" "mkdir -p $out/node_modules/.bin"];
  };

  # mkConfigModule builds a test module.
  # - topConfig: top-level jackpkgs.checks overrides (attrset merged at module top level)
  # - perSystemConfig: per-system jackpkgs.pre-commit overrides (merged inside perSystem)
  mkConfigModule = {
    topConfig ? {},
    perSystemConfig ? {},
  }: {
    imports = [
      {
        _module.check = false;
        jackpkgs.pre-commit.enable = true;
        jackpkgs.outputs = {
          pythonEnvironments = {};
          pythonDefaultEnv = null;
          nodeModules = null;
        };
      }
      topConfig
      {
        perSystem = {pkgs, ...}:
          lib.recursiveUpdate
          {
            _module.args.jackpkgsProjectRoot = null;
            packages."adr-conflict-check" = pkgs.writeShellScriptBin "adr-conflict-check" "";
            jackpkgs.pre-commit = {
              treefmtPackage = pkgs.treefmt;
              nbstripoutPackage = pkgs.nbstripout;
              adr.package = pkgs.writeShellScriptBin "adr-conflict-check" "";
              authorGate.package = pkgs.writeShellScriptBin "author-gate" "";
            };
          }
          perSystemConfig;
      }
    ];
  };

  hasInfixAll = needles: haystack: lib.all (needle: lib.hasInfix needle haystack) needles;

  # writeShellApplication produces a store-path wrapper.  Verify the entry
  # points to the expected hook binary name.
  isStoreExe = name: entry:
    lib.hasPrefix "/nix/store/" entry
    && lib.hasInfix ("/bin/" + name) entry;
in {
  testTyEnabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.ty.enable;
    expected = true;
  };

  testTyPassFilenamesFalse = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.ty.pass_filenames or true;
    expected = false;
  };

  testTyEntryIsStoreExe = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    # With writeShellApplication the entry is a store path wrapper;
    # shellcheck validates the script content at build time.
    expr = isStoreExe "ty-hook" hooks.ty.entry;
    expected = true;
  };

  testRuffEnabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.ruff.enable;
    expected = true;
  };

  testPytestEnabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.pytest.enable;
    expected = true;
  };

  testNumpydocDisabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.numpydoc.enable;
    expected = false;
  };

  testTscEnabledWhenNodejsEnabled = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.nodejs.enable = true;
      })
    ];
  in {
    expr = hooks.tsc.enable;
    expected = true;
  };

  testTscDisabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.tsc.enable;
    expected = false;
  };

  testVitestEnabledWhenNodejsEnabled = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.nodejs.enable = true;
      })
    ];
  in {
    expr = hooks.vitest.enable;
    expected = true;
  };

  testVitestDisabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.vitest.enable;
    expected = false;
  };

  testPytestPrePushStage = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.pytest.stages == ["pre-push"];
    expected = true;
  };

  testPytestDefaultUsesImportlib = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hasInfixAll ["pytest" "--import-mode=importlib"] hooks.pytest.entry;
    expected = true;
  };

  # Test-runner hooks run under git-env-scrub so a test's own `git` calls
  # cannot inherit the pushing repo's GIT_DIR (seven#1010).
  testPytestRunsUnderGitEnvScrub = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = isStoreExe "git-env-scrub" hooks.pytest.entry;
    expected = true;
  };

  testVitestRunsUnderGitEnvScrub = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = isStoreExe "git-env-scrub" hooks.vitest.entry && lib.hasInfix "/bin/vitest-hook" hooks.vitest.entry;
    expected = true;
  };

  testVitestPrePushStage = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.vitest.stages == ["pre-push"];
    expected = true;
  };

  testRuffExtraArgsAppearInEntry = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.ruff.extraArgs = ["--fix" "--unsafe-fixes"];
      })
    ];
  in {
    expr = hasInfixAll ["ruff" "check" "--fix" "--unsafe-fixes"] hooks.ruff.entry;
    expected = true;
  };

  testNumpydocExtraArgsAppearInEntry = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.numpydoc = {
          enable = true;
          extraArgs = ["--checks" "all" "--exclude" "GL08"];
        };
      })
    ];
  in {
    expr =
      hasInfixAll [
        "python -m numpydoc.hooks.validate_docstrings"
        "--checks"
        "all"
        "--exclude"
        "GL08"
        " ."
      ]
      hooks.numpydoc.entry;
    expected = true;
  };

  testPreCommitRequiresChecksModule = {
    expr = (builtins.tryEval ((getHooksWithoutChecks [(mkConfigModule {})]).ty.enable)).success;
    expected = false;
  };

  # `builtins.tryEval` discards the throw message, so assert the guidance
  # string in the module source. `flakeModules.checks` is not an export;
  # the error must point at `flakeModules.default` instead.
  testPreCommitRequiresChecksModuleErrorPointsAtDefaultExport = {
    expr = let
      src = builtins.readFile ../modules/flake-parts/pre-commit.nix;
    in
      lib.hasInfix "Import inputs.jackpkgs.flakeModules.default" src
      && !lib.hasInfix "flakeModules.checks" src;
    expected = true;
  };

  # With no dev env and no override, `ty.environment` resolves to the bare
  # `python3` fallback (a valid `ty --python` target), which has no `ruff`
  # executable. ruff must substitute the standalone ruff package (the bug that
  # broke the ruff pre-commit hook). pytest/numpydoc keep inheriting
  # ty.environment unchanged.
  testRuffFallsBackToStandaloneRuffWhenNoDevEnv = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {})];
    pcfg = perSystemCfg.jackpkgs.pre-commit.python;
    pkgs = perSystemCfg.jackpkgs.pkgs;
  in {
    expr =
      pcfg.ty.environment
      == pkgs.python3
      && pcfg.ruff.package == pkgs.ruff
      && pcfg.ruff.package != pcfg.ty.environment
      && pcfg.pytest.package == pkgs.python3
      && pcfg.numpydoc.package == pkgs.python3;
    expected = true;
  };

  # Non-regression: an explicit `ty.environment` override (a custom env that also
  # contains ruff) is still honored by ruff — the substitution only triggers for
  # the bare-ty fallback, not for a real override. pytest/numpydoc follow too.
  testRuffHonorsTyEnvironmentOverride = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.python.ty.environment = dummyNodeModules;
      })
    ];
    pcfg = perSystemCfg.jackpkgs.pre-commit.python;
  in {
    expr =
      pcfg.ruff.package
      == dummyNodeModules
      && pcfg.pytest.package == dummyNodeModules
      && pcfg.numpydoc.package == dummyNodeModules;
    expected = true;
  };

  # Non-regression: when a non-editable dev-tools env is registered (the blessed
  # `jackpkgs.python.environments` path), `ty.environment` AND ruff resolve to
  # that SAME env — the shared-dev-env behavior the old
  # `ruff.package = ty.environment` default provided is preserved.
  testRuffAndTyShareRegisteredDevEnv = let
    devEnv = dummyNodeModules;
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        topConfig = {
          jackpkgs.python.environments.devtools = {
            editable = false;
            includeGroups = true;
          };
          jackpkgs.outputs.pythonEnvironments.devtools = devEnv;
        };
      })
    ];
    pcfg = perSystemCfg.jackpkgs.pre-commit.python;
  in {
    expr = pcfg.ruff.package == devEnv && pcfg.ty.environment == devEnv;
    expected = true;
  };

  # ADR 045 §6: the global `checks.python.environment` wins first for the
  # pre-commit tool-env selection too. It is a per-system option, so it is set
  # (and read) in perSystem.
  testGlobalCheckEnvironmentSteersPreCommit = let
    globalEnv = dummyNodeModules;
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        perSystemConfig.jackpkgs.checks.python.environment = globalEnv;
      })
    ];
    pcfg = perSystemCfg.jackpkgs.pre-commit.python;
  in {
    expr = pcfg.ty.environment == globalEnv && pcfg.ruff.package == globalEnv;
    expected = true;
  };

  testTscUsesNodeModulesWhenConfigured = let
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.typescript.tsc = {
          nodeModules = dummyNodeModules;
          packages = ["fake/pkg"];
        };
      })
    ];
  in {
    expr = isStoreExe "tsc-hook" hooks.tsc.entry;
    expected = true;
  };

  testTscMissingNodeModulesGuidance = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.nodejs.enable = true;
      })
    ];
  in {
    expr = isStoreExe "tsc-hook-no-modules" hooks.tsc.entry;
    expected = true;
  };

  testVitestUsesNodeModulesWhenConfigured = let
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.javascript.vitest = {
          nodeModules = dummyNodeModules;
          packages = ["fake/pkg"];
        };
      })
    ];
  in {
    expr = isStoreExe "vitest-hook" hooks.vitest.entry;
    expected = true;
  };

  testVitestMissingNodeModulesGuidance = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.nodejs.enable = true;
      })
    ];
  in {
    expr = isStoreExe "vitest-hook" hooks.vitest.entry;
    expected = true;
  };

  testDisableTyHook = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.ty.enable = false;
      })
    ];
  in {
    expr = hooks.ty.enable;
    expected = false;
  };

  testDisableRuffHook = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.ruff.enable = false;
      })
    ];
  in {
    expr = hooks.ruff.enable;
    expected = false;
  };

  # ── ADR conflict-check hook ────────────────────────────────────────────────

  testAdrHookEnabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.adr-conflict-check.enable;
    expected = true;
  };

  testAdrHookPassFilenamesFalse = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.adr-conflict-check.pass_filenames;
    expected = false;
  };

  testAdrHookDefaultDirectory = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hasInfixAll ["--adr-dir" "docs/internal/decisions"] hooks.adr-conflict-check.entry;
    expected = true;
  };

  testAdrHookContiguousByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hasInfixAll ["--allow-gaps"] hooks.adr-conflict-check.entry;
    expected = false;
  };

  testAdrHookAllowGapsWhenNotContiguous = let
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.adr.requireContiguous = false;
      })
    ];
  in {
    expr = hasInfixAll ["--allow-gaps"] hooks.adr-conflict-check.entry;
    expected = true;
  };

  testAdrHookEntryContainsBinary = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hasInfixAll ["adr-conflict-check"] hooks.adr-conflict-check.entry;
    expected = true;
  };

  testAdrHookCustomDirectory = let
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.adr.directory = "records/decisions";
      })
    ];
  in {
    expr = hasInfixAll ["--adr-dir" (lib.escapeShellArg "records/decisions")] hooks.adr-conflict-check.entry;
    expected = true;
  };

  testAdrHookEscapesDirectory = let
    directory = "records/adr dir;$(touch pwned)";
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.adr.directory = directory;
      })
    ];
  in {
    expr = hasInfixAll ["--adr-dir" (lib.escapeShellArg directory)] hooks.adr-conflict-check.entry;
    expected = true;
  };

  testAdrHookDisable = let
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.adr.enable = false;
      })
    ];
  in {
    expr = hooks.adr-conflict-check.enable;
    expected = false;
  };

  testAdrHookAllowSkippedForwarded = let
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.adr.allowSkipped = ["017" "018" "024"];
      })
    ];
  in {
    expr = hasInfixAll ["--allow-skipped" "017,018,024"] hooks.adr-conflict-check.entry;
    expected = true;
  };

  testAdrHookNoAllowSkippedByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = ! lib.hasInfix "--allow-skipped" hooks.adr-conflict-check.entry;
    expected = true;
  };

  testNbqaRuffHookDisabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.nbqa-ruff.enable or false;
    expected = false;
  };

  testNbqaRuffHookEnabled = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.notebook.ipynb.ruff.enable = true;
      })
    ];
  in {
    expr = hooks.nbqa-ruff.enable;
    expected = true;
  };

  testNbqaRuffHookEntry = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.notebook.ipynb.ruff = {
          enable = true;
          extraArgs = ["--select=E,F"];
        };
      })
    ];
  in {
    expr = hasInfixAll ["nbqa" "ruff" "check" "--nbqa-shell" "--select=E,F"] hooks.nbqa-ruff.entry;
    expected = true;
  };

  testJupytextRuffHookDisabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = hooks.jupytext-ruff.enable or false;
    expected = false;
  };

  testJupytextRuffHookRequiresIncludes = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.notebook.myst.ruff.enable = true;
      })
    ];
  in {
    expr = hooks.jupytext-ruff.enable or false;
    expected = false;
  };

  testJupytextRuffHookEnabledWithIncludes = let
    hooks = getHooks [
      (mkConfigModule {
        topConfig.jackpkgs.checks.python.notebook.myst.ruff = {
          enable = true;
          includes = ["docs/**/*.md"];
        };
      })
    ];
  in {
    expr = hooks.jupytext-ruff.enable;
    expected = true;
  };

  testAuthorGateHooksEnabledByDefault = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr =
      hooks.author-gate-ident.enable
      && hooks.author-gate-head.enable
      && hooks.author-gate-range.enable;
    expected = true;
  };

  testAuthorGateHookStages = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr = {
      ident = hooks.author-gate-ident.stages;
      head = hooks.author-gate-head.stages;
      range = hooks.author-gate-range.stages;
    };
    expected = {
      ident = ["commit-msg"];
      head = ["post-commit"];
      range = ["pre-push"];
    };
  };

  testAuthorGateHookDisable = let
    hooks = getHooks [
      (mkConfigModule {
        perSystemConfig.jackpkgs.pre-commit.authorGate.enable = false;
      })
    ];
  in {
    expr =
      hooks.author-gate-ident.enable
      || hooks.author-gate-head.enable
      || hooks.author-gate-range.enable;
    expected = false;
  };

  testAuthorGateHookEntry = let
    hooks = getHooks [(mkConfigModule {})];
  in {
    expr =
      hasInfixAll ["author-gate" "--mode ident" "cursoragent@cursor.com"] hooks.author-gate-ident.entry
      && hasInfixAll ["author-gate" "--mode head"] hooks.author-gate-head.entry
      && hasInfixAll ["author-gate" "--mode range"] hooks.author-gate-range.entry
      && hooks.author-gate-ident.pass_filenames == false
      && hooks.author-gate-range.always_run == true;
    expected = true;
  };
}
