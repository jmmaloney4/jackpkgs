# jackpkgs.openspec: validate a repository's `openspec/` directory in the Nix
# sandbox, including the preset collections its config.yaml links.
#
# What a consumer states: whether it is on, where `openspec/` is, and which
# preset collections its config.yaml may link (repo URL -> source and commit).
# What the module hides: the check script and its negative controls, the CLI's
# preset cache layout (so validation never goes online), the sha-must-equal-rev
# assertion, the version floor, the hermetic environment, and the source set
# that keeps unrelated edits from re-keying the check.
#
# Interface (the check is `checks.openspec-validate`):
#   jackpkgs.openspec.enable   opt-in; adds the check and puts the CLI in the devshell
#   jackpkgs.openspec.root     directory holding `openspec/` (default: project root)
#   jackpkgs.openspec.presets  repo URL -> { src; rev; }; the URL spelled exactly
#                              as in config.yaml, `src` a checkout of commit `rev`
#   perSystem jackpkgs.openspec.package  the CLI (default: jackpkgs' OpenSpec)
#
# The check refuses, with a message naming the cause: a missing or wrong
# `schema:`; a presets link with no matching `presets` entry; a config.yaml
# `sha` that differs from `rev`; a CLI older than 2.4.0 when presets are linked;
# and anything `openspec validate --all --strict` / `--archived` refuses.
# Design and rejected alternatives: docs/internal/designs/054-openspec-flake-module.md.
{jackpkgsInputs}: {
  inputs,
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.jackpkgs.openspec;
  projectRoot = config.jackpkgs.projectRoot or inputs.self.outPath;
in {
  options = let
    inherit (lib) types mkOption mkEnableOption;
    inherit (jackpkgsInputs.flake-parts.lib) mkDeferredModuleOption;
  in {
    jackpkgs.openspec = {
      enable = mkEnableOption "jackpkgs-openspec (the `openspec-validate` check and the CLI in the devshell)" // {default = false;};

      root = mkOption {
        type = types.path;
        default = projectRoot;
        defaultText = "config.jackpkgs.projectRoot or inputs.self.outPath";
        description = ''
          Directory that holds `openspec/`. Only `openspec/` is part of the
          check's source, so editing anything else does not rebuild it.
        '';
      };

      presets = mkOption {
        default = {};
        example = lib.literalExpression ''
          {
            "https://github.com/room-of-requirement/openspec-presets" = {
              src = inputs.openspec-presets;
              rev = inputs.openspec-presets.rev;
            };
          }
        '';
        description = ''
          Preset collections `openspec/config.yaml` may link, keyed by the repo
          URL exactly as config.yaml spells it (the CLI keys its cache on that
          string). `src` is a checkout of the collection and `rev` the commit it
          is: the check refuses a config.yaml whose `sha` differs, because the
          CLI trusts the cache directory name, not its content. A non-flake
          input (`flake = false`) works as `src`; a dirty or path input has no
          `rev` and fails evaluation, which is intended.

          A link in config.yaml with no entry here fails the check. An entry
          that config.yaml does not link is ignored, so an input can land
          before the link does.
        '';
        type = types.attrsOf (types.submodule {
          options = {
            src = mkOption {
              type = types.path;
              description = "Checkout of the preset collection at `rev` (a flake input with `flake = false`).";
            };
            rev = mkOption {
              type = types.strMatching "([0-9a-f]{40}|[0-9a-f]{64})";
              description = "The full commit hash `src` is a checkout of, lowercase.";
            };
          };
        });
      };
    };

    perSystem = mkDeferredModuleOption ({
      lib,
      system,
      ...
    }: {
      options.jackpkgs.openspec.package = mkOption {
        type = types.package;
        default = jackpkgsInputs.self.packages.${system}.openspec;
        defaultText = "jackpkgsInputs.self.packages.\${system}.openspec";
        description = ''
          The OpenSpec CLI the check and the devshell use. Must be >= 2.4.0 when
          config.yaml links presets (2.2.0 and 2.3.0 ignore `presets:` silently);
          the check refuses an older one.
        '';
      };

      options.jackpkgs.outputs.openspecDevShell = mkOption {
        type = types.package;
        readOnly = true;
        description = "OpenSpec devShell fragment (the CLI), included in `jackpkgs.shell.inputsFrom`.";
      };
    });
  };

  config = mkIf cfg.enable {
    perSystem = {
      config,
      lib,
      ...
    }: let
      pkgs = config.jackpkgs.pkgs;
      checkLib = import ../../lib/openspec-check.nix {inherit pkgs lib;};
      configFile = cfg.root + "/openspec/config.yaml";
      devShell = pkgs.mkShell {packages = [config.jackpkgs.openspec.package];};
    in {
      checks.openspec-validate = assert lib.assertMsg (builtins.pathExists configFile) "jackpkgs.openspec: ${toString configFile} is missing; set jackpkgs.openspec.root to the directory that holds `openspec/`.";
        checkLib.mkCheck {
          inherit (cfg) root presets;
          package = config.jackpkgs.openspec.package;
        };

      jackpkgs.outputs.openspecDevShell = devShell;
      jackpkgs.shell.inputsFrom = [devShell];
    };
  };
}
