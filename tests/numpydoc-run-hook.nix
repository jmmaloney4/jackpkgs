# Behaviour tests for jackpkgs-numpydoc-run-hook (jackpkgs#532).
{pkgs}: let
  lib = pkgs.lib;
  numpydocHookLib = import ../lib/numpydoc-run-hook.nix {inherit pkgs lib;};

  numpydocEnv = pkgs.python312.withPackages (ps: [ps.numpydoc]);

  mkRunHook = ignore:
    numpydocHookLib.makeNumpydocRunHook {
      pythonEnv = numpydocEnv;
      inherit ignore;
    };

  badFixture = ./fixtures/numpydoc/bad;
  goodFixture = ./fixtures/numpydoc/good;

  defaultHook = mkRunHook [];
  ignoreAllHook = mkRunHook ["ES01" "PR01" "RT01" "SA01" "EX01"];
in {
  bad-docstring-fails =
    pkgs.runCommand "numpydoc-run-hook-bad-docstring-fails" {
      nativeBuildInputs = [defaultHook];
    } ''
      cd ${badFixture}
      set +e
      log=$(${lib.getExe defaultHook} bad.py 2>&1)
      rc=$?
      set -e
      if [ "$rc" -eq 0 ]; then
        echo "expected non-zero exit for bad docstring, got 0"
        echo "$log"
        exit 1
      fi
      case "$log" in
        *"ES01"*|*"PR01"*|*"RT01"*) ;;
        *)
          echo "expected numpydoc finding codes in output, got:"
          echo "$log"
          exit 1
          ;;
      esac
      touch "$out"
    '';

  good-docstring-passes =
    pkgs.runCommand "numpydoc-run-hook-good-docstring-passes" {
      nativeBuildInputs = [defaultHook];
    } ''
      cd ${goodFixture}
      ${lib.getExe defaultHook} good.py
      touch "$out"
    '';

  walk-mode-bad-fails =
    pkgs.runCommand "numpydoc-run-hook-walk-mode-bad-fails" {
      nativeBuildInputs = [defaultHook];
    } ''
      cd ${badFixture}
      set +e
      log=$(${lib.getExe defaultHook} --walk 2>&1)
      rc=$?
      set -e
      [ "$rc" -ne 0 ] || {
        echo "expected --walk to fail on bad fixture"
        echo "$log"
        exit 1
      }
      touch "$out"
    '';

  ignore-option-passes =
    pkgs.runCommand "numpydoc-run-hook-ignore-option-passes" {
      nativeBuildInputs = [ignoreAllHook];
    } ''
      cd ${badFixture}
      ${lib.getExe ignoreAllHook} bad.py
      touch "$out"
    '';

  no-files-exits-zero =
    pkgs.runCommand "numpydoc-run-hook-no-files-exits-zero" {
      nativeBuildInputs = [defaultHook];
    } ''
      cd ${badFixture}
      ${lib.getExe defaultHook}
      touch "$out"
    '';
}
