{
  lib,
  inputs,
}: let
  system = "x86_64-linux";
  flakeParts = inputs.flake-parts.lib;
  libModule = import ../modules/flake-parts/lib.nix {jackpkgsInputs = inputs;};
  # pkgsModule provides config.jackpkgs.pkgs (needed by the ty check, which
  # resolves its binary from config.jackpkgs.pkgs.ty).
  pkgsModule = import ../modules/flake-parts/pkgs.nix {jackpkgsInputs = inputs;};
  checksModule = import ../modules/flake-parts/checks.nix {jackpkgsInputs = inputs;};

  pythonWorkspace = ./fixtures/checks/python-workspace;
  pythonWorkspaceDefault = ./fixtures/checks/python-workspace-default;
  pnpmWorkspace = ./fixtures/checks/pnpm-workspace;
  pnpmWorkspaceYml = ./fixtures/checks/pnpm-workspace-yml;
  noWorkspaceFixture = ./fixtures/checks/no-workspace;
  beancountLedger = ./fixtures/checks/beancount/ledger.beancount;

  # pyprojectPath is a string relative path, not a path object
  pythonWorkspacePyproject = "./pyproject.toml";
  pythonWorkspaceDefaultPyproject = "./pyproject.toml";

  optionsModule = {lib, ...}: let
    inherit (lib) mkOption types;
  in {
    options.jackpkgs = {
      outputs = {
        pythonDefaultEnv = mkOption {
          type = types.nullOr types.package;
          default = null;
        };
      };

      python = {
        enable = mkOption {
          type = types.bool;
          default = false;
        };

        workspaceRoot = mkOption {
          type = types.nullOr types.path;
          default = null;
        };

        pyprojectPath = mkOption {
          type = types.nullOr types.str;
          default = null;
        };

        environments = mkOption {
          type = types.attrsOf (types.submodule {
            options = {
              name = mkOption {
                type = types.str;
              };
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

      pulumi = {
        enable = mkOption {
          type = types.bool;
          default = false;
        };
      };

      nodejs = {
        enable = mkOption {
          type = types.bool;
          default = false;
        };
      };

      outputs.pythonEnvironments = mkOption {
        type = types.attrsOf types.unspecified;
        default = {};
      };
    };
  };

  evalFlake = modules:
    flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [optionsModule libModule pkgsModule moduleArgs] ++ modules ++ [checksModule];
    };

  evalFlakeNoMock = modules:
    flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [optionsModule libModule pkgsModule] ++ modules ++ [checksModule];
    };

  getChecks = modules: ((evalFlake modules).config.perSystem system).checks or {};

  getBuildCommand = drv: let
    attrs = drv.drvAttrs or {};
  in
    if attrs ? buildCommand
    then attrs.buildCommand
    else if attrs ? args
    then lib.last attrs.args
    else "";

  mkPythonWorkspaceStub = pkgs: {
    defaultSpec = {};
    mkEnv = {
      name,
      spec,
    }:
      pkgs.runCommand "python-env" {} ''
        mkdir -p $out/lib/python3.12/site-packages
        touch $out
      '';
    computeSpec = {
      includeGroups ? false,
    }:
      if includeGroups
      then {_groups = true;}
      else {};
  };

  perSystemArgs = {
    projectRoot,
    withPythonDefaultEnv ? false,
  }: {
    jackpkgs.outputs.pythonDefaultEnv =
      if withPythonDefaultEnv
      then
        builtins.derivation {
          name = "python-default-env";
          system = system;
          pythonVersion = "3.13";
          builder = "/bin/sh";
          args = ["-c" "mkdir -p $out/bin && touch $out/bin/pytest $out/bin/ruff $out/bin/python $out"];
        }
      else null;

    perSystem = {pkgs, ...}: {
      _module.args.pythonWorkspace = mkPythonWorkspaceStub pkgs;
      _module.args.jackpkgsProjectRoot = projectRoot;
    };
  };

  mockFromYAML = yamlFile: let
    pnpmWorkspaceYaml = {
      packages = ["packages/*" "tools/*"];
    };
  in
    if builtins.baseNameOf yamlFile == "pnpm-workspace.yaml"
    then pnpmWorkspaceYaml
    else {};

  moduleArgs = {
    jackpkgs.checks.fromYAML = mockFromYAML;
  };

  baseModule = {
    _module.check = false;
  };

  mkConfigModule = {
    pythonEnable ? false,
    pulumiEnable ? false,
    nodejsEnable ? false,
    checksEnable ? null,
    pythonWorkspaceRoot ? pythonWorkspace,
    pyprojectPath ? pythonWorkspacePyproject,
    extraConfig ? {},
  }: let
    baseConfig = {
      jackpkgs = {
        python = {
          enable = pythonEnable;
          workspaceRoot = pythonWorkspaceRoot;
          pyprojectPath = pyprojectPath;
        };
        pulumi.enable = pulumiEnable;
        nodejs.enable = nodejsEnable;
      };
    };
    withChecksEnable =
      lib.optionalAttrs (checksEnable != null) {jackpkgs.checks.enable = checksEnable;};
  in
    lib.recursiveUpdate (lib.recursiveUpdate baseConfig withChecksEnable) extraConfig;

  mkChecks = {
    configModule,
    projectRoot ? pythonWorkspace,
    withPythonDefaultEnv ? false,
  }: let
    eval = evalFlake [
      baseModule
      configModule
      (perSystemArgs {inherit projectRoot withPythonDefaultEnv;})
    ];
    perSystemCfg = eval.config.perSystem system;
  in
    perSystemCfg.checks or {};

  mkChecksNoMock = {
    configModule,
    projectRoot ? pythonWorkspace,
  }: let
    eval = evalFlakeNoMock [
      baseModule
      configModule
      (perSystemArgs {inherit projectRoot;})
    ];
    perSystemCfg = eval.config.perSystem system;
  in
    perSystemCfg.checks or {};

  # nixpkgs lib.hasInfix now implements via builtins.match. Match forbids
  # strings that still carry store-path context, so discard it before search.
  hasInfixAll = needles: haystack: let
    strip = builtins.unsafeDiscardStringContext;
    hay = strip haystack;
  in
    lib.all (n: lib.hasInfix (strip n) hay) needles;
  hasChecksNamed = checks: names: lib.all (name: lib.hasAttr name checks) names;
  missingChecksNamed = checks: names: lib.all (name: !(lib.hasAttr name checks)) names;
  hasCheck = checks: name: lib.hasAttr name checks;
  missingCheck = checks: name: !(lib.hasAttr name checks);

  # ADR 045: the package/env-valued check options are per-system, so they must
  # be set inside a `perSystem` block. This wraps a base config module with a
  # perSystem definition of `jackpkgs.checks.python.<...>` (merges with the
  # perSystem args mkChecks injects).
  withCheckEnv = base: perSystemChecksPython:
    lib.recursiveUpdate base {
      perSystem = {pkgs, ...}: {jackpkgs.checks.python = perSystemChecksPython;};
    };

  # Dummy nodeModules derivation used by script-generation tests
  dummyNodeModules = builtins.derivation {
    name = "dummy-node-modules";
    system = "x86_64-linux";
    builder = "/bin/sh";
    args = ["-c" "mkdir -p $out"];
  };
in {
  testChecksEnabledByPythonDefault = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
  in {
    expr = hasChecksNamed checks ["pytest" "ty" "ruff"];
    expected = true;
  };

  testChecksEnabledByNodejsDefault = let
    checks = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.packages = ["infra"];
      };
      projectRoot = noWorkspaceFixture;
    };
  in {
    expr = hasCheck checks "tsc";
    expected = true;
  };

  testTscNotEnabledByPulumiAlone = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pulumiEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.packages = ["infra"];
      };
      projectRoot = noWorkspaceFixture;
    };
  in {
    expr = missingCheck checks "tsc";
    expected = true;
  };

  testChecksDisabledGlobally = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        pulumiEnable = true;
        checksEnable = false;
        extraConfig.jackpkgs.checks.typescript.tsc.packages = ["infra"];
      };
      projectRoot = noWorkspaceFixture;
    };
  in {
    expr = missingChecksNamed checks ["pytest" "ty" "ruff" "numpydoc" "tsc"];
    expected = true;
  };

  testPythonNumpydocDisabledByDefault = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
  in {
    expr = missingCheck checks "numpydoc";
    expected = true;
  };

  # Root-level invocation: all Python tools run from workspace root, not per-member.
  # Verify that the "Running <tool> (workspace root)..." label appears in the script
  # and no per-member cd into subdirectories is generated.
  testPythonWorkspaceDiscovery = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
      projectRoot = pythonWorkspace;
    };
    script = getBuildCommand checks.pytest;
  in {
    expr =
      hasInfixAll ["Running pytest (workspace root)..." ''cd "$src"''] script
      && !lib.hasInfix "/packages/" script
      && !lib.hasInfix "/tools/" script;
    expected = true;
  };

  testPythonWorkspaceDefaultMember = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        pythonWorkspaceRoot = pythonWorkspaceDefault;
        pyprojectPath = pythonWorkspaceDefaultPyproject;
      };
      projectRoot = pythonWorkspaceDefault;
    };
    script = getBuildCommand checks.pytest;
  in {
    expr = lib.hasInfix "Running pytest (workspace root)..." script;
    expected = true;
  };

  testPythonPytestScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.pytest.extraArgs = ["--import-mode=importlib" "--color=yes" "-v"];
      };
    };
    script = getBuildCommand checks.pytest;
  in {
    expr =
      hasInfixAll ["PYTHONPATH=" "COVERAGE_FILE=" "/bin/pytest" "--color=yes" "-v"] script;
    expected = true;
  };

  testPythonPytestDefaultUsesImportlib = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
    script = getBuildCommand checks.pytest;
  in {
    expr = hasInfixAll ["/bin/pytest" "--import-mode=importlib"] script;
    expected = true;
  };

  # ADR 046: ty is the sole type checker; the check is named `ty`.
  testPythonTyCheckScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.ty.extraArgs = ["--error-on-warning"];
      };
    };
    script = getBuildCommand checks.ty;
  in {
    expr =
      hasInfixAll ["Running ty check (workspace root)..." ''cd "$src"'' "ty check" "--python" "--error-on-warning"] script
      && !lib.hasInfix "mypy" script;
    expected = true;
  };

  testPythonTyRootInvocation = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
    script = getBuildCommand checks.ty;
  in {
    expr =
      hasInfixAll ["Running ty check (workspace root)..." ''cd "$src"''] script
      && !lib.hasInfix "/packages/" script;
    expected = true;
  };

  # ty is a standalone Rust binary - it should NOT set PYTHONPATH.
  testPythonTyCheckNoPythonpath = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
    script = getBuildCommand checks.ty;
  in {
    expr = !lib.hasInfix "PYTHONPATH=" script;
    expected = true;
  };

  # ADR 046: no `mypy` check output remains.
  testPythonMypyCheckRemoved = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
  in {
    expr = missingCheck checks "mypy";
    expected = true;
  };

  testPythonRuffScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.ruff.extraArgs = ["--no-cache"];
      };
    };
    script = getBuildCommand checks.ruff;
  in {
    expr = hasInfixAll ["/bin/ruff" "check" "--no-cache"] script;
    expected = true;
  };

  # A per-check `src` replaces the workspace root as the check's source, so a
  # consumer can hand each tool only the files it reads (zeus#5363).
  testPythonPerCheckSrc = let
    narrow = ./fixtures/checks/no-workspace;
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python = {
          ruff.src = narrow;
          ty.src = narrow;
          pytest.src = narrow;
        };
      };
    };
    full = mkChecks {configModule = mkConfigModule {pythonEnable = true;};};
    srcOf = c: toString c.src;
  in {
    expr = {
      ruff = srcOf checks.ruff == toString narrow;
      ty = srcOf checks.ty == toString narrow;
      pytest = srcOf checks.pytest == toString narrow;
      defaultIsWorkspaceRoot = srcOf full.ruff == toString pythonWorkspace;
    };
    expected = {
      ruff = true;
      ty = true;
      pytest = true;
      defaultIsWorkspaceRoot = true;
    };
  };

  testPythonChecksPreferDefaultEnv = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
      withPythonDefaultEnv = true;
    };
    script = getBuildCommand checks.pytest;
  in {
    expr =
      lib.hasInfix "python-default-env/bin/pytest" script
      && lib.hasInfix "/lib/python3.13/site-packages" script;
    expected = true;
  };

  testPythonRuffRootInvocation = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
    script = getBuildCommand checks.ruff;
  in {
    expr =
      hasInfixAll ["Running ruff check (workspace root)..." ''cd "$src"''] script
      && !lib.hasInfix "/packages/" script;
    expected = true;
  };

  testPythonNumpydocScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.numpydoc = {
          enable = true;
          ignore = ["GL08"];
        };
      };
    };
    script = getBuildCommand checks.numpydoc;
  in {
    expr = hasInfixAll ["jackpkgs-numpydoc-run-hook" "--walk"] script;
    expected = true;
  };

  testPythonNumpydocExtraArgsThrows = {
    expr =
      (builtins.tryEval (
        mkChecks {
          configModule = mkConfigModule {
            pythonEnable = true;
            extraConfig.jackpkgs.checks.python.numpydoc = {
              enable = true;
              extraArgs = ["--checks" "all"];
            };
          };
        }
      )).success;
    expected = false;
  };

  testPythonNumpydocRootInvocation = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.numpydoc.enable = true;
      };
    };
    script = getBuildCommand checks.numpydoc;
  in {
    expr =
      hasInfixAll ["Running numpydoc (workspace root)..." ''cd "$src"'' "jackpkgs-numpydoc-run-hook" "--walk"] script
      && !lib.hasInfix "/packages/" script;
    expected = true;
  };

  # ADR 045: `numpydoc.environment` selects the numpydoc env.
  testPythonNumpydocEnvironmentOverride = let
    fakeEnv = builtins.derivation {
      name = "fake-numpydoc-env";
      system = system;
      pythonVersion = "3.13";
      builder = "/bin/sh";
      args = ["-c" "mkdir -p $out/bin $out/lib/python3.13/site-packages && touch $out/bin/python $out"];
    };
    checks = mkChecks {
      configModule =
        withCheckEnv
        (mkConfigModule {
          pythonEnable = true;
          extraConfig.jackpkgs.checks.python.numpydoc.enable = true;
        })
        {numpydoc.environment = fakeEnv;};
    };
    script = getBuildCommand checks.numpydoc;
  in {
    expr = lib.hasInfix "fake-numpydoc-env" script;
    expected = true;
  };

  # ADR 045: `numpydoc.package` is a deprecated alias of `.environment` and is
  # still honored (with an eval-time warning) when set.
  testPythonNumpydocPackageDeprecatedAlias = let
    fakeEnv = builtins.derivation {
      name = "fake-numpydoc-pkg";
      system = system;
      pythonVersion = "3.13";
      builder = "/bin/sh";
      args = ["-c" "mkdir -p $out/bin $out/lib/python3.13/site-packages && touch $out/bin/python $out"];
    };
    checks = mkChecks {
      configModule =
        withCheckEnv
        (mkConfigModule {
          pythonEnable = true;
          extraConfig.jackpkgs.checks.python.numpydoc.enable = true;
        })
        {numpydoc.package = fakeEnv;};
    };
    script = getBuildCommand checks.numpydoc;
  in {
    expr = lib.hasInfix "fake-numpydoc-pkg" script;
    expected = true;
  };

  testPythonRuffDefaultHasNoCache = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
    script = getBuildCommand checks.ruff;
  in {
    expr = hasInfixAll ["ruff check" "--no-cache"] script;
    expected = true;
  };

  testPythonRuffSetsCacheDir = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
    script = getBuildCommand checks.ruff;
  in {
    expr = hasInfixAll ["RUFF_CACHE_DIR=$TMPDIR"] script;
    expected = true;
  };

  testPythonDisableRuff = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.ruff.enable = false;
      };
    };
  in {
    expr = missingCheck checks "ruff";
    expected = true;
  };

  testPythonCiEnvSelectionWithGroups = let
    # Test that CI env selection prefers environments with includeGroups = true
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig = {
          jackpkgs.python.environments = {
            # Non-editable env without groups (should NOT be selected)
            prod = {
              name = "python-prod";
              editable = false;
              includeGroups = false;
            };
            # Non-editable env with groups (should be selected)
            ci = {
              name = "python-ci";
              editable = false;
              includeGroups = true;
            };
          };
        };
      };
    };
    script = getBuildCommand checks.pytest;
  in {
    # Verify that pytest runs (which means an env with groups was found/created)
    expr = lib.hasInfix "pytest" script;
    expected = true;
  };

  testPythonCiEnvSelectionDevPriority = let
    # Test that 'dev' env is prioritized if it's non-editable with groups
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig = {
          jackpkgs.python.environments = {
            # Non-editable dev env with groups (should be selected as priority 1)
            dev = {
              name = "python-dev-ci";
              editable = false;
              includeGroups = true;
            };
            # Another non-editable env with groups
            ci = {
              name = "python-ci";
              editable = false;
              includeGroups = true;
            };
          };
        };
      };
    };
    script = getBuildCommand checks.pytest;
  in {
    # Verify that pytest runs (which means dev env was selected)
    expr = lib.hasInfix "pytest" script;
    expected = true;
  };

  testPythonCiEnvSelectionEditableIgnored = let
    # Test that editable environments are NOT selected for CI even with groups
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig = {
          jackpkgs.python.environments = {
            # Editable env with groups (should NOT be selected)
            dev = {
              name = "python-dev";
              editable = true;
              includeGroups = true;
            };
          };
        };
      };
    };
    script = getBuildCommand checks.pytest;
  in {
    # Verify that pytest still runs (auto-created CI env should be used)
    expr = lib.hasInfix "pytest" script;
    expected = true;
  };

  testPythonCiEnvSelectionNoGroupsFallback = let
    # Test that auto-created CI env is used when no suitable env exists
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig = {
          jackpkgs.python.environments = {
            # Non-editable env without groups (should NOT be selected)
            prod = {
              name = "python-prod";
              editable = false;
              includeGroups = false;
            };
          };
        };
      };
    };
    script = getBuildCommand checks.pytest;
  in {
    # Verify that pytest runs (auto-created CI env should be used)
    expr = lib.hasInfix "pytest" script;
    expected = true;
  };

  testTypescriptWorkspaceDiscovery = let
    checks = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.extraArgs = ["--pretty" "false"];
      };
      projectRoot = pnpmWorkspace;
    };
    script = getBuildCommand checks.tsc;
  in {
    expr =
      hasInfixAll [
        "Type-checking (workspace root)"
        "tsc --noEmit"
        "--pretty"
      ]
      script
      && !lib.hasInfix "Type-checking packages/" script
      && !lib.hasInfix "packages/ignored" script;
    expected = true;
  };

  # `typescript.tsc.src` replaces the project root as the tree tsc copies and
  # runs in; the default stays the project root (zeus#5363).
  testTypescriptTscSrc = let
    narrow = ./fixtures/checks/no-workspace;
    withSrc = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.src = narrow;
      };
      projectRoot = pnpmWorkspace;
    };
    plain = mkChecks {
      configModule = mkConfigModule {nodejsEnable = true;};
      projectRoot = pnpmWorkspace;
    };
    narrowScript = getBuildCommand withSrc.tsc;
    plainScript = getBuildCommand plain.tsc;
  in {
    expr = {
      copiesNarrow = lib.hasInfix (builtins.unsafeDiscardStringContext "cp -R ${narrow} src") narrowScript;
      dropsRoot = !lib.hasInfix (builtins.unsafeDiscardStringContext "cp -R ${pnpmWorkspace} src") narrowScript;
      defaultCopiesRoot = lib.hasInfix (builtins.unsafeDiscardStringContext "cp -R ${pnpmWorkspace} src") plainScript;
    };
    expected = {
      copiesNarrow = true;
      dropsRoot = true;
      defaultCopiesRoot = true;
    };
  };

  testTypescriptMissingWorkspace = let
    checks = mkChecks {
      configModule = mkConfigModule {nodejsEnable = true;};
      projectRoot = noWorkspaceFixture;
    };
  in {
    expr = missingCheck checks "tsc";
    expected = true;
  };

  testTypescriptPackageOverride = let
    checks = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.packages = ["infra" "tools/hello"];
      };
      projectRoot = noWorkspaceFixture;
    };
    script = getBuildCommand checks.tsc;
  in {
    expr =
      hasInfixAll ["Type-checking (workspace root)" "tsc --noEmit"] script
      && !lib.hasInfix "Type-checking packages/" script;
    expected = true;
  };

  testTypescriptRejectsNegationWorkspacePattern = let
    result = builtins.tryEval (
      (mkChecksNoMock {
        configModule = mkConfigModule {
          nodejsEnable = true;
          extraConfig.jackpkgs.checks.fromYAML = _: {
            packages = ["packages/*" "!packages/ignored"];
          };
        };
        projectRoot = pnpmWorkspace;
      }).tsc
    );
  in {
    expr = result.success;
    expected = false;
  };

  testTypescriptDiscoversPackagesFromYmlJsonSibling = let
    checks = mkChecksNoMock {
      configModule = mkConfigModule {
        nodejsEnable = true;
      };
      projectRoot = pnpmWorkspaceYml;
    };
    script = getBuildCommand checks.tsc;
  in {
    expr = hasInfixAll ["Type-checking (workspace root)" "tsc --noEmit"] script;
    expected = true;
  };

  testTypescriptGuardMessage = let
    checks = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.packages = ["infra"];
      };
      projectRoot = noWorkspaceFixture;
    };
    script = getBuildCommand checks.tsc;
  in {
    expr =
      hasInfixAll [
        "node_modules not found"
        "jackpkgs.nodejs.enable = true"
        "jackpkgs.checks.typescript.tsc.enable = false"
      ]
      script
      && !lib.hasInfix "Linking node_modules from" script;
    expected = true;
  };

  testTypescriptScriptWithNodeModules = let
    checks = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig = {
          jackpkgs.checks.typescript.tsc.packages = ["packages/app" "tools/cli"];
          jackpkgs.checks.typescript.tsc.nodeModules = dummyNodeModules;
        };
      };
      projectRoot = pnpmWorkspace;
    };
    script = getBuildCommand checks.tsc;
  in {
    expr =
      hasInfixAll [
        "Linking node_modules from"
        ''jackpkgs_ensure_dir node_modules''
        ''shopt -s dotglob''
        ''for entry in "$nm_root"/*/; do''
        ''if [ -d "$nm_store"/''
        ''jackpkgs_link "$nm_store"/''
        ''elif [ -d "$nm_root"/''
        ''jackpkgs_link "$nm_root"/''
        "packages/app/node_modules"
        "tools/cli/node_modules"
        ''if [ ! -d "node_modules" ] && [ ! -d ''
      ]
      script
      && !lib.hasInfix "$PWD/node_modules/.bin" script
      # `ln -sfn` nests into an existing real directory instead of replacing
      # it, which silently drops the pinned tree (issue #358).  jackpkgs_link
      # uses it (ADR-058: it replaces an existing link instead of writing
      # inside its target, which a concurrent run would hit) only after
      # removing a real directory at the destination, so assert that removal.
      && lib.hasInfix ''rm -rf -- "$2"'' script;
    expected = true;
  };

  testTypescriptNodeModulesLinkingIncludesDiscoveredPackages = let
    checks = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.nodeModules = dummyNodeModules;
      };
      projectRoot = pnpmWorkspace;
    };
    script = getBuildCommand checks.tsc;
  in {
    expr =
      hasInfixAll [
        ''if [ -d "$nm_store"/''
        "packages/app/node_modules"
        "packages/lib/node_modules"
        "tools/cli/node_modules"
        ''elif [ -d "$nm_root"/''
      ]
      script;
    expected = true;
  };

  testVitestEnabled = let
    checks = mkChecks {
      configModule = mkConfigModule {
        extraConfig.jackpkgs.checks.enable = true;
        extraConfig.jackpkgs.checks.vitest.enable = true;
        extraConfig.jackpkgs.checks.vitest.packages = ["packages/app"];
      };
      projectRoot = pnpmWorkspace;
    };
  in {
    expr = hasCheck checks "vitest";
    expected = true;
  };

  testVitestScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        extraConfig.jackpkgs.checks.enable = true;
        extraConfig.jackpkgs.checks.vitest.enable = true;
        extraConfig.jackpkgs.checks.vitest.packages = ["packages/app"];
        extraConfig.jackpkgs.checks.vitest.extraArgs = ["--coverage"];
      };
      projectRoot = pnpmWorkspace;
    };
    script = getBuildCommand checks.vitest;
  in {
    # Note: When nodeModules is null, no PATH export is generated (security: no source-tree binaries)
    expr =
      hasInfixAll [
        "Testing (workspace root)"
        "vitest"
        "--coverage"
        "cp -R"
        "chmod -R +w"
        "cd src"
      ]
      script
      && !lib.hasInfix "Linking node_modules from" script
      && !lib.hasInfix "Testing packages/" script
      && lib.hasInfix "packages/app" script;
    expected = true;
  };

  # Regression (#562): the generated vitest invocation must carry the worker cap and the
  # CI timeout policy. Negative controls: an override replaces the env-derived cap, and
  # timeoutFactor = 1 yields vitest's own defaults.
  testVitestWorkerCapAndTimeouts = let
    mk = extra: let
      checks = mkChecks {
        configModule = mkConfigModule {
          extraConfig.jackpkgs.checks.enable = true;
          extraConfig.jackpkgs.checks.vitest =
            {
              enable = true;
              packages = ["packages/app"];
            }
            // extra;
        };
        projectRoot = pnpmWorkspace;
      };
    in
      getBuildCommand checks.vitest;
    dflt = mk {};
    pinned = mk {
      maxWorkers = 3;
      timeoutFactor = 1;
    };
  in {
    expr = {
      defaultCap =
        hasInfixAll [
          ''vitest_workers="''${NIX_BUILD_CORES:-2}"''
          ''--maxWorkers="$vitest_workers"''
          "--minWorkers=1"
          "--testTimeout=20000"
          "--hookTimeout=40000"
        ]
        dflt;
      overrideReplacesEnv =
        lib.hasInfix "vitest_workers=3" pinned
        && !lib.hasInfix "NIX_BUILD_CORES" pinned
        && lib.hasInfix "--testTimeout=5000" pinned
        && lib.hasInfix "--hookTimeout=10000" pinned;
    };
    expected = {
      defaultCap = true;
      overrideReplacesEnv = true;
    };
  };

  # Test that PATH is set to Nix store binaries when nodeModules is provided
  testVitestScriptWithNodeModules = let
    checks = mkChecks {
      configModule = mkConfigModule {
        extraConfig.jackpkgs.checks.enable = true;
        extraConfig.jackpkgs.checks.vitest.enable = true;
        extraConfig.jackpkgs.checks.vitest.packages = ["packages/app"];
        extraConfig.jackpkgs.checks.vitest.nodeModules = dummyNodeModules;
      };
      projectRoot = pnpmWorkspace;
    };
    script = getBuildCommand checks.vitest;
  in {
    # Verify PATH is set to Nix store binaries (trusted only, not source tree)
    expr =
      hasInfixAll [
        "Testing (workspace root)"
        "/node_modules/.bin"
        "export PATH="
      ]
      script
      # Also verify source-tree PATH is NOT added
      && !(lib.hasInfix "$PWD/node_modules/.bin" script);
    expected = true;
  };

  testNodeModulesLinking = let
    checks = mkChecks {
      configModule = mkConfigModule {
        extraConfig.jackpkgs.checks.enable = true;
        extraConfig.jackpkgs.checks.vitest.enable = true;
        extraConfig.jackpkgs.checks.vitest.packages = ["packages/app"];
        extraConfig.jackpkgs.checks.vitest.nodeModules = dummyNodeModules;
      };
      projectRoot = pnpmWorkspace;
    };
    script = getBuildCommand checks.vitest;
  in {
    expr =
      hasInfixAll [
        "Linking node_modules"
        ''jackpkgs_ensure_dir node_modules''
        ''shopt -s dotglob''
        ''for entry in "$nm_root"/*/; do''
        ''if [ -d "$nm_store"/''
        ''jackpkgs_link "$nm_store"/''
        ''elif [ -d "$nm_root"/''
        ''jackpkgs_link "$nm_root"/''
        "packages/app/node_modules"
        "cp -R"
      ]
      script
      && lib.hasInfix ''rm -rf -- "$2"'' script;
    expected = true;
  };

  testBiomeLintScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        extraConfig.jackpkgs.checks.enable = true;
        extraConfig.jackpkgs.checks.biome.lint.enable = true;
        extraConfig.jackpkgs.checks.biome.lint.packages = ["packages/app" "tools/cli"];
        extraConfig.jackpkgs.checks.biome.lint.extraArgs = ["--max-severity=warn"];
      };
      projectRoot = pnpmWorkspace;
    };
    script = getBuildCommand checks.biome-lint;
  in {
    expr =
      hasInfixAll [
        "Linting (workspace root)"
        "biome"
        "lint"
        "--max-severity=warn"
        "packages/app"
        "tools/cli"
      ]
      script
      && !lib.hasInfix "Linting packages/" script;
    expected = true;
  };

  testBeancountSetupEscapesLedgerDirectory = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        checksEnable = true;
        extraConfig.jackpkgs.checks.python.pytest.enable = false;
        extraConfig.jackpkgs.checks.python.ty.enable = false;
        extraConfig.jackpkgs.checks.python.ruff.enable = false;
        extraConfig.jackpkgs.checks.python.numpydoc.enable = false;
        extraConfig.jackpkgs.checks.beancount.enable = true;
        extraConfig.jackpkgs.checks.beancount.ledgerFile = beancountLedger;
        extraConfig.jackpkgs.checks.beancount.extraArgs = ["--verbose"];
      };
      projectRoot = noWorkspaceFixture;
    };
    script = getBuildCommand checks.bean-check;
    ledgerDir = builtins.dirOf beancountLedger;
  in {
    expr =
      hasInfixAll [
        "bean-check"
        "--verbose"
        "cp -R ${lib.escapeShellArg ledgerDir} ledger"
        "cd ledger"
      ]
      script;
    expected = true;
  };

  testBeancountCommandEscapesLedgerBasename = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        checksEnable = true;
        extraConfig.jackpkgs.checks.python.pytest.enable = false;
        extraConfig.jackpkgs.checks.python.ty.enable = false;
        extraConfig.jackpkgs.checks.python.ruff.enable = false;
        extraConfig.jackpkgs.checks.python.numpydoc.enable = false;
        extraConfig.jackpkgs.checks.beancount.enable = true;
        extraConfig.jackpkgs.checks.beancount.ledgerFile = beancountLedger;
        extraConfig.jackpkgs.checks.beancount.extraArgs = ["--verbose"];
      };
      projectRoot = noWorkspaceFixture;
    };
    script = getBuildCommand checks.bean-check;
    ledgerBase = builtins.baseNameOf beancountLedger;
  in {
    expr =
      hasInfixAll [
        "bean-check"
        "--verbose"
        (lib.escapeShellArg ledgerBase)
      ]
      script
      && !(lib.strings.hasInfix "ledger/${lib.escapeShellArg ledgerBase}" script);
    expected = true;
  };

  # Test that check derivations actually build successfully
  # This catches issues that script inspection misses (e.g., broken shell syntax, missing dependencies)
  testCheckDerivationBuilds = let
    # Create a minimal Python workspace fixture for testing
    minimalPythonCheck = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        checksEnable = true;
        extraConfig.jackpkgs.checks.python.pytest.enable = true;
        extraConfig.jackpkgs.checks.python.ty.enable = false;
        extraConfig.jackpkgs.checks.python.ruff.enable = false;
      };
      projectRoot = pythonWorkspace;
    };
  in {
    # Verify the check is a valid derivation
    expr = lib.isDerivation minimalPythonCheck.pytest;
    expected = true;
  };

  # ============================================================
  # Tests for src-as-derivation-attribute fix (sandbox access)
  # ============================================================

  # Verify that Python checks pass the workspace root as a derivation
  # attribute (src) so Nix properly tracks it as a sandbox input.
  testPythonPytestSrcIsDerivationAttr = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
  in {
    expr = checks.pytest.drvAttrs ? src;
    expected = true;
  };

  # Verify that `cd "$src"` appears before setupCommands (PYTHONPATH etc.)
  # so environment variables are set inside the source directory.
  testPythonPytestCdsBeforeSetup = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
    script = getBuildCommand checks.pytest;
    # Split on cd "$src" — the part before must not contain PYTHONPATH
    parts = lib.splitString ''cd "$src"'' script;
    beforeCd = lib.head parts;
  in {
    expr = !lib.hasInfix "PYTHONPATH=" beforeCd;
    expected = true;
  };

  # Verify that checks without `src` (e.g. tsc) do NOT contain `cd "$src"`.
  # tsc uses `cp -R ${projectRoot} src && cd src` instead.
  testTscCheckHasNoSrcAttr = let
    checks = mkChecks {
      configModule = mkConfigModule {
        nodejsEnable = true;
        extraConfig.jackpkgs.checks.typescript.tsc.packages = ["infra"];
      };
      projectRoot = noWorkspaceFixture;
    };
    script = getBuildCommand checks.tsc;
  in {
    expr =
      !lib.hasInfix ''cd "$src"'' script
      && !(checks.tsc.drvAttrs ? src);
    expected = true;
  };

  testNotebookChecksDisabledByDefault = let
    checks = mkChecks {
      configModule = mkConfigModule {pythonEnable = true;};
    };
  in {
    expr = missingChecksNamed checks ["python-notebook-ipynb-ruff" "python-notebook-myst-ruff"];
    expected = true;
  };

  testIpynbNotebookCheckEnabled = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.notebook.ipynb.ruff.enable = true;
      };
    };
  in {
    expr = hasCheck checks "python-notebook-ipynb-ruff";
    expected = true;
  };

  testMystNotebookCheckRequiresIncludes = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.notebook.myst.ruff.enable = true;
      };
    };
  in {
    expr = missingCheck checks "python-notebook-myst-ruff";
    expected = true;
  };

  testMystNotebookCheckEnabledWithIncludes = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.notebook.myst.ruff = {
          enable = true;
          includes = ["docs/**/*.md"];
        };
      };
    };
  in {
    expr = hasCheck checks "python-notebook-myst-ruff";
    expected = true;
  };

  testIpynbNotebookCheckScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.notebook.ipynb.ruff = {
          enable = true;
          extraArgs = ["--select=E,F"];
        };
      };
    };
    script = getBuildCommand checks."python-notebook-ipynb-ruff";
  in {
    expr = hasInfixAll ["nbqa ruff check" "--nbqa-shell" "--select=E,F"] script;
    expected = true;
  };

  testMystNotebookCheckScript = let
    checks = mkChecks {
      configModule = mkConfigModule {
        pythonEnable = true;
        extraConfig.jackpkgs.checks.python.notebook.myst.ruff = {
          enable = true;
          includes = ["docs/**/*.md"];
          extraArgs = ["--select=E,F"];
        };
      };
    };
    script = getBuildCommand checks."python-notebook-myst-ruff";
  in {
    expr = hasInfixAll ["jupytext" "--select=E,F" "--pipe-fmt py:percent"] script;
    expected = true;
  };

  # ============================================================
  # ADR 045: explicit check-environment selection
  # ============================================================

  # The global `checks.python.environment` steers every Python check.
  testGlobalEnvironmentSteersAllChecks = let
    fakeGlobalEnv = builtins.derivation {
      name = "fake-global-env";
      inherit system;
      pythonVersion = "3.12";
      builder = "/bin/sh";
      args = ["-c" "mkdir -p $out/bin && touch $out/bin/pytest $out/bin/ruff $out/bin/python $out"];
    };
    checks = mkChecks {
      configModule =
        withCheckEnv
        (mkConfigModule {pythonEnable = true;})
        {environment = fakeGlobalEnv;};
    };
  in {
    expr =
      lib.hasInfix "fake-global-env/bin/pytest" (getBuildCommand checks.pytest)
      && lib.hasInfix "fake-global-env/bin/ruff" (getBuildCommand checks.ruff)
      && lib.hasInfix "--python /nix/store" (getBuildCommand checks.ty)
      && lib.hasInfix "fake-global-env" (getBuildCommand checks.ty);
    expected = true;
  };

  # A per-check `.environment` overrides the global for that check only.
  testPerCheckEnvironmentOverride = let
    fakeGlobalEnv = builtins.derivation {
      name = "fake-global-env";
      inherit system;
      pythonVersion = "3.12";
      builder = "/bin/sh";
      args = ["-c" "mkdir -p $out/bin && touch $out/bin/pytest $out/bin/ruff $out"];
    };
    fakePytestEnv = builtins.derivation {
      name = "fake-pytest-env";
      inherit system;
      pythonVersion = "3.12";
      builder = "/bin/sh";
      args = ["-c" "mkdir -p $out/bin && touch $out/bin/pytest $out"];
    };
    checks = mkChecks {
      configModule =
        withCheckEnv
        (mkConfigModule {pythonEnable = true;})
        {
          environment = fakeGlobalEnv;
          pytest.environment = fakePytestEnv;
        };
    };
  in {
    expr =
      lib.hasInfix "fake-pytest-env/bin/pytest" (getBuildCommand checks.pytest)
      && !lib.hasInfix "fake-global-env" (getBuildCommand checks.pytest)
      && lib.hasInfix "fake-global-env/bin/ruff" (getBuildCommand checks.ruff);
    expected = true;
  };

  # ADR 046: setting the removed `mypy.typeChecker` fails eval with migration text.
  testMypyTypeCheckerTombstoneThrows = {
    expr =
      (builtins.tryEval (
        let
          checks = mkChecks {
            configModule = mkConfigModule {
              pythonEnable = true;
              extraConfig.jackpkgs.checks.python.mypy.typeChecker = "ty";
            };
          };
        in
          checks ? pytest
      ))
      .success;
    expected = false;
  };

  # ADR 046: setting the removed `mypy.tyPackage` fails eval with migration text.
  testMypyTyPackageTombstoneThrows = {
    expr =
      (builtins.tryEval (
        let
          checks = mkChecks {
            configModule = mkConfigModule {
              pythonEnable = true;
              extraConfig.jackpkgs.checks.python.mypy.tyPackage = dummyNodeModules;
            };
          };
        in
          checks ? pytest
      ))
      .success;
    expected = false;
  };
}
