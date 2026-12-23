# Behavioral tests for lib/openspec-check.sh and jackpkgs.openspec: the script
# is run against fixtures, so each refusal is observed and not read off the
# source. One derivation per concern so a failure names itself.
#
# The refusal cases run the script against a stand-in `openspec` whose
# `validate` always succeeds. A refusal then can only have come from the
# script's own checks: a validator that failed for some other reason cannot be
# mistaken for it. The pass cases run the real CLI.
{
  inputs,
  lib,
  pkgs,
  system,
  openspec,
}: let
  checkLib = import ../lib/openspec-check.nix {inherit pkgs lib;};
  fixtures = ./fixtures/openspec;

  url = "https://example.invalid/fixtures/openspec-presets.git";
  rev = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
  otherRev = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
  collection = fixtures + "/collection";

  # An `openspec` that reports `version` and accepts everything.
  standIn = version:
    pkgs.writeShellScriptBin "openspec" ''
      if [ "''${1:-}" = --version ]; then echo ${version}; fi
      exit 0
    '';
  real = checkLib.mkCheckScript {package = openspec;};
  lenient = version: checkLib.mkCheckScript {package = standIn version;};

  # A project made on the spot: `config` is the whole of openspec/config.yaml.
  project = name: config:
    pkgs.runCommand "openspec-fixture-${name}" {} ''
      mkdir -p "$out/openspec"
      cp ${pkgs.writeText "config.yaml" config} "$out/openspec/config.yaml"
    '';
  preset = "--preset ${lib.escapeShellArg url} ${rev} ${collection}";

  # The script run as `args`: it must exit non-zero and say `needle`.
  refuses = name: script: args: needle:
    pkgs.runCommand "openspec-check-refuses-${name}" {} ''
      rc=0
      ${script}/bin/openspec-check ${args} 2> stderr || rc=$?
      if [ "$rc" -eq 0 ]; then
        echo "FAIL: expected a refusal for ${name}, the script passed" >&2
        exit 1
      fi
      if ! grep -qF -- ${lib.escapeShellArg needle} stderr; then
        echo "FAIL: refused ${name} for another reason:" >&2
        cat stderr >&2
        exit 1
      fi
      touch "$out"
    '';

  passes = name: script: args:
    pkgs.runCommand "openspec-check-passes-${name}" {} ''
      ${script}/bin/openspec-check ${args}
      touch "$out"
    '';

  moduleEval = root: presets:
    (inputs.flake-parts.lib.evalFlakeModule {inherit inputs;} {
      systems = [system];
      imports = [
        (import ../modules/flake-parts/pkgs.nix {jackpkgsInputs = inputs;})
        (import ../modules/flake-parts/project-root.nix {jackpkgsInputs = inputs;})
        (import ../modules/flake-parts/devshell.nix {jackpkgsInputs = inputs;})
        (import ../modules/flake-parts/openspec.nix {jackpkgsInputs = inputs;})
        {
          _module.check = false;
          jackpkgs.projectRoot = root;
          jackpkgs.openspec = {
            enable = true;
            inherit presets;
          };
          perSystem.jackpkgs.openspec.package = openspec;
        }
      ];
    }).config.perSystem
    system;
in {
  # The real CLI over a project with no presets; the script's own negative
  # controls (no SHALL, unchecked archived task, sha mismatch, no source for a
  # link) run against the same CLI and must each be refused.
  pass-plain = passes "plain" real "${fixtures}/plain";
  pass-linked = passes "linked" real "${preset} ${fixtures}/linked";

  # `checks.openspec-validate` as a consumer gets it.
  module-check-plain = (moduleEval (fixtures + "/plain") {}).checks.openspec-validate;
  module-check-with-presets =
    (moduleEval (fixtures + "/linked") {
      ${url} = {
        src = collection;
        inherit rev;
      };
    }).checks.openspec-validate;

  refuses-wrong-schema = refuses "wrong-schema" (lenient "2.4.2") "${project "wrong-schema" "schema: other\n"}" "must set 'schema: spec-driven'";
  refuses-missing-schema = refuses "missing-schema" (lenient "2.4.2") "${project "missing-schema" "context: x\n"}" "must set 'schema: spec-driven'";
  refuses-unprovided-link = refuses "unprovided-link" (lenient "2.4.2") "${fixtures}/linked" "no source was provided for that URL";
  refuses-url-spelling = refuses "url-spelling" (lenient "2.4.2") "--preset ${lib.escapeShellArg (lib.removeSuffix ".git" url)} ${rev} ${collection} ${fixtures}/linked" "no source was provided for that URL";
  refuses-sha-mismatch = refuses "sha-mismatch" (lenient "2.4.2") "--preset ${lib.escapeShellArg url} ${otherRev} ${collection} ${fixtures}/linked" "pins ${url} at ${rev}";
  refuses-path-link = refuses "path-link" (lenient "2.4.2") "${project "path-link" "schema: spec-driven\npresets:\n  - path: ../collection\n    use: [fixture]\n"}" "links a preset collection by path";
  refuses-link-without-sha = refuses "link-without-sha" (lenient "2.4.2") "${project "link-without-sha" "schema: spec-driven\npresets:\n  - repo: ${url}\n    use: [fixture]\n"}" "without both 'repo' and 'sha'";
  refuses-presets-not-a-list = refuses "presets-not-a-list" (lenient "2.4.2") "${project "presets-not-a-list" "schema: spec-driven\npresets: nope\n"}" "cannot read 'presets'";
  refuses-old-cli-2-3 = refuses "old-cli-2.3" (lenient "2.3.0") "${preset} ${fixtures}/linked" "ignores 'presets:'";
  refuses-old-cli-2-2 = refuses "old-cli-2.2" (lenient "2.2.0") "${preset} ${fixtures}/linked" "need >= 2.4.0";
  # A prefixed version would sort after 2.4.0 and slip past the floor.
  refuses-prefixed-version = refuses "prefixed-version" (lenient "v2.3.0") "${preset} ${fixtures}/linked" "cannot read a bare version";

  # The floor binds only when presets are linked, so repos roll out one at a
  # time: an old CLI over an unlinked project gets as far as the controls.
  old-cli-unlinked-reaches-controls = refuses "old-cli-unlinked" (lenient "2.2.0") "${fixtures}/plain" "negative control passed, expected refusal";

  # A validator that accepts everything must not pass the check: the negative
  # controls are what catch it.
  refuses-validator-that-looks-at-nothing = refuses "validator-accepts-everything" (lenient "2.4.2") "${fixtures}/plain" "negative control passed, expected refusal";

  # The script seeds the directory the CLI looks in. 2fca50b406eb is what the
  # CLI itself wrote for this URL in the 2026-12-23 spike (ergodicsystems/hq#434);
  # the probe `openspec` records what its cache holds when `validate` runs.
  seeds-the-directory-the-cli-reads = let
    realUrl = "https://github.com/room-of-requirement/openspec-presets";
    probe = pkgs.writeShellScriptBin "openspec" ''
      if [ "''${1:-}" = --version ]; then echo 2.4.2; exit 0; fi
      (cd "$XDG_DATA_HOME/openspec/presets" && find . -mindepth 2 -maxdepth 2 | sort) >> "$PROBE_FILE"
    '';
    cfg = project "real-url" "schema: spec-driven\npresets:\n  - repo: ${realUrl}\n    sha: ${rev}\n    use: [fixture]\n";
  in
    pkgs.runCommand "openspec-check-seeds-the-directory" {} ''
      export PROBE_FILE=$PWD/probe
      # Fails at the controls (the stand-in accepts everything), after the
      # project itself was validated against the seeded cache.
      ${checkLib.mkCheckScript {package = probe;}}/bin/openspec-check --preset ${lib.escapeShellArg realUrl} ${rev} ${collection} ${cfg} 2>/dev/null || true
      grep -qxF './openspec-presets-2fca50b406eb/${rev}' probe
      touch "$out"
    '';
}
