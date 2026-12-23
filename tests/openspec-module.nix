# Tests for modules/flake-parts/openspec.nix option evaluation: the check and
# devshell wiring, the source set, and the refusals that happen at evaluation
# time. The check's behavior is `tests/openspec-check.nix`.
{
  lib,
  inputs,
}: let
  system = "x86_64-linux";
  flakeParts = inputs.flake-parts.lib;
  mod = name: import (../modules/flake-parts + "/${name}.nix") {jackpkgsInputs = inputs;};
  fixtures = ./fixtures/openspec;
  checkLib = import ../lib/openspec-check.nix {
    inherit lib;
    pkgs = inputs.nixpkgs.legacyPackages.${system};
  };

  url = "https://example.invalid/fixtures/openspec-presets.git";
  rev = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

  getPerSystemAt = projectRoot: openspecConfig:
    (flakeParts.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [
        (mod "pkgs")
        (mod "project-root")
        (mod "devshell")
        (mod "openspec")
        {
          _module.check = false;
          jackpkgs.projectRoot = projectRoot;
          jackpkgs.openspec = {enable = true;} // openspecConfig;
        }
      ];
    }).config.perSystem
    system;

  ps = getPerSystemAt (fixtures + "/plain") {};

  # `lib.hasInfix` is a regex match, which refuses strings that carry store context.
  hasInfix = needle: haystack: lib.hasInfix (builtins.unsafeDiscardStringContext needle) (builtins.unsafeDiscardStringContext haystack);

  refuses = f: !(builtins.tryEval (builtins.deepSeq f f)).success;
in {
  testCheckIsNamedOpenspecValidate = {
    expr = builtins.attrNames ps.checks;
    expected = ["openspec-validate"];
  };

  testDisabledModuleAddsNoCheck = {
    expr = builtins.attrNames (getPerSystemAt (fixtures + "/plain") {enable = lib.mkForce false;}).checks;
    expected = [];
  };

  # Opt-in: importing the module into a project with no openspec/ costs nothing.
  testDisabledModuleNeedsNoOpenspecDirectory = {
    expr = builtins.attrNames (getPerSystemAt ../lib {enable = lib.mkForce false;}).checks;
    expected = [];
  };

  testDefaultPackageIsJackpkgsOpenspec = {
    expr = lib.versionAtLeast ps.jackpkgs.openspec.package.version "2.4.0";
    expected = true;
  };

  testDevShellCarriesThePackage = {
    expr = builtins.elem ps.jackpkgs.openspec.package (ps.jackpkgs.outputs.openspecDevShell.buildInputs ++ ps.jackpkgs.outputs.openspecDevShell.nativeBuildInputs);
    expected = true;
  };

  testDevShellIsInShellInputs = {
    expr = builtins.elem ps.jackpkgs.outputs.openspecDevShell ps.jackpkgs.shell.inputsFrom;
    expected = true;
  };

  # root defaults to the project root, and may point elsewhere.
  testRootDefaultsToProjectRoot = let
    root = fixtures + "/linked";
    drv =
      (getPerSystemAt root {
        presets.${url} = {
          src = fixtures + "/collection";
          inherit rev;
        };
      }).checks.openspec-validate;
  in {
    expr = hasInfix "${checkLib.mkSource root}" drv.buildCommand;
    expected = true;
  };

  testRootOverride = {
    expr = hasInfix "${checkLib.mkSource (fixtures + "/plain")}" (getPerSystemAt ../lib {root = fixtures + "/plain";}).checks.openspec-validate.buildCommand;
    expected = true;
  };

  testMissingOpenspecDirectoryRefused = {
    expr = refuses (getPerSystemAt ../lib {}).checks.openspec-validate;
    expected = true;
  };

  # A revision that is not a full commit hash cannot be spelled.
  testShortRevRefused = {
    expr =
      refuses
      (getPerSystemAt (fixtures + "/plain") {
        presets.${url} = {
          src = fixtures + "/collection";
          rev = "aaaaaaa";
        };
      }).checks;
    expected = true;
  };

  testUppercaseRevRefused = {
    expr =
      refuses
      (getPerSystemAt (fixtures + "/plain") {
        presets.${url} = {
          src = fixtures + "/collection";
          rev = lib.toUpper rev;
        };
      }).checks;
    expected = true;
  };

  testSha256CommitAccepted = {
    expr =
      lib.hasInfix (lib.concatStrings (lib.genList (_: "a") 64))
      (getPerSystemAt (fixtures + "/plain") {
        presets.${url} = {
          src = fixtures + "/collection";
          rev = lib.concatStrings (lib.genList (_: "a") 64);
        };
      }).checks.openspec-validate.buildCommand;
    expected = true;
  };

  # Only openspec/ is the check's source, so editing the README of the
  # project does not rebuild the check.
  testSourceIsOnlyTheOpenspecDirectory = {
    expr = builtins.attrNames (builtins.readDir (checkLib.mkSource (fixtures + "/plain")));
    expected = ["openspec"];
  };

  testSourceKeepsTheWholeOpenspecTree = {
    expr = builtins.attrNames (builtins.readDir ((checkLib.mkSource (fixtures + "/plain")) + "/openspec/specs"));
    expected = ["greeter"];
  };

  testPresetArgs = {
    expr = checkLib.presetArgs {
      ${url} = {
        src = "/src";
        inherit rev;
      };
    };
    expected = "--preset ${lib.escapeShellArg url} ${rev} /src";
  };

  testNoPresetsNoArgs = {
    expr = checkLib.presetArgs {};
    expected = "";
  };
}
