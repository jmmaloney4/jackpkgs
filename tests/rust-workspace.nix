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

  # rust-version: hard-coded, inherited from [workspace.package], undeclared.
  # Each case has a control showing the resolver does not just return the root
  # value for every member.
  testRustVersionHardCoded = {
    expr = (rustLib.mkWorkspace {root = fixtures + "/rv-hard";}).rustVersion "crates/crate-a";
    expected = "9.0";
  };

  testRustVersionInherited = {
    expr = (rustLib.mkWorkspace {root = fixtures + "/rv-inherit";}).rustVersion "crates/crate-b";
    expected = "9.0";
  };

  # Control: the root declares one, but a member that does not inherit has none.
  testRustVersionRootValueNotInheritedImplicitly = {
    expr = (rustLib.mkWorkspace {root = fixtures + "/rv-root-only";}).rustVersion "crates/crate-c";
    expected = null;
  };

  testRustVersionUndeclared = {
    expr = workspace.rustVersion "crates/hello";
    expected = null;
  };

  # "9.0" and "9.0.0" are one version to cargo.
  testPadVersion = {
    expr = map rustLib.padVersion ["1" "1.75" "1.75.1"];
    expected = ["1.0.0" "1.75.0" "1.75.1"];
  };

  # The compiler's own version: fenix names its derivations by date, so the
  # version comes from the manifest's download URLs, and a date is never one.
  testSemverOrNull = {
    expr = map rustLib.semverOrNull ["1.75" "1.75.0" "2026-11-27" "rustc-1.75.0" ""];
    expected = ["1.75" "1.75.0" null null null];
  };

  testManifestRustcVersionFromUrls = {
    expr = rustLib.manifestRustcVersion {
      pkg.rustc.target = {
        aarch64-apple-darwin.url = "https://static.rust-lang.org/dist/2026-11-27/rustc-1.100.1-aarch64-apple-darwin.tar.gz";
        x86_64-unknown-linux-gnu.url = "https://static.rust-lang.org/dist/2026-11-27/rustc-1.100.1-x86_64-unknown-linux-gnu.tar.gz";
      };
    };
    expected = "1.100.1";
  };

  # Control: a manifest without a recognisable URL is null, not a guess.
  testManifestRustcVersionUnknownIsNull = {
    expr = map rustLib.manifestRustcVersion [{} {pkg.rustc.target.x.url = "https://example.invalid/rustc-nightly.tar.gz";}];
    expected = [null null];
  };

  # `rust-version.workspace = true` with no root value is a manifest cargo
  # refuses; refused here too rather than read as undeclared.
  testInheritWithoutRootValueRefused = {
    expr = refuses ((rustLib.mkWorkspace {root = fixtures + "/rv-orphan";}).rustVersion "crates/crate-d");
    expected = true;
  };

  testViolationsNameTheHardCodedMember = {
    expr = (rustLib.mkWorkspace {root = fixtures + "/rv-hard";}).rustVersionViolations "1.80.0";
    expected = [{member = "crates/crate-a"; declared = "9.0";}];
  };

  testViolationsNameTheInheritingMember = {
    expr = (rustLib.mkWorkspace {root = fixtures + "/rv-inherit";}).rustVersionViolations "1.80.0";
    expected = [{member = "crates/crate-b"; declared = "9.0";}];
  };

  # Control for both: a toolchain at or above the declared version is clean,
  # including when the declared version has fewer components than rustc's.
  testNoViolationWhenToolchainIsNewEnough = {
    expr = map (v: (rustLib.mkWorkspace {root = fixtures + "/rv-hard";}).rustVersionViolations v) ["9.0.0" "9.0" "10.1.0"];
    expected = [[] [] []];
  };

  testRootValueWithoutInheritanceIsNotAViolation = {
    expr = (rustLib.mkWorkspace {root = fixtures + "/rv-root-only";}).rustVersionViolations "1.80.0";
    expected = [];
  };

  # Only the member above the toolchain is named.
  testViolationsExcludeSatisfiedMembers = {
    expr = map (v: v.member) ((rustLib.mkWorkspace {root = fixtures + "/rv-mixed";}).rustVersionViolations "1.80.0");
    expected = ["crates/crate-high"];
  };
}
