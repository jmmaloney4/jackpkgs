# End-to-end checks for jackpkgs.rust against tests/fixtures/rust/workspace:
# the module's own outputs are built (cargo test runs inside each crate build),
# the binary is run, clippy is gated, and the devshell hook is run against a
# scratch "checkout". One derivation per concern so a failure names itself.
{
  inputs,
  lib,
  pkgs,
  system,
}: let
  mod = name: import (../modules/flake-parts + "/${name}.nix") {jackpkgsInputs = inputs;};
  fixtures = ./fixtures/rust;

  evalWith = devshellMode:
    (inputs.flake-parts.lib.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [
        (mod "pkgs")
        (mod "project-root")
        (mod "devshell")
        (mod "rust")
        {
          _module.check = false;
          jackpkgs.projectRoot = fixtures;
          jackpkgs.rust = {
            enable = true;
            workspaceRoot = fixtures + "/workspace";
            crates = {
              hello.subdir = "crates/hello";
              greeter.subdir = "crates/greeter";
            };
            devshell.vendoredSources = devshellMode;
          };
        }
      ];
    }).config.perSystem
    system;

  # The checks of another fixture workspace, with the test check on.
  checksOf = {
    workspace,
    checks ? {},
  }:
    ((inputs.flake-parts.lib.evalFlakeModule {inherit inputs;} {
        systems = [system];
        imports = [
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
            jackpkgs.checks.rust = lib.recursiveUpdate {test.enable = true;} checks;
          }
        ];
      }).config.perSystem
      system)
    .checks;

  good = checksOf {workspace = "good-test";};
  badClippy = checksOf {workspace = "bad-clippy";};
  badTest = checksOf {workspace = "bad-test";};

  # A check that must fail, and whose log must name `needle`: the failure is
  # the diagnostic asked for, not an unrelated build error.
  refusedWith = name: drv: needle:
    pkgs.runCommand "rust-fixture-${name}" {nativeBuildInputs = [pkgs.gnugrep];} ''
      grep -q ${lib.escapeShellArg needle} ${pkgs.testers.testBuildFailure drv}/testBuildFailure.log
      touch "$out"
    '';

  ps = evalWith "all";
  rustLib = import ../lib/rust-workspace.nix {inherit lib;};
  tc = ps.jackpkgs.rust.toolchain;

  # What the devshell would write for the git-dep fixture's lock, with the vendor
  # dir left as a placeholder (it only exists inside the check's sandbox).
  gitDepConfig = pkgs.writeText "git-dep-cargo-config.toml" (rustLib.cargoSourceConfig {
    lockFile = fixtures + "/git-dep/Cargo.lock";
    vendorDir = "@VENDOR@";
    mode = "git";
  });
  hookScript = pkgs.writeText "rust-devshell-hook.sh" ps.jackpkgs.outputs.rustDevShell.shellHook;
in {
  # buildRustPackage with doCheck = true: `cargo test` for each crate ran.
  build-hello = ps.packages.hello;
  build-greeter = ps.packages.greeter;

  clippy = ps.checks.rust-clippy;

  # --- jackpkgs.checks.rust (ADR-058): each check refuses its own defect only ---

  # The good workspace passes both checks.
  checks-good-clippy = good.rust-clippy;
  checks-good-test = good.rust-test;

  # A clippy warning fails clippy and not the test check.
  clippy-refuses-warning = refusedWith "clippy-refuses-warning" badClippy.rust-clippy "needless_return";
  test-ignores-clippy-warning = badClippy.rust-test;

  # A failing test fails the test check and not clippy.
  test-refuses-failing-test = refusedWith "test-refuses-failing-test" badTest.rust-test "net_connects";
  clippy-ignores-failing-test = badTest.rust-clippy;

  # denyWarnings = false lets the warning through, but not a deny-level lint.
  clippy-warning-allowed-when-not-denied =
    (checksOf {
      workspace = "bad-clippy";
      checks.clippy.denyWarnings = false;
    }).rust-clippy;
  clippy-error-fails-when-not-denied = refusedWith "clippy-error-fails-when-not-denied" (checksOf {
    workspace = "clippy-error";
    checks.clippy.denyWarnings = false;
  }).rust-clippy "eq_op";

  # extraArgs reach cargo: excluding the only noisy member, and skipping the
  # only failing test, make the same workspaces pass (the refusals above are
  # their controls).
  clippy-extra-args-exclude =
    (checksOf {
      workspace = "bad-clippy";
      checks.clippy.extraArgs = ["--exclude" "noisy"];
    }).rust-clippy;
  test-extra-args-skip =
    (checksOf {
      workspace = "bad-test";
      checks.test.extraArgs = ["--" "--skip" "net_connects"];
    }).rust-test;

  runs-the-binary = pkgs.runCommand "rust-fixture-runs-the-binary" {} ''
    test "$(${ps.packages.hello}/bin/hello)" = "hello, rust"
    touch "$out"
  '';

  # Real cargo against a lock with a git source. The source is unreachable
  # (example.invalid), so the build succeeds only if the generated tables match
  # the lock and redirect it to the vendor directory; cargo ignores a table that
  # does not match, silently, which no string comparison can show. The control
  # arm (no config) must fail, so a pass here is not "cargo needed no network".
  git-source-replacement = pkgs.runCommand "rust-fixture-git-source-replacement" {nativeBuildInputs = [tc.cargo tc.rustc pkgs.stdenv.cc pkgs.gnugrep pkgs.gnused];} ''
    export HOME="$TMPDIR/home" CARGO_HOME="$TMPDIR/cargo-home"
    mkdir -p "$HOME" "$CARGO_HOME"
    cp -r ${fixtures + "/git-dep"} app
    chmod -R u+w app
    cd app
    mv vendor "$TMPDIR/vendor"

    if cargo build --offline 2> control.txt; then
      echo "control arm built without a source replacement" >&2
      exit 1
    fi

    mkdir .cargo
    sed "s|@VENDOR@|$TMPDIR/vendor|" ${gitDepConfig} > .cargo/config.toml
    grep -q 'replace-with = "jackpkgs-vendored"' .cargo/config.toml
    cargo build --offline
    test "$(target/debug/git-dep-app)" = "42"

    touch "$out"
  '';

  # The hook writes a generated config pointing at the vendor tree, is
  # idempotent, and refuses to overwrite a hand-written file.
  devshell-hook = pkgs.runCommand "rust-fixture-devshell-hook" {nativeBuildInputs = [pkgs.coreutils pkgs.gnugrep];} ''
    root="$TMPDIR/checkout"
    mkdir -p "$root/workspace"
    touch "$root/flake.nix"
    cd "$root"

    bash ${hookScript}
    cfg="$root/workspace/.cargo/config.toml"
    head -1 "$cfg" | grep -q 'GENERATED by jackpkgs.rust'
    grep -q 'replace-with = "jackpkgs-vendored"' "$cfg"
    grep -q 'directory = "${ps.jackpkgs.outputs.rustCargoDeps}"' "$cfg"

    before="$(cat "$cfg")"
    bash ${hookScript}
    test "$before" = "$(cat "$cfg")"

    printf '[build]\njobs = 1\n' > "$cfg"
    bash ${hookScript} 2> warnings.txt
    grep -q 'leaving it alone' warnings.txt
    test "$(cat "$cfg")" = "$(printf '[build]\njobs = 1')"

    # A workspace directory missing under the flake root is reported, not created.
    mkdir "$TMPDIR/other"
    touch "$TMPDIR/other/flake.nix"
    cd "$TMPDIR/other"
    bash ${hookScript} 2> missing.txt
    grep -q 'no workspace directory' missing.txt
    test ! -e "$TMPDIR/other/workspace"

    touch "$out"
  '';
}
