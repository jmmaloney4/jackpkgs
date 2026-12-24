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

  # ADR-058: jackpkgs.nodejs.worktreeLinks.enable (off by default) is the one switch
  # for the shellHook's automatic links and the pnpm wrapper.  Off, a consumer's
  # shell entry is what it was before: it links nothing, adds neither command to
  # the shell, prints the same hints under the same conditions, and there is no
  # jackpkgs-node-link check.
  testNodeLinkOffByDefault = let
    off = evalPerSystem {};
    shell = off.jackpkgs.outputs.nodejsDevShell;
    hook = shell.drvAttrs.shellHook;
    names = map (p: p.name or "") shell.nativeBuildInputs;
  in {
    expr = {
      check = off.checks ? jackpkgs-node-link;
      runsLinker = lib.hasInfix "jackpkgs-node-link" hook;
      linkerOnPath = lib.any (n: lib.hasPrefix "jackpkgs-node-link" n) names;
      guardOnPath = lib.elem "pnpm" names;
      installHint = lib.hasInfix "no node_modules in this checkout; run 'jackpkgs-node-install'" hook;
      farmHint = lib.hasInfix ''[ -L "$PWD/node_modules/.pnpm" ]'' hook;
    };
    expected = {
      check = false;
      runsLinker = false;
      linkerOnPath = false;
      guardOnPath = false;
      installHint = true;
      farmHint = true;
    };
  };

  testNodeLinkWithOptionOn = let
    on = evalPerSystem {jackpkgs.nodejs.worktreeLinks.enable = true;};
    shell = on.jackpkgs.outputs.nodejsDevShell;
    hook = shell.drvAttrs.shellHook;
    names = map (p: p.name or "") shell.nativeBuildInputs;
  in {
    expr = {
      check = on.checks ? jackpkgs-node-link;
      runsLinker = lib.hasInfix "JACKPKGS_NODE_LINK_QUIET=1 jackpkgs-node-link" hook;
      linkerOnPath = lib.any (n: lib.hasPrefix "jackpkgs-node-link" n) names;
      guardOnPath = lib.elem "pnpm" names;
      # Found from the nearest lockfile, never past a .git.
      walksToProjectRoot = lib.hasInfix ''[ ! -e "$jackpkgs_ws/.git" ]'' hook;
    };
    expected = {
      check = true;
      runsLinker = true;
      linkerOnPath = true;
      guardOnPath = true;
      walksToProjectRoot = true;
    };
  };

  # An enabled switch without a lockfile is a misconfiguration, not a silent no-op.
  testNodeLinkRefusesWithoutLockfile = let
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
              worktreeLinks.enable = true;
              pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
              projectRoot = ./fixtures/checks/pnpm-workspace;
            };
          }
        ];
      }).config.perSystem
      system;
  in {
    expr = noLock.jackpkgs.outputs.nodejsDevShell.drvPath;
    expectedError.type = "ThrownError";
    expectedError.msg = "worktreeLinks.enable needs a pnpm-lock.yaml";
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

  # A `file:` / `link:` target is relative to the package that declares it.
  # `packages/app` declaring `file:../../vendor/dep` is `vendor/dep` under the
  # project root: the install source holds it (and not its siblings), and
  # evaluation does not refuse the `..`. (seven: deploy/platform/cnpg declares
  # `file:../backup/sdks/b2`.)
  testPnpmInstallSourceResolvesFileDepRelativeToPackage = let
    helpers = import ../lib/nodejs-helpers.nix {inherit lib;};
    fromYAML = f: builtins.fromJSON (builtins.readFile (lib.removeSuffix ".yaml" (toString f) + ".json"));
    src = helpers.nodejs.mkPnpmInstallSource {
      projectRoot = ./fixtures/nodejs-pnpm-file-deps;
      inherit fromYAML;
    };
  in {
    expr = {
      hasDep = builtins.pathExists (src + "/vendor/dep/package.json");
      hasDepSources = builtins.pathExists (src + "/vendor/dep/index.js");
      hasManifest = builtins.pathExists (src + "/packages/app/package.json");
      hasUnrelated = builtins.pathExists (src + "/vendor/unrelated/notes.txt");
    };
    expected = {
      hasDep = true;
      hasDepSources = true;
      hasManifest = true;
      hasUnrelated = false;
    };
  };

  # The nodeModules derivation of the same tree evaluates (it threw before).
  testNodeModulesEvaluatesWithFileDepOutsidePackage = {
    expr = lib.hasSuffix ".drv" (evalNodeModulesDrv ./fixtures/nodejs-pnpm-file-deps);
    expected = true;
  };

  # A target that leaves the project root cannot be in any fileset: refuse it
  # at evaluation instead of building from a source that lacks it.
  testPnpmInstallSourceRefusesFileDepOutsideRoot = let
    helpers = import ../lib/nodejs-helpers.nix {inherit lib;};
    fromYAML = f: builtins.fromJSON (builtins.readFile (lib.removeSuffix ".yaml" (toString f) + ".json"));
  in {
    expr = helpers.nodejs.mkPnpmInstallSource {
      projectRoot = ./fixtures/nodejs-pnpm-file-deps/escape;
      inherit fromYAML;
    };
    expectedError.type = "ThrownError";
    expectedError.msg = "leaves the workspace root";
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
