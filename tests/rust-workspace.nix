# Tests for lib/rust-workspace.nix: workspace member derivation and cargo
# source-replacement rendering. Pure helper tests, no flake-parts evaluation
# (see the jackpkgs-nix-unit-test-writing skill, "test pure library helpers").
{lib}: let
  rustLib = import ../lib/rust-workspace.nix {inherit lib;};
  fixtures = ./fixtures/rust;

  workspace = rustLib.mkWorkspace {root = fixtures + "/workspace";};
  literal = rustLib.mkWorkspace {root = fixtures + "/literal-members";};

  refuses = value: !(builtins.tryEval (builtins.deepSeq value value)).success;
in {
  # `crates/*` expands to the crates holding a manifest, minus `exclude`.
  testGlobMembersHonourExclude = {
    expr = workspace.members;
    expected = ["crates/greeter" "crates/hello"];
  };

  testLiteralMembersAreNormalized = {
    expr = literal.members;
    expected = ["a" "b/inner" "c"];
  };

  testVersionResolvesWorkspaceInheritance = {
    expr = workspace.version "crates/greeter";
    expected = "0.3.0";
  };

  testVersionReadsOwnManifest = {
    expr = workspace.version "crates/hello";
    expected = "1.2.3";
  };

  testIsMember = {
    expr = map workspace.isMember ["crates/hello" "./crates/hello/" "crates/scratch" "crates"];
    expected = [true true false false];
  };

  testAssertMemberAccepts = {
    expr = workspace.assertMember {
      crate = "hello";
      subdir = "crates/hello";
    };
    expected = true;
  };

  # The excluded crate exists on disk but is not a member: refusing it is the
  # point of the assertion.
  testAssertMemberRefusesExcludedCrate = {
    expr = refuses (workspace.assertMember {
      crate = "scratch";
      subdir = "crates/scratch";
    });
    expected = true;
  };

  testRootPackageWorkspaceRefused = {
    expr = refuses (rustLib.mkWorkspace {root = fixtures + "/root-package";}).members;
    expected = true;
  };

  testMemberWithoutManifestRefused = {
    expr = refuses (rustLib.mkWorkspace {root = fixtures + "/missing-member";}).members;
    expected = true;
  };

  testUnsupportedGlobRefused = {
    expr = refuses (rustLib.mkWorkspace {root = fixtures + "/bad-glob";}).members;
    expected = true;
  };

  testParseGitSourceRev = {
    expr = rustLib.parseGitSource "git+https://github.com/example/x?rev=abc#abcdef";
    expected = {
      url = "https://github.com/example/x";
      kind = "rev";
      ref = "abc";
    };
  };

  testParseGitSourceDefaultBranch = {
    expr = rustLib.parseGitSource "git+https://github.com/example/x#abcdef";
    expected = {
      url = "https://github.com/example/x";
      kind = null;
      ref = null;
    };
  };

  # Two lock packages from one source collapse to one table; crates.io and
  # path packages never get a git table.
  testGitModeReplacesGitSourcesOnly = {
    expr = rustLib.cargoSourceConfig {
      lockFile = fixtures + "/git-lock/Cargo.lock";
      vendorDir = "/vendor";
      mode = "git";
    };
    expected = ''
      [source."git+https://github.com/example/from-rev?rev=0123456789abcdef0123456789abcdef01234567"]
      git = "https://github.com/example/from-rev"
      rev = "0123456789abcdef0123456789abcdef01234567"
      replace-with = "jackpkgs-vendored"

      [source."git+https://github.com/example/from-tag?tag=v0.2.0"]
      git = "https://github.com/example/from-tag"
      tag = "v0.2.0"
      replace-with = "jackpkgs-vendored"

      [source."git+https://github.com/example/default"]
      git = "https://github.com/example/default"
      replace-with = "jackpkgs-vendored"


      [source.jackpkgs-vendored]
      directory = "/vendor"
    '';
  };

  testAllModeAlsoReplacesCratesIo = {
    expr = lib.hasPrefix "[source.crates-io]\nreplace-with = \"jackpkgs-vendored\"\n" (rustLib.cargoSourceConfig {
      lockFile = fixtures + "/git-lock/Cargo.lock";
      vendorDir = "/vendor";
      mode = "all";
    });
    expected = true;
  };

  # No git sources in the lock: nothing to replace, so no config at all.
  testGitModeWithoutGitSourcesIsEmpty = {
    expr = rustLib.cargoSourceConfig {
      lockFile = fixtures + "/workspace/Cargo.lock";
      vendorDir = "/vendor";
      mode = "git";
    };
    expected = "";
  };

  testUnknownModeRefused = {
    expr = refuses (rustLib.cargoSourceConfig {
      lockFile = fixtures + "/workspace/Cargo.lock";
      vendorDir = "/vendor";
      mode = "bogus";
    });
    expected = true;
  };
}
