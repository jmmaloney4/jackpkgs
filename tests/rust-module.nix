# Tests for modules/flake-parts/rust.nix option evaluation: crate packages,
# the shared vendor tree, non-member refusal and devshell wiring. The build
# itself is exercised by the `rust-fixture-*` flake checks (flake.nix).
{
  lib,
  inputs,
}: let
  system = "x86_64-linux";
  flakeParts = inputs.flake-parts.lib;

  mod = name: import (../modules/flake-parts + "/${name}.nix") {jackpkgsInputs = inputs;};

  fixtures = ./fixtures/rust;

  getPerSystemAt = projectRoot: rustConfig:
    (flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [
        (mod "pkgs")
        (mod "project-root")
        (mod "devshell")
        (mod "rust")
        {
          _module.check = false;
          jackpkgs.projectRoot = projectRoot;
          jackpkgs.rust =
            {
              enable = true;
              workspaceRoot = fixtures + "/workspace";
            }
            // rustConfig;
        }
      ];
    }).config.perSystem
    system;

  getPerSystem = getPerSystemAt fixtures;

  # A project root that does not contain the workspace.
  elsewhere = ../lib;

  standardCrates = {
    hello.subdir = "crates/hello";
    greeter.subdir = "crates/greeter";
  };

  ps = getPerSystem {crates = standardCrates;};

  refuses = f: !(builtins.tryEval (builtins.deepSeq f f)).success;

  # Full evaluation for the check tests: choose the fixture workspace and set
  # any option, at the flake level (`cfg`) or per system (`psCfg`).
  evalFull = {
    workspace ? "workspace",
    extraModules ? [],
    cfg ? {},
    psCfg ? {},
  }: let
    ev = flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports =
        [
          (mod "pkgs")
          (mod "project-root")
          (mod "devshell")
          (mod "rust")
          {
            _module.check = false;
            jackpkgs.projectRoot = fixtures;
            jackpkgs.rust = {
              enable = true;
              workspaceRoot = fixtures + "/${workspace}";
            };
            perSystem = psCfg;
          }
          cfg
        ]
        ++ extraModules;
    };
  in {
    inherit (ev) config;
    ps = ev.config.perSystem system;
  };

  checkNames = args: builtins.attrNames (evalFull args).ps.checks;
  drvPathOf = args: name: (evalFull args).ps.checks.${name}.drvPath;
  testOn = {jackpkgs.checks.rust.test.enable = true;};
in {
  testPackagesAreTheCratesPlusVendorDir = {
    expr = builtins.attrNames ps.packages;
    expected = ["cargo-vendor-dir" "greeter" "hello"];
  };

  testClippyCheckPresentByDefault = {
    expr = builtins.attrNames ps.checks;
    expected = ["rust-clippy"];
  };

  testClippyCheckCanBeDisabled = {
    expr =
      builtins.attrNames
      (getPerSystem {
        crates = standardCrates;
        clippy.enable = false;
      }).checks;
    expected = [];
  };

  # One vendor tree: every crate, the exposed package and the output agree.
  testVendorTreeIsShared = {
    expr = lib.unique [
      ps.packages.hello.cargoDeps.drvPath
      ps.packages.greeter.cargoDeps.drvPath
      ps.packages.cargo-vendor-dir.drvPath
      ps.jackpkgs.outputs.rustCargoDeps.drvPath
    ];
    expected = [ps.packages.cargo-vendor-dir.drvPath];
  };

  testVersionsComeFromManifests = {
    expr = {
      hello = ps.packages.hello.version;
      greeter = ps.packages.greeter.version;
    };
    expected = {
      hello = "1.2.3";
      greeter = "0.3.0";
    };
  };

  testBuildsOnlyTheNamedSubdir = {
    expr = ps.packages.hello.buildAndTestSubdir;
    expected = "crates/hello";
  };

  # The `cargoUseSystemLibs` opt-out must reach every derivation.
  testSystemLibsOptOutApplied = {
    expr = ps.packages.hello.dontCargoUseSystemLibs;
    expected = true;
  };

  testExtraArgsAreMergedOver = {
    expr =
      (getPerSystem {
        crates.hello = {
          subdir = "crates/hello";
          extraArgs.meta.description = "from extraArgs";
        };
      }).packages.hello.meta.description;
    expected = "from extraArgs";
  };

  testSubdirOutsideWorkspaceMembersRefused = {
    expr = refuses (builtins.attrNames (getPerSystem {crates.bogus.subdir = "crates/scratch";}).packages);
    expected = true;
  };

  # literal-members is a valid virtual workspace with no Cargo.lock.
  testMissingCargoLockRefused = {
    expr = refuses (builtins.attrNames
      (getPerSystem {
        workspaceRoot = lib.mkForce (fixtures + "/literal-members");
        crates.a.subdir = "a";
      }).packages);
    expected = true;
  };

  testReservedCrateNameRefused = {
    expr = refuses (builtins.attrNames (getPerSystem {crates."cargo-vendor-dir".subdir = "crates/hello";}).packages);
    expected = true;
  };

  testDisabledModuleAddsNoPackages = {
    expr = builtins.attrNames (getPerSystem {enable = lib.mkForce false;}).packages;
    expected = [];
  };

  # Importing the module into a project with no Cargo.toml must cost nothing
  # while it is disabled: the workspace is only parsed when enabled.
  testDisabledModuleNeverReadsTheWorkspace = let
    ps = getPerSystemAt elsewhere {
      enable = lib.mkForce false;
      workspaceRoot = elsewhere;
    };
  in {
    expr = [(builtins.attrNames ps.packages) (builtins.attrNames ps.checks) ps.jackpkgs.shell.inputsFrom];
    expected = [[] [] []];
  };

  testDevShellIsInComposedShell = {
    # Compared by drvPath: `==` on derivation attrsets walks `pkgs` itself.
    expr = map (d: d.drvPath) ps.jackpkgs.shell.inputsFrom;
    expected = [ps.jackpkgs.outputs.rustDevShell.drvPath];
  };

  # The fixture lock has no git sources, so git mode removes a stale generated
  # file instead of writing one; `all` writes (crates.io is replaced).
  testDevShellHookGitModeWithoutGitSources = {
    expr = let
      hook = ps.jackpkgs.outputs.rustDevShell.shellHook;
    in {
      removes = lib.hasInfix "rm -f \"$jackpkgs_rust_cfg\"" hook;
      relativeToFlakeRoot = lib.hasInfix "/workspace/.cargo/config.toml" hook;
      neverClobbers = lib.hasInfix "leaving it alone" hook;
    };
    expected = {
      removes = true;
      relativeToFlakeRoot = true;
      neverClobbers = true;
    };
  };

  testDevShellHookAllModeInstallsConfig = {
    expr =
      lib.hasInfix "install -m 0644"
      (getPerSystem {
        crates = standardCrates;
        devshell.vendoredSources = "all";
      }).jackpkgs.outputs.rustDevShell.shellHook;
    expected = true;
  };

  # The workspace sits outside the project root, so the hook cannot map it to a
  # checkout path: refused, unless the hook is switched off.
  testWorkspaceOutsideProjectRootRefusedForHook = {
    expr = refuses (getPerSystemAt elsewhere {crates = standardCrates;}).jackpkgs.outputs.rustDevShell.shellHook;
    expected = true;
  };

  testWorkspaceOutsideProjectRootAllowedWhenHookOff = {
    expr =
      (getPerSystemAt elsewhere {
        crates = standardCrates;
        devshell.vendoredSources = "off";
      }).jackpkgs.outputs.rustDevShell.shellHook;
    expected = "";
  };

  testDevShellHookOffModeIsEmpty = {
    expr =
      (getPerSystem {
        crates = standardCrates;
        devshell.vendoredSources = "off";
      }).jackpkgs.outputs.rustDevShell.shellHook;
    expected = "";
  };

  # --- jackpkgs.checks.rust: clippy and test gates (ADR-058) ---------------

  testTestCheckAbsentByDefault = {
    expr = checkNames {};
    expected = ["rust-clippy"];
  };

  testTestCheckPresentWhenEnabled = {
    expr = checkNames {cfg = testOn;};
    expected = ["rust-clippy" "rust-test"];
  };

  # Output names are fixed whatever the member count (two members here).
  testOutputNamesAreFixedWithManyMembers = {
    expr = checkNames {
      cfg = testOn;
      workspace = "rv-satisfied";
    };
    expected = ["rust-clippy" "rust-test"];
  };

  testNoRustFmtCheckEver = {
    expr = lib.filter (lib.hasPrefix "rust-fmt") (checkNames {cfg = testOn;} ++ checkNames {});
    expected = [];
  };

  testClippyCanBeTurnedOffTestStays = {
    expr = checkNames {
      cfg = {
        jackpkgs.checks.rust.clippy.enable = false;
        jackpkgs.checks.rust.test.enable = true;
      };
    };
    expected = ["rust-test"];
  };

  # --- enablement ---

  testChecksEnableFollowsRustEnable = {
    expr = [
      (evalFull {}).config.jackpkgs.checks.rust.enable
      (evalFull {cfg.jackpkgs.rust.enable = lib.mkForce false;}).config.jackpkgs.checks.rust.enable
    ];
    expected = [true false];
  };

  testMasterSwitchRemovesRustChecks = {
    expr = checkNames {
      cfg = {
        jackpkgs.checks.rust.enable = false;
        jackpkgs.checks.rust.test.enable = true;
      };
    };
    expected = [];
  };

  testChecksWithoutRustModuleRefused = {
    expr = checkNames {
      cfg = {
        jackpkgs.rust.enable = lib.mkForce false;
        jackpkgs.checks.rust.enable = true;
      };
    };
    expectedError.type = "ThrownError";
    expectedError.msg = "jackpkgs\\.rust\\.enable";
  };

  # Twin: the same setting with the Rust module on passes.
  testChecksWithRustModulePass = {
    expr = checkNames {cfg.jackpkgs.checks.rust.enable = true;};
    expected = ["rust-clippy"];
  };

  # The Rust checks stand on their own: with no checks module (every other
  # test here) and with it present but its master switch off.
  testIndependentOfChecksEnableFalse = {
    expr = checkNames {
      extraModules = [(mod "lib") (mod "checks")];
      cfg.jackpkgs.checks.enable = false;
    };
    expected = ["rust-clippy"];
  };

  # --- old option paths are aliases ---

  testOldClippyEnableAlias = {
    expr = checkNames {cfg.jackpkgs.rust.clippy.enable = false;};
    expected = [];
  };

  testOldDenyWarningsAlias = {
    expr = lib.hasInfix "-D warnings" (evalFull {cfg.jackpkgs.rust.clippy.denyWarnings = false;}).ps.checks.rust-clippy.buildPhase;
    expected = false;
  };

  # Controls for the alias: the same setting on the new path, and the default.
  testNewDenyWarningsPathMatches = {
    expr = lib.hasInfix "-D warnings" (evalFull {cfg.jackpkgs.checks.rust.clippy.denyWarnings = false;}).ps.checks.rust-clippy.buildPhase;
    expected = false;
  };

  testDenyWarningsDefaultsOn = {
    expr = lib.hasInfix "-D warnings" (evalFull {}).ps.checks.rust-clippy.buildPhase;
    expected = true;
  };

  testOldNoiseNamesAlias = {
    expr = (evalFull {cfg.jackpkgs.rust.clippy.noiseNames = ["NOTES.md"];}).config.jackpkgs.checks.rust.noiseNames;
    expected = ["NOTES.md"];
  };

  # noiseNames is a list: without `uniq` the two paths would concatenate.
  testOldAndNewNoiseNamesConflictRefused = {
    expr = refuses (evalFull {
      cfg = {
        jackpkgs.rust.clippy.noiseNames = ["A"];
        jackpkgs.checks.rust.noiseNames = ["B"];
      };
    }).config.jackpkgs.checks.rust.noiseNames;
    expected = true;
  };

  testOldAndNewPathConflictRefused = {
    expr = refuses (checkNames {
      cfg = {
        jackpkgs.rust.clippy.enable = true;
        jackpkgs.checks.rust.clippy.enable = false;
      };
    });
    expected = true;
  };

  # --- generated command lines ---

  testClippyExtraArgsBeforeDenyTail = {
    expr = lib.hasInfix "--exclude noisy -- -D warnings" (evalFull {cfg.jackpkgs.checks.rust.clippy.extraArgs = ["--exclude" "noisy"];}).ps.checks.rust-clippy.buildPhase;
    expected = true;
  };

  testTestExtraArgsAppendedLast = {
    expr = lib.hasInfix "--workspace -j \"$NIX_BUILD_CORES\" -- --skip x\n" (evalFull {
      cfg = lib.recursiveUpdate testOn {jackpkgs.checks.rust.test.extraArgs = ["--" "--skip" "x"];};
    }).ps.checks.rust-test.buildPhase;
    expected = true;
  };

  testCommandsAreOfflineAndNeverIgnoreRustVersion = let
    ps = (evalFull {cfg = testOn;}).ps;
    phases = [ps.checks.rust-clippy.buildPhase ps.checks.rust-test.buildPhase];
  in {
    expr = {
      offline = map (lib.hasInfix "--offline") phases;
      ignores = map (lib.hasInfix "--ignore-rust-version") phases;
    };
    expected = {
      offline = [true true];
      ignores = [false false];
    };
  };

  # The checks build from the vendor tree the packages and devshell use.
  testChecksShareTheVendorTree = let
    ps = (evalFull {cfg = testOn;}).ps;
  in {
    expr = lib.unique [
      ps.checks.rust-clippy.cargoDeps.drvPath
      ps.checks.rust-test.cargoDeps.drvPath
      ps.packages.cargo-vendor-dir.drvPath
    ];
    expected = [ps.packages.cargo-vendor-dir.drvPath];
  };

  testPerSystemInputsReachTheChecks = let
    ps =
      (evalFull {
        cfg = testOn;
        psCfg = {pkgs, ...}: {
          jackpkgs.checks.rust = {
            nativeBuildInputs = [pkgs.hello];
            env.SQLX_OFFLINE = "true";
          };
        };
      }).ps;
    seen = c: [(lib.elem "hello" (map (p: p.pname or "") c.nativeBuildInputs)) (c.drvAttrs.SQLX_OFFLINE or null)];
  in {
    expr = map seen [ps.checks.rust-clippy ps.checks.rust-test];
    expected = [[true "true"] [true "true"]];
  };

  # Control: with nothing set, neither reaches the derivation.
  testPerSystemInputsAbsentByDefault = let
    c = (evalFull {}).ps.checks.rust-clippy;
  in {
    expr = [(lib.elem "hello" (map (p: p.pname or "") c.nativeBuildInputs)) (c.drvAttrs.SQLX_OFFLINE or null)];
    expected = [false null];
  };

  # The default toolchain's version is a real compiler version, not fenix's
  # release date (which would sort above every rust-version and pass the guard
  # silently).
  testDefaultToolchainVersionIsACompilerVersion = {
    expr = builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+" (evalFull {}).ps.jackpkgs.rust.toolchain.rustcVersion != null;
    expected = true;
  };

  # The guard reads `toolchain.rustcVersion`: a newer declared compiler admits
  # the member the default refuses, and null skips the guard (cargo refuses at
  # build time instead).
  testRustcVersionOverrideAdmitsNewerMember = {
    expr = checkNames {
      workspace = "rv-hard";
      psCfg.jackpkgs.rust.toolchain.rustcVersion = "10.0.0";
    };
    expected = ["rust-clippy"];
  };

  testNullRustcVersionSkipsTheGuard = {
    expr = checkNames {
      workspace = "rv-hard";
      psCfg.jackpkgs.rust.toolchain.rustcVersion = null;
    };
    expected = ["rust-clippy"];
  };

  # A custom compiler package whose name is not a plain version has none to
  # compare, so the guard skips instead of comparing a date.
  # A date is not spellable as the version, even set by hand.
  testDateRustcVersionRefused = {
    expr = refuses (evalFull {psCfg.jackpkgs.rust.toolchain.rustcVersion = "2026-11-27";}).ps.jackpkgs.rust.toolchain.rustcVersion;
    expected = true;
  };

  # Twin of the null case: a custom compiler whose version is a plain X.Y.Z
  # is read, and the guard then refuses a newer member.
  testCustomRustcWithVersionIsReadAndGuarded = let
    mk = workspace:
      evalFull {
        inherit workspace;
        psCfg = {pkgs, ...}: {
          jackpkgs.rust.toolchain.rustc = pkgs.hello // {
            name = "rustc-1.80.0";
            version = "1.80.0";
          };
        };
      };
  in {
    expr = {
      version = (mk "workspace").ps.jackpkgs.rust.toolchain.rustcVersion;
      refusesNewer = refuses (builtins.attrNames (mk "rv-hard").ps.checks);
    };
    expected = {
      version = "1.80.0";
      refusesNewer = true;
    };
  };

  # Clippy and test both off: nothing is forced, as before this change.
  testNoCheckOutputsForcesNothing = {
    expr = checkNames {
      workspace = "rv-hard";
      cfg.jackpkgs.checks.rust.clippy.enable = false;
    };
    expected = [];
  };

  testCustomRustcWithoutVersionYieldsNull = {
    expr =
      (evalFull {
        psCfg = {pkgs, ...}: {
          jackpkgs.rust.toolchain.rustc = pkgs.hello // {
            name = "rustc-stable-2026-11-27";
            version = "2026-11-27";
          };
        };
      }).ps.jackpkgs.rust.toolchain.rustcVersion;
    expected = null;
  };

  # --- the lock check reaches the checks attrset ---

  testMissingLockRefusedThroughChecks = {
    expr = checkNames {workspace = "literal-members";};
    expectedError.type = "ThrownError";
    expectedError.msg = "Cargo\\.lock is missing";
  };

  # --- toolchain satisfies the manifest ---

  testHardCodedRustVersionAboveToolchainRefused = {
    expr = checkNames {workspace = "rv-hard";};
    expectedError.type = "ThrownError";
    expectedError.msg = "crates/crate-a \\(rust-version 9\\.0\\).*jackpkgs\\.rust\\.toolchain";
  };

  testInheritedRustVersionAboveToolchainRefused = {
    expr = checkNames {workspace = "rv-inherit";};
    expectedError.type = "ThrownError";
    expectedError.msg = "crates/crate-b \\(rust-version 9\\.0\\)";
  };

  # The message carries the toolchain's own version, so a reader sees both.
  testRefusalNamesTheToolchainVersion = {
    expr = checkNames {workspace = "rv-hard";};
    expectedError.type = "ThrownError";
    expectedError.msg = "rustc is [0-9]+\\.[0-9]+";
  };

  # Only the member above the toolchain is named; crate-ok is satisfied.
  testMixedWorkspaceNamesOnlyTheOffendingMember = {
    expr = checkNames {workspace = "rv-mixed";};
    expectedError.type = "ThrownError";
    expectedError.msg = "rust-version of crates/crate-high \\(rust-version 9\\.0\\)\\. Set";
  };

  # Twins of the refusals above.
  testRootRustVersionWithoutInheritancePasses = {
    expr = checkNames {workspace = "rv-root-only";};
    expected = ["rust-clippy"];
  };

  testSatisfiedAndUndeclaredRustVersionPasses = {
    expr = checkNames {workspace = "rv-satisfied";};
    expected = ["rust-clippy"];
  };

  # With the checks off the guard does not run: the master switch means off.
  testGuardSkippedWhenChecksOff = {
    expr = checkNames {
      workspace = "rv-hard";
      cfg.jackpkgs.checks.rust.enable = false;
    };
    expected = [];
  };

  # --- source cut and re-keying ---

  testNoiseEditDoesNotRekey = let
    d = w: drvPathOf {
      cfg = testOn;
      workspace = w;
    };
  in {
    expr = map (n: d "rekey-base" n == d "rekey-changelog" n) ["rust-clippy" "rust-test"];
    expected = [true true];
  };

  # Control: a source edit does re-key, so the equality above is not a check
  # that never looks at the source.
  testSourceEditRekeys = let
    d = w: drvPathOf {
      cfg = testOn;
      workspace = w;
    };
  in {
    expr = map (n: d "rekey-base" n == d "rekey-src" n) ["rust-clippy" "rust-test"];
    expected = [false false];
  };

  testNoiseNamesIsSharedAndConfigurable = let
    d = w: drvPathOf {
      cfg = lib.recursiveUpdate testOn {jackpkgs.checks.rust.noiseNames = ["NOTES.md"];};
      workspace = w;
    };
    both = f: map f ["rust-clippy" "rust-test"];
  in {
    expr = {
      changelogRekeys = both (n: d "rekey-base" n != d "rekey-changelog" n);
      notesStable = both (n: d "rekey-base" n == d "rekey-notes" n);
    };
    expected = {
      changelogRekeys = [true true];
      notesStable = [true true];
    };
  };

  # Control for noiseNames: by default a NOTES.md edit re-keys.
  testNotesEditRekeysByDefault = {
    expr = drvPathOf {workspace = "rekey-base";} "rust-clippy" == drvPathOf {workspace = "rekey-notes";} "rust-clippy";
    expected = false;
  };

  # --- formatting stays with treefmt ---

  testTreefmtOwnsRustfmtAndRustModuleLeavesItAlone = let
    fmtEval = edition:
      evalFull {
        extraModules = [(mod "fmt")];
        psCfg = lib.optionalAttrs (edition != null) {treefmt.programs.rustfmt.edition = edition;};
      };
    withRust = fmtEval null;
    bare =
      (flakeParts.evalFlakeModule {inherit inputs;} {
        systems = [system];
        imports = [
          (mod "pkgs")
          (mod "project-root")
          (mod "fmt")
          {
            _module.check = false;
            jackpkgs.projectRoot = fixtures;
          }
        ];
      }).config.perSystem
      system;
  in {
    expr = {
      treefmtCheck = withRust.ps.checks ? treefmt;
      rustfmtOn = withRust.ps.treefmt.programs.rustfmt.enable;
      sameEdition = withRust.ps.treefmt.programs.rustfmt.edition == bare.treefmt.programs.rustfmt.edition;
      userEdition = (fmtEval "2021").ps.treefmt.programs.rustfmt.edition;
    };
    expected = {
      treefmtCheck = true;
      rustfmtOn = true;
      sameEdition = true;
      userEdition = "2021";
    };
  };
}
