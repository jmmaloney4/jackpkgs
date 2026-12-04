{jackpkgsInputs}: {
  inputs,
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.jackpkgs.shell;
  gcpProfile = lib.attrByPath ["jackpkgs" "gcp" "profile"] null config;
in {
  imports = [
    jackpkgsInputs.flake-root.flakeModule
  ];

  options = let
    inherit (lib) types mkOption mkEnableOption;
    inherit (jackpkgsInputs.flake-parts.lib) mkDeferredModuleOption;
  in {
    jackpkgs.shell = {
      enable = mkEnableOption "jackpkgs-devshell" // {default = true;};

      welcome = {
        enable = mkEnableOption "welcome message on shell entry" // {default = true;};
        showJustHint = mkEnableOption "hint about just --list" // {default = true;};
        justHintMessage = mkOption {
          type = types.str;
          default = "Run 'just --list' to see available commands";
          example = "Run 'just' to see available recipes";
          description = ''
            Text to display as the just hint when showJustHint is enabled.
          '';
        };
        message = mkOption {
          type = types.nullOr types.str;
          default = null;
          example = "Welcome to my project!";
          description = ''
            Custom welcome message to display on shell entry.
            If null, only the just hint is shown (if enabled).
          '';
        };
      };

      lokiAddr = mkOption {
        type = types.nullOr (types.strMatching "https?://.+");
        default = null;
        example = "https://loki.roomofrequirement.xyz";
        description = ''
          The Loki this repo's `logcli` talks to, exported as `LOKI_ADDR`. Each repo
          chooses, because the right name depends on whose logs it reads.
        '';
      };

      direnv = {
        showEnvDiff = mkEnableOption "showing direnv environment variable diff output" // {default = false;};
      };
    };

    perSystem = mkDeferredModuleOption ({
      config,
      lib,
      pkgs,
      ...
    }: {
      options.jackpkgs.shell = {
        inputsFrom = mkOption {
          type = types.listOf types.package;
          default = [];
          description = "Additional devShell fragments to include via inputsFrom.";
        };
        packages = mkOption {
          type = types.listOf types.package;
          default = [];
          description = "Additional packages to include in the composed devShell.";
        };
      };
      options.jackpkgs.outputs.devShell = mkOption {
        type = types.package;
        readOnly = true;
        description = "Output devShell to include in `inputsFrom`.";
      };
    });
  };

  config = mkIf cfg.enable {
    perSystem = {
      pkgs,
      lib,
      config,
      ...
    }: let
      sysCfg = config.jackpkgs.shell;
      mkShellEnvHook = import ../../lib/shell-env-hook.nix {inherit lib pkgs;};

      # Reconstruct the just-flake common justfile so we can manage the symlink
      # ourselves instead of relying on just-flake's hardcoded shellHook (which
      # unconditionally echoes emoji text and runs `just --list` to stdout,
      # breaking non-interactive `nix develop -c` invocations).
      justFlakeCfg = config.just-flake;
      commonJustfile = pkgs.writeTextFile {
        name = "justfile";
        text =
          lib.concatStringsSep "\n"
          (lib.mapAttrsToList (_name: feature: feature.outputs.justfile) justFlakeCfg.features);
      };

      # git-hooks.nix's devShell, rebuilt so stale generated hooks are cleared
      # immediately before its installer runs (jackpkgs#501).  The upstream
      # shellHook is kept verbatim; only the ordering is ours, written out
      # here rather than left to mkShell's inputsFrom concatenation order.
      preCommitCfg = config.pre-commit.settings;
      preCommitDevShell = pkgs.mkShell {
        nativeBuildInputs = preCommitCfg.enabledPackages;
        shellHook = ''
          ${import ../../lib/stale-git-hooks.nix {
            git = lib.getExe preCommitCfg.gitPackage;
            grep = lib.getExe pkgs.gnugrep;
            sed = lib.getExe pkgs.gnused;
            usingPrek = (preCommitCfg.package.pname or "") == "prek";
            inherit (preCommitCfg) configPath;
          }}
          ${preCommitCfg.shellHook}
        '';
      };

      # Build shellHook segments as a list and join with newlines for safe concatenation.
      # Durable environment variables are carried by setup hooks from pulumiDevShell,
      # which is already included via sysCfg.inputsFrom (set by the pulumi module).
      shellHookParts =
        [
          # Symlink the generated justfile (essential for just recipe discovery).
          # Replaces just-flake's own shellHook which also does this but adds
          # unconditional stdout noise (emoji echo + `just --list`).
          ''ln -sf ${builtins.toString commonJustfile} ./${justFlakeCfg.commonFileName}''
        ]
        ++ lib.optional (gcpProfile != null) (
          if builtins.match "[a-zA-Z0-9._-]+" gcpProfile == null
          then throw "jackpkgs.gcp.profile contains invalid characters. Only [a-zA-Z0-9._-] are allowed."
          else ''
            export CLOUDSDK_CONFIG="$HOME/.config/gcloud-profiles/${gcpProfile}"
            export GOOGLE_APPLICATION_CREDENTIALS="$HOME/.config/gcloud-profiles/${gcpProfile}/application_default_credentials.json"
            mkdir -p "$CLOUDSDK_CONFIG"
            # Agent fleet override (ergodicsystems/hq#380): when the launcher names a
            # directory of non-user ADC files (keyless external_account WIF, one per
            # profile), ADC for this profile comes from there instead of the user's
            # login. A missing file is not a fallback: GOOGLE_APPLICATION_CREDENTIALS
            # still names it, so every Google client fails loudly on the path.
            if [ -n "''${JACKPKGS_GCP_ADC_OVERRIDE_DIR:-}" ]; then
              export GOOGLE_APPLICATION_CREDENTIALS="$JACKPKGS_GCP_ADC_OVERRIDE_DIR/${gcpProfile}.json"
              if [ -r "$GOOGLE_APPLICATION_CREDENTIALS" ]; then
                export GOOGLE_EXTERNAL_ACCOUNT_ALLOW_EXECUTABLES=1
              else
                echo "jackpkgs: JACKPKGS_GCP_ADC_OVERRIDE_DIR has no ${gcpProfile}.json; Google ADC will fail" >&2
              fi
            fi
          ''
        )
        # The override is keyed by profile: without one there is nothing to select,
        # so say so rather than let an agent silently run on the user's ADC.
        ++ lib.optional (gcpProfile == null) ''
          if [ -n "''${JACKPKGS_GCP_ADC_OVERRIDE_DIR:-}" ]; then
            echo "jackpkgs: JACKPKGS_GCP_ADC_OVERRIDE_DIR is set but jackpkgs.gcp.profile is not; Google ADC is not overridden" >&2
          fi
        ''
        ++ lib.optionals cfg.welcome.enable (
          lib.optional (cfg.welcome.message != null) ''[ -t 1 ] && echo ${lib.escapeShellArg cfg.welcome.message}''
          ++ lib.optional cfg.welcome.showJustHint ''[ -t 1 ] && echo ${lib.escapeShellArg cfg.welcome.justHintMessage}''
        );
    in {
      jackpkgs.outputs.devShell = pkgs.mkShell {
        inputsFrom =
          [
            # NOTE: config.just-flake.outputs.devShell is intentionally excluded.
            # It hardcodes `echo + just --list` in its shellHook, which pollutes
            # stdout for non-interactive `nix develop -c` invocations. We replicate
            # its essential behavior (symlink + just binary) with TTY-gated output.
            config.flake-root.devShell
            preCommitDevShell
            config.treefmt.build.devShell
          ]
          ++ sysCfg.inputsFrom;
        packages =
          # just was previously provided by just-flake's devShell via inputsFrom;
          # now we include it directly since we dropped that inputsFrom entry.
          [
            pkgs.just
            # `logcli`, logging in through Dex for hosted Loki names, and kubelogin
            # for `kubectl oidc-login` (room-of-requirement/seven ADR 032).
            (import ../../lib/logcli-wrapper.nix {inherit pkgs;})
            pkgs.kubelogin-oidc
          ]
          ++ sysCfg.packages
          ++ lib.optional (cfg.lokiAddr != null) (
            mkShellEnvHook {
              name = "jackpkgs-loki-addr-hook";
              env = {LOKI_ADDR = cfg.lokiAddr;};
            }
          )
          ++ lib.optional (!cfg.direnv.showEnvDiff) (
            mkShellEnvHook {
              name = "jackpkgs-direnv-log-format-hook";
              env = {DIRENV_LOG_FORMAT = "";};
            }
          );

        shellHook = lib.concatStringsSep "\n" shellHookParts;
      };
    };
  };
}
