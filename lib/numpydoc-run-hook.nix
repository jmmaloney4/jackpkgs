# Shared wrapper around numpydoc.hooks.validate_docstrings.run_hook.
{
  pkgs,
  lib,
}: let
  runnerSource = builtins.readFile ./numpydoc-run-hook.py;
in {
  /**
  Build a `jackpkgs-numpydoc-run-hook` executable.

  - Pre-commit: invoke with matched `.py` paths (no `--walk`).
  - Nix check: invoke with `--walk` from inside the check `src` tree.

  `ignore` is wired from `jackpkgs.checks.python.numpydoc.ignore`; config
  for checks/exclusions comes from `[tool.numpydoc_validation]` in the project.
  */
  makeNumpydocRunHook = {
    pythonEnv,
    ignore ? [],
  }: let
    pythonVersion =
      if pythonEnv != null && pythonEnv ? pythonVersion
      then pythonEnv.pythonVersion
      else lib.versions.majorMinor (pythonEnv.version or "3.12");
    ignoreJson = builtins.toJSON ignore;
    runnerPy = pkgs.writeText "jackpkgs-numpydoc-run-hook.py" runnerSource;
  in
    pkgs.writeShellApplication {
      name = "jackpkgs-numpydoc-run-hook";
      runtimeInputs = [pythonEnv];
      text = ''
        export PYTHONPATH="${pythonEnv}/lib/python${pythonVersion}/site-packages\''${PYTHONPATH:+:$PYTHONPATH}"
        export JACKPKGS_NUMPYDOC_IGNORE='${ignoreJson}'
        exec ${pythonEnv}/bin/python ${runnerPy} "$@"
      '';
    };
}
