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
}
