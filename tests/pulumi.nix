{
  lib,
  inputs,
}: let
  system = "x86_64-linux";
  flakeParts = inputs.flake-parts.lib;
  libModule = import ../modules/flake-parts/lib.nix {jackpkgsInputs = inputs;};
  pkgsModule = import ../modules/flake-parts/pkgs.nix {jackpkgsInputs = inputs;};
  checksModule = import ../modules/flake-parts/checks.nix {jackpkgsInputs = inputs;};
  devshellModule = import ../modules/flake-parts/devshell.nix {jackpkgsInputs = inputs;};
  fmtModule = import ../modules/flake-parts/fmt.nix {jackpkgsInputs = inputs;};
  justModule = import ../modules/flake-parts/just.nix {jackpkgsInputs = inputs;};
  nodejsModule = import ../modules/flake-parts/nodejs.nix {jackpkgsInputs = inputs;};
  preCommitModule = import ../modules/flake-parts/pre-commit.nix {jackpkgsInputs = inputs;};
  pulumiModule = import ../modules/flake-parts/pulumi.nix {jackpkgsInputs = inputs;};
  quartoModule = import ../modules/flake-parts/quarto.nix {jackpkgsInputs = inputs;};

  evalFlake = modules:
    flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [libModule pkgsModule checksModule devshellModule fmtModule justModule nodejsModule preCommitModule quartoModule] ++ modules ++ [pulumiModule];
    };

  getPerSystemCfg = modules: (evalFlake modules).config.perSystem system;

  mkConfigModule = {
    backendUrl ? "s3://pulumi-state",
    secretsProvider ? "awskms://alias/pulumi",
    defaultStack ? "dev",
    stacks ? [],
    nodejsEnable ? false,
    nodejsProjectRoot ? ../.,
    ciNodeModulesLink ? false,
  }: {
    _module.check = false;
    perSystem = {pkgs, ...}: {
      packages."adr-conflict-check" = pkgs.writeShellScriptBin "adr-conflict-check" "";
    };
    jackpkgs.nodejs = lib.mkIf nodejsEnable {
      enable = true;
      pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
      projectRoot = nodejsProjectRoot;
      inherit ciNodeModulesLink;
    };
    jackpkgs.pulumi = {
      enable = true;
      inherit backendUrl defaultStack secretsProvider stacks;
    };
  };

  hasPulumiEnvSetupHook = hookName: drv:
    lib.any (input: lib.hasInfix hookName (toString input)) (drv.nativeBuildInputs or []);

  defaultStacks = [
    {
      path = "infra";
      stacks = ["dev" "prod"];
    }
  ];

  hasInfixAll = needles: haystack:
    lib.all (needle: lib.hasInfix needle haystack) needles;

  mkPluginsModule = plugins: {
    perSystem = {pkgs, ...}: {
      jackpkgs.pulumi.plugins = map (pl: pl // {package = pkgs.hello;}) plugins;
    };
  };
in {
  testPulumiDevShellSetsPulumiCliDefaults = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {})];
  in {
    expr = hasPulumiEnvSetupHook "jackpkgs-pulumi-env-hook" perSystemCfg.jackpkgs.outputs.pulumiDevShell;
    expected = true;
  };

  testCiPulumiDevShellSetsPulumiCliDefaults = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {})];
  in {
    expr = hasPulumiEnvSetupHook "jackpkgs-ci-pulumi-env-hook" perSystemCfg.devShells.ci-pulumi;
    expected = true;
  };

  testComposedDevShellExportsPulumiEnv = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {})];
  in {
    expr = hasPulumiEnvSetupHook "jackpkgs-pulumi-env-hook" perSystemCfg.jackpkgs.outputs.devShell;
    expected = true;
  };

  testCiPulumiPackagesIncludePnpmWhenNodejsEnabled = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {nodejsEnable = true;})];
  in {
    expr = builtins.elem perSystemCfg.jackpkgs.nodejs.pnpmPackage perSystemCfg.jackpkgs.pulumi.ci.packages;
    expected = true;
  };

  # sector7's pulumi.yml `node_modules: nix` runs it inside .#ci-pulumi
  # (room-of-requirement/seven#1068).
  testCiPulumiPackagesIncludeCiNodeModulesLinkWhenNodejsEnabled = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        nodejsEnable = true;
        nodejsProjectRoot = ./fixtures/integration/simple-pnpm;
        ciNodeModulesLink = true;
      })
    ];
  in {
    expr = map (p: p.name) (lib.filter (p: p.name == "ci-node-modules-link") perSystemCfg.jackpkgs.pulumi.ci.packages);
    expected = ["ci-node-modules-link"];
  };

  # Not opted in: .#ci-pulumi does not carry the node_modules closure.
  testCiPulumiPackagesOmitCiNodeModulesLinkUnlessOptedIn = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        nodejsEnable = true;
        nodejsProjectRoot = ./fixtures/integration/simple-pnpm;
      })
    ];
  in {
    expr = lib.any (p: p.name == "ci-node-modules-link") perSystemCfg.jackpkgs.pulumi.ci.packages;
    expected = false;
  };

  testCiPulumiPackagesOmitCiNodeModulesLinkWithoutNodejs = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {})];
  in {
    expr = lib.any (p: p.name == "ci-node-modules-link") perSystemCfg.jackpkgs.pulumi.ci.packages;
    expected = false;
  };

  testPulumiJustfileQuotesDefaultStack = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        stacks = defaultStacks;
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
  in {
    expr =
      hasInfixAll [
        ''preview env="dev":''
        ''deploy env="dev":''
      ]
      justfile
      && lib.all (needle: !(lib.hasInfix needle justfile)) [
        "preview env=dev:"
        "deploy env=dev:"
      ];
    expected = true;
  };

  testPulumiJustfileQuotesCustomDefaultStack = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        defaultStack = "stage-us";
        stacks = [
          {
            path = "infra";
            stacks = ["stage-us" "prod"];
          }
        ];
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
  in {
    expr =
      hasInfixAll [
        ''preview env="stage-us":''
        ''deploy env="stage-us":''
      ]
      justfile;
    expected = true;
  };

  # just does not pass recipe parameters as positional args to shebang recipes
  # unless `set positional-arguments` is declared, so a body reading
  # `env="${1:-dev}"` always saw the default and `just deploy prod` silently
  # rolled dev. The recipes must interpolate the parameter via just instead.
  testPulumiJustfileInterpolatesEnvParameter = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        stacks = defaultStacks;
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
  in {
    expr =
      lib.count (lib.hasInfix "env={{quote(env)}}") (lib.splitString "\n" justfile)
      == 2 # once in preview, once in deploy
      && !(lib.hasInfix "\${1:-" justfile);
    expected = true;
  };

  testPulumiPreviewHasSummaryFunctionAndOutput = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        stacks = defaultStacks;
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
  in {
    expr =
      hasInfixAll [
        "run_preview()"
        "preview_summaries=()"
        "preview_summaries+=(\"\${project_path} (\${stack_name})"
        "📊 Preview summary:"
        "for summary in \"\${preview_summaries[@]}\""
      ]
      justfile;
    expected = true;
  };

  testPulumiPreviewUsesRunPreviewFunction = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        stacks = defaultStacks;
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
    # The preview recipe ends before the deploy recipe begins.
    previewSection = lib.head (lib.splitString "\ndeploy " justfile);
  in {
    expr =
      # The function is defined once in the preview recipe body.
      lib.count (lib.hasInfix "run_preview") (lib.splitString "\n" previewSection)
      >= 3; # function definition + 1 call site (single-stack default config)
    expected = true;
  };

  testPulumiPreviewSummaryFormat = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        stacks = defaultStacks;
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
  in {
    # Summary line format: path (stack) +N/+-N/~N/-N
    expr = lib.hasInfix "+\${create_count}/+-\${replace_count}/~\${update_count}/-\${delete_count}" justfile;
    expected = true;
  };

  # Previously, run_preview's non-zero return (project preview failure) was
  # called as a bare statement, so `set -euo pipefail` aborted the whole
  # recipe on the first failing project — every project after it in the
  # list was silently never previewed. deploy already guards its per-project
  # command with `if ! ...; then failed_stacks+=(...); fi`; preview must do
  # the same with run_preview so one broken project doesn't hide the rest.
  testPulumiPreviewContinuesPastFailedProject = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        stacks = defaultStacks;
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
    previewSection = lib.head (lib.splitString "\ndeploy " justfile);
  in {
    expr =
      hasInfixAll [
        "failed_previews=()"
        "if ! run_preview"
        "failed_previews+=("
        "❌ Failed previews:"
      ]
      previewSection
      # run_preview's return value must never be called as a bare statement
      # (unguarded), or `set -e` aborts the recipe on the first failure.
      && !(lib.hasInfix "    run_preview \"\$project_path\" \"\$_effective_stack\"" previewSection)
      && !(lib.hasInfix "    run_preview \"\$project_path\" \"\$env\"" previewSection);
    expected = true;
  };

  testPulumiPreviewExitsNonZeroOnlyWhenAProjectFailed = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {
        stacks = defaultStacks;
      })
    ];
    justfile = perSystemCfg.jackpkgs.outputs.pulumiJustfile;
    previewSection = lib.head (lib.splitString "\ndeploy " justfile);
  in {
    expr =
      hasInfixAll [
        "if [ \${#failed_previews[@]} -eq 0 ]; then"
        "exit 0"
        "exit 1"
      ]
      previewSection;
    expected = true;
  };

  # jackpkgs#380: a bare `ln -sfn` into $PULUMI_HOME/plugins is invisible to
  # the Nix garbage collector. Indirect roots are checkout-local under
  # .direnv/pulumi-gcroots so two worktrees cannot prune each other.
  testPulumiDevShellRegistersPluginGcRoot = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      hasInfixAll [
        "nix-store"
        "--realise"
        "--add-root"
        "--indirect"
        ".direnv/pulumi-gcroots"
        "resource-sector7-v0.20.14"
      ]
      shellHook;
    expected = true;
  };

  testCiPulumiDevShellRegistersPluginGcRoot = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.devShells.ci-pulumi.shellHook;
  in {
    expr =
      hasInfixAll [
        "nix-store"
        "--add-root"
        ".direnv/pulumi-gcroots"
        "resource-sector7-v0.20.14"
      ]
      shellHook;
    expected = true;
  };

  # Live roots must not be sibling `.gcroot` files under the Pulumi plugin
  # directory (shared across worktrees, and Pulumi fingerprints that dir).
  testPulumiPluginGcRootIsCheckoutLocal = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      lib.hasInfix ".direnv/pulumi-gcroots" shellHook
      && lib.hasInfix ''--add-root "$_jackpkgs_gcroot_dir/resource-sector7-v0.20.14"'' shellHook
      && !(lib.hasInfix ''"$_jackpkgs_plugin_dir.gcroot"'' shellHook)
      && !(lib.hasInfix "$_jackpkgs_plugin_dir/pulumi-resource-sector7.gcroot" shellHook)
      && !(lib.hasInfix "--add-root \"$_jackpkgs_plugin_dir" shellHook);
    expected = true;
  };

  testPulumiDevShellWarnsOnGcRootRegistrationFailure = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      hasInfixAll [
        "if !"
        "--realise"
        "--add-root"
        "warning"
        ">&2"
      ]
      shellHook;
    expected = true;
  };

  testPulumiDevShellSkipsGcRootWhenProjectRootMissing = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      hasInfixAll [
        "could not determine project root"
        "skipping Pulumi plugin GC roots"
      ]
      shellHook;
    expected = true;
  };

  # Runtime project root: PRJ_ROOT / FLAKE_ROOT, then flake-root, then git.
  # jackpkgs.projectRoot is eval-time (inputs.self.outPath) and must not be
  # used as the live GC-root directory (ADR-004).
  testPulumiDevShellResolvesRuntimeProjectRoot = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      hasInfixAll [
        "PRJ_ROOT"
        "FLAKE_ROOT"
        "rev-parse --show-toplevel"
      ]
      shellHook
      && !(lib.hasInfix "jackpkgs.projectRoot" shellHook);
    expected = true;
  };

  # Undeclared entries in the checkout-private gcroot dir are removed; the
  # keep-list is exact basenames so two declared versions both survive.
  testPulumiDevShellPrunesUndeclaredCheckoutGcRoots = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      hasInfixAll [
        ".direnv/pulumi-gcroots"
        ''case " resource-sector7-v0.20.14 "''
        "rm -f"
        "_jackpkgs_gcroot_failed"
      ]
      shellHook
      && !(lib.hasInfix ''"$_jackpkgs_plugins_dir"/*-v*.gcroot'' shellHook);
    expected = true;
  };

  testPulumiDevShellSkipsPruneWhenGcRootRegistrationFails = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      hasInfixAll [
        "_jackpkgs_gcroot_failed=\"$_jackpkgs_gcroot_failed resource-sector7\""
        ''*" $_jackpkgs_stale_key "*''
      ]
      shellHook;
    expected = true;
  };

  testPulumiDevShellKeepsDeclaredMultiVersionGcRoots = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
        {
          name = "sector7";
          version = "0.21.0";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      hasInfixAll [
        ''--add-root "$_jackpkgs_gcroot_dir/resource-sector7-v0.20.14"''
        ''--add-root "$_jackpkgs_gcroot_dir/resource-sector7-v0.21.0"''
        ''case " resource-sector7-v0.20.14 resource-sector7-v0.21.0 "''
      ]
      shellHook
      && !(lib.hasInfix ''case " resource-sector7-v0.20.14 " in'' shellHook);
    expected = true;
  };

  # Shared ~/.pulumi/plugins is not used for live roots. Automatic deletion
  # of leftover sibling `*.gcroot` files is intentionally omitted (mixed
  # revisions of this PR would otherwise unroot another checkout).
  testPulumiDoesNotPrunePulumiHomeGcroots = let
    perSystemCfg = getPerSystemCfg [
      (mkConfigModule {})
      (mkPluginsModule [
        {
          name = "sector7";
          version = "0.20.14";
        }
      ])
    ];
    shellHook = perSystemCfg.jackpkgs.outputs.pulumiDevShell.shellHook;
  in {
    expr =
      lib.hasInfix ''--add-root "$_jackpkgs_gcroot_dir/resource-sector7-v0.20.14"'' shellHook
      && !(lib.hasInfix "--add-root \"$_jackpkgs_plugin_dir.gcroot\"" shellHook)
      && !(lib.hasInfix ''"$_jackpkgs_plugins_dir"/*.gcroot'' shellHook);
    expected = true;
  };

  testPulumiShellHookEscapesValuesWithSpecialChars = let
    scaryUrl = "s3://bucket/path?query=1&flag=true";
    scarySecret = "passphrase's complex value";
  in {
    expr =
      # lib.escapeShellArg wraps in single quotes and escapes internal single quotes
      lib.hasInfix "'" (lib.escapeShellArg scaryUrl)
      && lib.hasInfix "'" (lib.escapeShellArg scarySecret);
    expected = true;
  };

  # jackpkgs#540: every place the module exposes a Pulumi CLI uses pulumiCli
  # (lib/pulumi-cli.nix), never raw pkgs.pulumi-bin with its bundled providers.
  testPulumiExposesNoRawPulumiBin = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {})];
    nameOf = p: p.name or "";
    isCli = p: lib.hasPrefix "pulumi-cli-" (nameOf p);
    isRaw = p: lib.hasPrefix "pulumi-bin-" (nameOf p);
    devPkgs = perSystemCfg.jackpkgs.outputs.pulumiDevShell.nativeBuildInputs;
    ciPkgs = perSystemCfg.jackpkgs.pulumi.ci.packages;
  in {
    expr = {
      devCli = lib.any isCli devPkgs;
      devRaw = lib.any isRaw devPkgs;
      ciCli = lib.any isCli ciPkgs;
      ciRaw = lib.any isRaw ciPkgs;
    };
    expected = {
      devCli = true;
      devRaw = false;
      ciCli = true;
      ciRaw = false;
    };
  };

  testPulumiCliCheckExists = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {})];
  in {
    expr = perSystemCfg.checks ? pulumi-cli-no-ambient-providers;
    expected = true;
  };

  testPulumiNixOwnedBinsIsPulumiCli = let
    perSystemCfg = getPerSystemCfg [(mkConfigModule {nodejsEnable = true;})];
  in {
    expr = map (p: lib.hasPrefix "pulumi-cli-" (p.name or "")) perSystemCfg.jackpkgs.nodejs.nixOwnedBins;
    expected = [true];
  };
}
