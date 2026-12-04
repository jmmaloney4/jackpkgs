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
in {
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
      pinned = "12.24.0";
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
      namesPin = lib.hasInfix "pnpm@12.24.0" check.drvAttrs.buildCommand;
      noCheckWithoutPin = perSystem.checks ? pnpm-version-pin;
    };
    expected = {
      failsOnMismatch = true;
      namesPin = true;
      noCheckWithoutPin = false;
    };
  };
}
