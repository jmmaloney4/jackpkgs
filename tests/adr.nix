# Script-behavior tests for the adr-conflict-check package.
#
# Each attribute is a derivation that runs the script against a fixture
# directory and asserts the expected exit code.  Added to the flake's
# `checks` attrset so `nix flake check` executes them.
{
  pkgs,
  adr-conflict-check,
}: let
  fixtureRoot = ./fixtures/adr;

  # Run the script against a fixture dir.
  # shouldPass: true  → expect exit 0
  # shouldPass: false → expect exit 1 (any violation)
  mkAdrTest = {
    name,
    fixture,
    shouldPass,
    extraArgs ? [],
  }:
    pkgs.runCommand "adr-conflict-check-${name}" {} ''
      set +e
      ${pkgs.lib.getExe adr-conflict-check} --adr-dir "${fixtureRoot}/${fixture}" ${pkgs.lib.escapeShellArgs extraArgs}
      rc=$?
      set -e
      ${
        if shouldPass
        then ''
          if [ $rc -ne 0 ]; then
            echo "FAIL: expected exit 0 but got $rc"
            exit 1
          fi
        ''
        else ''
          if [ $rc -eq 0 ]; then
            echo "FAIL: expected non-zero exit but got 0"
            exit 1
          fi
        ''
      }
      touch $out
    '';
in {
  # A perfectly-numbered sequence (000-003) passes.
  clean = mkAdrTest {
    name = "clean";
    fixture = "adr-clean";
    shouldPass = true;
  };

  # Two files share number 002 — must fail.
  duplicate = mkAdrTest {
    name = "duplicate";
    fixture = "adr-duplicate";
    shouldPass = false;
  };

  # 003 is absent between 002 and 004 — must fail.
  gap = mkAdrTest {
    name = "gap";
    fixture = "adr-gap";
    shouldPass = false;
  };

  # A file doesn't start with NNN- — must fail.
  malformed = mkAdrTest {
    name = "malformed";
    fixture = "adr-malformed";
    shouldPass = false;
  };

  # Only README.md present; no ADRs yet — should pass (nothing to check).
  empty = mkAdrTest {
    name = "empty";
    fixture = "adr-empty";
    shouldPass = true;
  };

  # Filenames with spaces should still parse and count correctly.
  spaces = mkAdrTest {
    name = "spaces";
    fixture = "adr-spaces";
    shouldPass = true;
  };

  # A gap in the sequence is allowed when the missing number is declared
  # via --allow-skipped (legacy grandfathering).
  allowSkipped = mkAdrTest {
    name = "allow-skipped";
    fixture = "adr-allow-skipped";
    shouldPass = true;
    extraArgs = ["--allow-skipped" "002"];
  };

  # --allow-gaps accepts a gap (fixture adr-gap is missing 003)...
  allowGaps = mkAdrTest {
    name = "allow-gaps";
    fixture = "adr-gap";
    shouldPass = true;
    extraArgs = ["--allow-gaps"];
  };

  # ...but still rejects duplicates: uniqueness is the invariant that matters.
  allowGapsStillRejectsDuplicates = mkAdrTest {
    name = "allow-gaps-duplicate";
    fixture = "adr-duplicate";
    shouldPass = false;
    extraArgs = ["--allow-gaps"];
  };

  # ── status / supersession checks (opt-in flags) ──────────────────────────
  # Good corpus: every status shape parses, back-pointers are present, prose
  # "(amends ADR 001)" and *Superseded-by:* lines are not counted as claims,
  # links inside fences / URLs are ignored, template placeholder is skipped.
  supersessionGood = mkAdrTest {
    name = "supersession-good";
    fixture = "adr-supersession-good";
    shouldPass = true;
    extraArgs = ["--require-status" "--require-supersession-pointer" "--require-bidirectional" "--no-dangling-links" "--strict"];
  };

  # NEGATIVE CONTROL: ADR 002 supersedes 001 but 001 never got the
  # back-pointer — must fail. Same fixture passes with the flag off.
  supersessionMissingBackpointer = mkAdrTest {
    name = "supersession-missing-backpointer";
    fixture = "adr-supersession-missing-backpointer";
    shouldPass = false;
    extraArgs = ["--require-bidirectional"];
  };
  supersessionMissingBackpointerFlagOff = mkAdrTest {
    name = "supersession-missing-backpointer-flag-off";
    fixture = "adr-supersession-missing-backpointer";
    shouldPass = true;
  };

  # Checks 1 and 2 only warn (exit 0) without --strict, and fail with it.
  statusWarnsByDefault = mkAdrTest {
    name = "status-warns-by-default";
    fixture = "adr-status-bad";
    shouldPass = true;
    extraArgs = ["--require-status" "--require-supersession-pointer"];
  };
  statusStrictFails = mkAdrTest {
    name = "status-strict-fails";
    fixture = "adr-status-bad";
    shouldPass = false;
    extraArgs = ["--require-status" "--require-supersession-pointer" "--strict"];
  };
  pointerStrictFails = mkAdrTest {
    name = "pointer-strict-fails";
    fixture = "adr-status-bad";
    shouldPass = false;
    extraArgs = ["--require-supersession-pointer" "--strict"];
  };

  # Link to a nonexistent ADR file fails only under --no-dangling-links.
  danglingLink = mkAdrTest {
    name = "dangling-link";
    fixture = "adr-dangling-link";
    shouldPass = false;
    extraArgs = ["--no-dangling-links"];
  };
  danglingLinkFlagOff = mkAdrTest {
    name = "dangling-link-flag-off";
    fixture = "adr-dangling-link";
    shouldPass = true;
  };

  # index.md must not be flagged as malformed — it's a structural index page.
  # This is covered by the allow-skipped fixture which includes index.md.
  # The test passes because index.md is skipped and the gap is allowed.
}
