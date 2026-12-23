# Tests for the nodeModules derivation built by modules/flake-parts/nodejs.nix
{
  lib,
  inputs,
}: let
  system = "x86_64-linux";
  flakeParts = inputs.flake-parts.lib;

  pkgsModule = import ../modules/flake-parts/pkgs.nix {jackpkgsInputs = inputs;};
  shellModule = import ../modules/flake-parts/devshell.nix {jackpkgsInputs = inputs;};
  nodejsModule = import ../modules/flake-parts/nodejs.nix {jackpkgsInputs = inputs;};
  # Provides _module.args.jackpkgsLib, which nodejs.nix needs once anything
  # forces `checks` (the pnpm-version-pin check); consumers get it via all.nix.
  libModule = import ../modules/flake-parts/lib.nix {jackpkgsInputs = inputs;};

  evalPerSystem = extra:
    (flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [
        pkgsModule
        libModule
        shellModule
        nodejsModule
        {
          _module.check = false;
          jackpkgs.nodejs = {
            enable = true;
            pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
            projectRoot = ./fixtures/integration/simple-pnpm;
          };
        }
        extra
      ];
    }).config.perSystem
    system;

  perSystem =
    (flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [
        pkgsModule
        libModule
        shellModule
        nodejsModule
        {
          _module.check = false;
          jackpkgs.nodejs = {
            enable = true;
            pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
            projectRoot = ./fixtures/checks/pnpm-workspace;
          };
        }
      ];
    }).config.perSystem
    system;

  attrs = perSystem.jackpkgs.outputs.nodeModules.drvAttrs;

  filesetFixtureRoot = ./fixtures/nodejs-pnpm-install-fileset;
  evalNodeModulesDrv = projectRoot:
    (evalPerSystem {
      jackpkgs.nodejs.projectRoot = lib.mkForce projectRoot;
    }).jackpkgs.outputs.nodeModules.drvPath;
in {
  # ci-node-modules-link (room-of-requirement/seven#1068) is opt-in, like
  # sector7's `node_modules: nix`; on, all three appear; on without a lockfile,
  # evaluation refuses.
  testCiNodeModulesLinkOffByDefault = let
    withLock = evalPerSystem {};
  in {
    expr = {
      check = withLock.checks ? ci-node-modules-link;
      command = withLock.packages ? ci-node-modules-link;
      output = withLock.jackpkgs.outputs.ciNodeModulesLink;
    };
    expected = {
      check = false;
      command = false;
      output = null;
    };
  };

  testCiNodeModulesLinkOptIn = let
    optedIn = evalPerSystem {jackpkgs.nodejs.ciNodeModulesLink = true;};
  in {
    expr = {
      check = optedIn.checks ? ci-node-modules-link;
      command = optedIn.packages ? ci-node-modules-link;
      output = optedIn.jackpkgs.outputs.ciNodeModulesLink.name;
    };
    expected = {
      check = true;
      command = true;
      output = "ci-node-modules-link";
    };
  };

  testCiNodeModulesLinkRefusesWithoutLockfile = let
    noLock =
      (flakeParts.evalFlakeModule {inherit inputs;} {
        systems = [system];
        imports = [
          pkgsModule
          libModule
          shellModule
          nodejsModule
          {
            _module.check = false;
            jackpkgs.nodejs = {
              enable = true;
              ciNodeModulesLink = true;
              pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
              projectRoot = ./fixtures/checks/pnpm-workspace;
            };
          }
        ];
      }).config.perSystem
      system;
  in {
    expr = noLock.packages ? ci-node-modules-link;
    expectedError.type = "ThrownError";
    expectedError.msg = "needs a pnpm-lock.yaml";
  };

  # jackpkgs#528: node_modules (and pnpmDeps) src is a pnpm-input fileset only.
  testNodeModulesDrvPathStableOnUnrelatedFileChange = let
    a = evalNodeModulesDrv (filesetFixtureRoot + "/with-extra-a");
    b = evalNodeModulesDrv (filesetFixtureRoot + "/with-extra-b");
  in {
    expr = a == b;
    expected = true;
  };

  testNodeModulesDrvPathChangesOnPackageJsonEdit = let
    unchanged = evalNodeModulesDrv (filesetFixtureRoot + "/with-extra-a");
    bumped = evalNodeModulesDrv (filesetFixtureRoot + "/pkg-bump");
  in {
    expr = unchanged != bumped;
    expected = true;
  };

  # The install source accepts every shape `projectRoot` takes in consumers,
  # and each narrows to the same tree as a plain path does. A string is the
  # default (`inputs.self.outPath`); lib.sources values are what a consumer
  # that pre-filters its root passes (cavinsresearch/zeus).
  testNodeModulesAcceptsStringProjectRoot = let
    root = filesetFixtureRoot + "/with-extra-a";
  in {
    expr = evalNodeModulesDrv "${root}";
    expected = evalNodeModulesDrv root;
  };

  testNodeModulesAcceptsFilteredProjectRoot = let
    root = filesetFixtureRoot + "/with-extra-a";
  in {
    expr = map evalNodeModulesDrv [
      (lib.cleanSource root)
      (lib.fileset.toSource {
        inherit root;
        fileset = root;
      })
      # filtered from a string, as `lib.cleanSource inputs.self.outPath` is
      (lib.cleanSource "${root}")
    ];
    expected = lib.replicate 3 (evalNodeModulesDrv root);
  };

  # The caller's filter still applies, and pnpmInstallExtraFileset (written
  # against the unfiltered tree) still adds to it.
  testPnpmInstallSourceKeepsCallerFilterAndExtraFileset = let
    helpers = import ../lib/nodejs-helpers.nix {inherit lib;};
    root = filesetFixtureRoot + "/with-extra-a";
    filtered = lib.cleanSourceWith {
      src = root;
      filter = path: _: baseNameOf path != "package.json";
    };
    contents = extraFileset: let
      src = helpers.nodejs.mkPnpmInstallSource {
        projectRoot = filtered;
        fromYAML = _: {};
        inherit extraFileset;
      };
    in
      builtins.attrNames (builtins.readDir src);
  in {
    expr = {
      narrowed = contents lib.fileset.empty;
      extra = contents (root + "/index.js");
    };
    expected = {
      narrowed = ["pnpm-lock.yaml"];
      extra = ["index.js" "pnpm-lock.yaml"];
    };
  };

  # #449: auditTmpdir is skipped (it dominates fixup and guards nothing in a
  # pnpm tree), but fixup itself still runs, so patchShebangs and the ADR-047
  # noBrokenSymlinks guard stay in force.
  testNodeModulesFixupContract = {
    expr = {
      noAuditTmpdir = attrs.noAuditTmpdir or false;
      dontFixup = attrs.dontFixup or false;
      dontPatchShebangs = attrs.dontPatchShebangs or false;
      dontCheckForBrokenSymlinks = attrs.dontCheckForBrokenSymlinks or false;
    };
    expected = {
      noAuditTmpdir = true;
      dontFixup = false;
      dontPatchShebangs = false;
      dontCheckForBrokenSymlinks = false;
    };
  };

  # seven#761: the packageManager pin parser (pure).
  testPnpmPinFromPackageJson = let
    helpers = import ../lib/nodejs-helpers.nix {inherit lib;};
  in {
    expr = {
      pinned = helpers.nodejs.pnpmPinFromPackageJson ./fixtures/nodejs-pnpm-pin/package.json;
      missingFile = helpers.nodejs.pnpmPinFromPackageJson ./fixtures/nodejs-pnpm-pin/absent.json;
      noField = helpers.nodejs.pnpmPinFromPackageJson ./fixtures/checks/pnpm-workspace/package.json;
      prerelease = helpers.nodejs.pnpmPinFromPackageJson ./fixtures/nodejs-pnpm-pin-prerelease/package.json;
    };
    expected = {
      pinned = "12.30.1";
      missingFile = null;
      noField = null;
      prerelease = "11.0.0-rc.3";
    };
  };

  # The pin is interpolated into shell, and package.json is repository
  # content: a pnpm@ value that is not plain semver throws at eval instead of
  # reaching a shell (or silently skipping the check).
  testPnpmPinRejectsShellMetacharacters = let
    helpers = import ../lib/nodejs-helpers.nix {inherit lib;};
  in {
    expr = helpers.nodejs.pnpmPinFromPackageJson ./fixtures/nodejs-pnpm-pin-injection/package.json;
    expectedError.type = "ThrownError";
    expectedError.msg = "is not pnpm@<semver>";
  };

  # A pin that differs from the devshell's pnpm yields a failing
  # pnpm-version-pin check; no pin means no check at all.
  testPnpmVersionPinCheck = let
    pinnedSystem =
      (flakeParts.evalFlakeModule {inherit inputs;} {
        systems = [system];
        imports = [
          pkgsModule
          libModule
          shellModule
          nodejsModule
          {
            _module.check = false;
            jackpkgs.nodejs = {
              enable = true;
              pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
              projectRoot = ./fixtures/nodejs-pnpm-pin;
            };
          }
        ];
      }).config.perSystem
      system;
    check = pinnedSystem.checks.pnpm-version-pin;
  in {
    expr = {
      failsOnMismatch = lib.hasInfix "exit 1" check.drvAttrs.buildCommand;
      namesPin = lib.hasInfix "pnpm@12.30.1" check.drvAttrs.buildCommand;
      noCheckWithoutPin = perSystem.checks ? pnpm-version-pin;
    };
    expected = {
      failsOnMismatch = true;
      namesPin = true;
      noCheckWithoutPin = false;
    };
  };

  # jackpkgs#pnpm-override: with `pnpmPackage = packages.pnpm_12_pinned` the
  # fixture's `packageManager: pnpm@12.30.1` pin equals the package's version,
  # so the check is the passing (`touch $out`) branch. Positive control for
  # testPnpmVersionPinCheck above, which asserts the failing branch against
  # the default pnpm_11 on the same fixture.
  testPnpmVersionPinCheckPassesWithPinnedPackage = let
    pinnedPnpm = inputs.nixpkgs.legacyPackages.${system}.callPackage ../pkgs/pnpm {};
    check =
      ((flakeParts.evalFlakeModule {inherit inputs;} {
          systems = [system];
          imports = [
            pkgsModule
            libModule
            shellModule
            nodejsModule
            {
              _module.check = false;
              jackpkgs.nodejs = {
                enable = true;
                pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
                projectRoot = ./fixtures/nodejs-pnpm-pin;
              };
              # pnpmPackage is a per-system option.
              perSystem = {jackpkgs.nodejs.pnpmPackage = pinnedPnpm;};
            }
          ];
        }).config.perSystem
        system).checks.pnpm-version-pin;
  in {
    expr = {
      pinnedVersion = pinnedPnpm.version;
      passes = !(lib.hasInfix "exit 1" check.drvAttrs.buildCommand);
    };
    expected = {
      pinnedVersion = "12.30.1";
      passes = true;
    };
  };
}
