# Build-time validation of an `openspec/` directory.
#
# What a caller states: the directory that holds `openspec/`, the OpenSpec
# package, and the preset collections config.yaml may link (URL -> source and
# commit). What this hides: the structural checks and their negative controls
# (lib/openspec-check.sh), the CLI's preset cache layout, the hermetic
# environment, and the source set that keeps unrelated edits from re-keying
# the check. Design: modules/flake-parts/openspec.nix.
{
  pkgs,
  lib,
}: rec {
  /**
  The `openspec-check` executable (see lib/openspec-check.sh for its
  arguments and refusals), with the CLI and the YAML tools on PATH.

  `package` is whatever `openspec` binary the script should run: the module
  passes jackpkgs' OpenSpec; tests pass stand-ins to prove a refusal comes from
  the script and not from the validator.
  */
  mkCheckScript = {package}:
    pkgs.writeShellApplication {
      name = "openspec-check";
      runtimeInputs = [package pkgs.yq-go pkgs.jq pkgs.coreutils pkgs.gnused];
      text = builtins.readFile ./openspec-check.sh;
    };

  /**
  `root` cut down to `openspec/`, so editing anything else in the repository
  does not re-key the check. `root` may be a path or a store-path string
  (`inputs.self.outPath`), hence `cleanSourceWith` and not `lib.fileset`.
  */
  mkSource = root: let
    rootStr = toString root;
  in
    lib.cleanSourceWith {
      src = root;
      filter = path: _type: let
        rel = lib.removePrefix "${rootStr}/" (toString path);
      in
        rel == rootStr || rel == "openspec" || lib.hasPrefix "openspec/" rel;
    };

  /**
  The `--preset` arguments for `presets`, an attrset of repo URL to
  `{ src; rev; }`.
  */
  presetArgs = presets:
    lib.concatStringsSep " " (lib.mapAttrsToList (
        url: p: "--preset ${lib.escapeShellArg url} ${p.rev} ${p.src}"
      )
      presets);

  /**
  The check derivation: builds if and only if every refusal in
  lib/openspec-check.sh holds off for the project at `root`.
  */
  mkCheck = {
    root,
    package,
    presets ? {},
    name ? "openspec-validate",
  }:
    pkgs.runCommand name {} ''
      ${mkCheckScript {inherit package;}}/bin/openspec-check ${presetArgs presets} ${mkSource root}
      touch "$out"
    '';
}
