{jackpkgsInputs}: {
  inputs,
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.jackpkgs.pulumi;
  gcpCfg = config.jackpkgs.gcp;

  justfileHelpers = import ../../lib/justfile-helpers.nix {inherit lib;};
  inherit (justfileHelpers) mkRecipe mkRecipeWithParams optionalLines;
in {
  imports = [
    jackpkgsInputs.flake-root.flakeModule

    # The nodejs devshell hook prepends node_modules/.bin; an npm `pulumi`
    # dependency would then shadow the Nix CLI and curl its own
    # (jackpkgs#430), so register the pulumiCli package (lib/pulumi-cli.nix,
    # the one actually on PATH) as nix-owned. Inert when
    # jackpkgs.nodejs is disabled or jackpkgs.pulumi.enable is false (imports
    # sit outside this module's `mkIf cfg.enable`, so the gate is repeated).
    #
    # Conditional on the option existing because this module is also imported
    # without nodejs.nix (tests/lsp.nix, tests/pulumi.nix), where an
    # unconditional definition is a hard "option does not exist" error. A
    # deliberate trade: the coupling hides behind a presence check rather than
    # both modules sharing a declaration.
    {
      perSystem = {
        pkgs,
        options,
        lib,
        ...
      }: {
        config = lib.optionalAttrs (options.jackpkgs ? nodejs) {
          jackpkgs.nodejs.nixOwnedBins = lib.mkIf cfg.enable [(import ../../lib/pulumi-cli.nix {inherit pkgs;})];
        };
      };
    }
  ];
  options = let
    inherit (lib) types mkOption mkEnableOption;
    inherit (jackpkgsInputs.flake-parts.lib) mkDeferredModuleOption;
  in {
    jackpkgs.pulumi = {
      enable = mkEnableOption "jackpkgs-pulumi" // {default = true;};

      backendUrl = mkOption {
        type = types.str;
        description = "Pulumi backend URL to use for authentication and stack operations. Required when enable is true.";
      };

      secretsProvider = mkOption {
        type = types.str;
        description = "Pulumi secrets provider to use for authentication and stack operations. Required when enable is true.";
      };

      stacks = mkOption {
        type = types.listOf (types.submodule {
          options = {
            path = mkOption {
              type = types.str;
              description = "Path to the Pulumi project directory (relative to repo root).";
            };
            stacks = mkOption {
              type = types.listOf types.str;
              description = "Stack names available for this project (e.g. [\"dev\" \"stage\" \"prod\"]).";
            };
            alwaysDeploy = mkOption {
              type = types.bool;
              default = false;
              description = ''
                When true, this project is always deployed regardless of the selected
                environment stack. The effective stack is determined by matching the
                requested env against the project's stacks list; if no match is found,
                the first entry in stacks is used as a fallback.
              '';
            };
          };
        });
        default = [];
        description = "List of Pulumi projects and their available stacks, deployed in order.";
      };

      defaultStack = mkOption {
        type = types.str;
        default = "dev";
        description = "Default stack name used when not specified in preview/deploy commands.";
      };

      ci.authMode = mkOption {
        type = types.enum ["workload-identity" "application-default-credentials"];
        default = "workload-identity";
        description = ''
          Authentication mode for the ci-pulumi devShell.

          - `"workload-identity"` (default): rely on `GOOGLE_WORKLOAD_IDENTITY_PROVIDER`
            and `GOOGLE_SERVICE_ACCOUNT_EMAIL` injected by the CI runner (e.g. via
            google-github-actions/auth). `GOOGLE_APPLICATION_CREDENTIALS` is NOT set,
            so ADC falls through to ambient WIF credentials. Use this for GitHub
            Actions with Workload Identity Federation.

          - `"application-default-credentials"`: set `GOOGLE_APPLICATION_CREDENTIALS`
            to the per-profile ADC file under `$HOME/.config/gcloud-profiles/<profile>/`.
            Requires `jackpkgs.gcp.profile` to be non-null. Use this for self-hosted
            runners or local testing of the CI shell against a named gcloud profile.
        '';
      };
    };

    perSystem = mkDeferredModuleOption ({
      config,
      lib,
      options,
      pkgs,
      ...
    }: {
      options.jackpkgs.outputs.pulumiDevShell = mkOption {
        type = types.package;
        readOnly = true;
        description = "Pulumi devShell fragment to include in `inputsFrom`.";
      };

      options.jackpkgs.pulumi.plugins = mkOption {
        type = with types;
          listOf (submodule {
            options = {
              name = mkOption {
                type = str;
                description = "Plugin package name, e.g. \"sector7\".";
              };
              kind = mkOption {
                type = str;
                default = "resource";
                description = "Plugin kind. Pulumi supports resource, analyzer and converter.";
              };
              version = mkOption {
                type = str;
                description = "Plugin version WITHOUT a leading v, e.g. \"0.21.0\".";
              };
              package = mkOption {
                type = package;
                description = ''
                  Derivation providing bin/pulumi-<kind>-<name>. Must be a native
                  plugin binary; language-hosted plugins additionally need a
                  PulumiPlugin.yaml, which this hook does not write.
                '';
              };
            };
          });
        default = [];
        description = ''
          Pulumi plugins to link into $PULUMI_HOME/plugins for both the dev and
          CI shells, so local and CI resolve byte-identical binaries.

          Why linking rather than $PATH: pulumiBaseEnv sets
          PULUMI_IGNORE_AMBIENT_PLUGINS = "1" (asserted by checks.pulumi-ci-env)
          precisely so a stray pulumi-resource-* on PATH can never shadow a
          pinned plugin. Ambient resolution also ignores the version entirely,
          so a version-pinned SDK would silently bind to whatever binary came
          first. Populating the versioned plugin directory keeps that guarantee
          while still sourcing the binary from the Nix store.

          Each declared plugin also gets a *checkout-local* indirect Nix GC
          root at `$PRJ_ROOT/.direnv/pulumi-gcroots/<kind>-<name>-v<ver>`
          (see shellHook). Roots are per-worktree so two checkouts pinning
          different versions cannot prune each other. `.direnv/` is already
          gitignored by jackpkgs' default template and `defaultExcludes`.
        '';
      };

      options.jackpkgs.pulumi.ci.packages = mkOption {
        type = with types; listOf package;
        default = let
          isNodeEnabled =
            lib.hasAttrByPath ["jackpkgs" "outputs" "nodejsDevShell"] options
            && config.jackpkgs.outputs.nodejsDevShell != null;
          nodejsPackage =
            if isNodeEnabled
            then config.jackpkgs.nodejs.package
            else config.jackpkgs.pkgs.nodejs;
          pnpmPackages = lib.optional isNodeEnabled config.jackpkgs.nodejs.pnpmPackage;
          # sector7's pulumi.yml runs it for `node_modules: nix`
          # (room-of-requirement/seven#1068). Null without a pnpm-lock.yaml.
          ciLinkPackages =
            lib.optional (isNodeEnabled && config.jackpkgs.outputs.ciNodeModulesLink != null)
            config.jackpkgs.outputs.ciNodeModulesLink;
        in
          with config.jackpkgs.pkgs;
            [
              (import ../../lib/pulumi-cli.nix {pkgs = config.jackpkgs.pkgs;})
              nodejsPackage
              jq
              (google-cloud-sdk.withExtraComponents [google-cloud-sdk.components.gke-gcloud-auth-plugin])
            ]
            ++ pnpmPackages
            ++ ciLinkPackages;
        defaultText = lib.literalExpression ''
          with config.jackpkgs.pkgs; [
            (import ../../lib/pulumi-cli.nix {pkgs = config.jackpkgs.pkgs;})
            nodejs
            jq
            (google-cloud-sdk.withExtraComponents [google-cloud-sdk.components.gke-gcloud-auth-plugin])
          ] ++ lib.optional config.jackpkgs.nodejs.enable config.jackpkgs.nodejs.pnpmPackage
            ++ lib.optional (config.jackpkgs.outputs.ciNodeModulesLink != null) config.jackpkgs.outputs.ciNodeModulesLink
        '';
        description = ''
          Packages included in the ci-pulumi devshell. When the Node.js module
          is enabled, this includes its configured pnpm package so reusable
          Pulumi CI workflows can run `pnpm install` inside `.#ci-pulumi`, and
          `ci-node-modules-link`, which links the pinned node_modules instead
          (sector7 pulumi.yml `node_modules: nix`).
        '';
      };

      options.jackpkgs.outputs.pulumiJustfile = mkOption {
        type = types.str;
        readOnly = true;
        description = "Generated justfile fragment for pulumi preview/deploy commands.";
      };
    });
  };

  config =
    mkIf cfg.enable
    {
      perSystem = {
        pkgs,
        lib,
        config,
        ...
      }: let
        pulumiCli = import ../../lib/pulumi-cli.nix {inherit pkgs;};
        pulumiExe = lib.getExe' pulumiCli "pulumi";
        mkShellEnvHook = import ../../lib/shell-env-hook.nix {inherit lib pkgs;};
        stacks = cfg.stacks;
        defaultStack = cfg.defaultStack;

        # Fail at evaluation time (not just in CI checks) when ADC authMode
        # is selected without a gcp.profile. Without this, the devShell would
        # silently skip GOOGLE_APPLICATION_CREDENTIALS.
        adcProfileRequired =
          cfg.ci.authMode
          == "application-default-credentials"
          && gcpCfg.profile == null;
        assertAdcProfile =
          lib.asserts.assertMsg (!adcProfileRequired)
          "jackpkgs.pulumi.ci.authMode 'application-default-credentials' requires jackpkgs.gcp.profile to be set";

        # Shared base env vars present in every Pulumi shell.
        pulumiBaseEnv = {
          PULUMI_IGNORE_AMBIENT_PLUGINS = "1";
          PULUMI_BACKEND_URL = cfg.backendUrl;
          PULUMI_SECRETS_PROVIDER = cfg.secretsProvider;
          PULUMI_OPTION_COLOR = "never";
          PULUMI_OPTION_SUPPRESS_PROGRESS = "true";
          # Enable async stack traces in Node.js for better debugging of unhandled
          # promise rejections (e.g. from @pulumi/pulumi). Without this, async stack
          # frames are absent from Error.stack, making unhandled rejections hard to trace.
          NODE_OPTIONS = "--async-context-frame";
        };

        # ADC file path for the active gcp.profile (null-safe: only used when profile != null).
        # Validate that profile is set when authMode requires it.
        # NOTE: This attrset is used only for the CI JSON env check (checks.pulumi-ci-env).
        # The actual GOOGLE_APPLICATION_CREDENTIALS export is done via shellHook
        # (adcShellHook) because the path contains $HOME which requires runtime expansion.
        profileAdcPath = lib.optionalAttrs (gcpCfg.profile != null) {
          GOOGLE_APPLICATION_CREDENTIALS = "$HOME/.config/gcloud-profiles/${gcpCfg.profile}/application_default_credentials.json";
        };

        ciPulumiEnv =
          pulumiBaseEnv
          // {PULUMI_OPTION_NON_INTERACTIVE = "true";}
          // lib.optionalAttrs (cfg.ci.authMode == "application-default-credentials") profileAdcPath;

        pulumiEnvHook = mkShellEnvHook {
          name = "jackpkgs-pulumi-env-hook";
          env = pulumiBaseEnv;
        };

        # CI needs NON_INTERACTIVE to prevent pulumi from prompting on stdin.
        # Local devshells intentionally omit it so interactive commands work.
        ciPulumiEnvHook = mkShellEnvHook {
          name = "jackpkgs-ci-pulumi-env-hook";
          env = pulumiBaseEnv // {PULUMI_OPTION_NON_INTERACTIVE = "true";};
        };

        # ADC path for the active gcp.profile. This uses $HOME expansion so it
        # cannot be carried by the setup hook (which single-quotes values).
        # Instead, export it via shellHook where shell expansion is available.
        adcShellHook = lib.optionalString (gcpCfg.profile != null) ''
          _jackpkgs_pulumi_adc_rel_path=${lib.escapeShellArg ".config/gcloud-profiles/${gcpCfg.profile}/application_default_credentials.json"}
          export GOOGLE_APPLICATION_CREDENTIALS="$HOME/$_jackpkgs_pulumi_adc_rel_path"
          unset _jackpkgs_pulumi_adc_rel_path
        '';
        # Links every declared plugin into $PULUMI_HOME/plugins/<kind>-<name>-v<ver>/.
        #
        # Layout verified against a natively-installed plugin: the versioned
        # directory contains the executable named pulumi-<kind>-<name>, and
        # nothing else is required. There is deliberately no PulumiPlugin.yaml —
        # that file is only for language-hosted plugins (nodejs/python/dotnet),
        # to tell the CLI which runtime to exec. Native binaries are exec'd
        # directly.
        #
        # `ln -sfn` makes this idempotent and self-healing: a version bump or a
        # store-path change relinks on the next shell entry. The `.partial`
        # marker is removed because Pulumi reads <dir>.partial as "install did
        # not finish" and will refuse the plugin. The `.lock` file is NOT
        # pre-created — Pulumi creates it itself and has write access.
        # Rendered into each shell's shellHook rather than a setup hook: setup
        # hooks are sourced during derivation *builds*, where HOME is
        # /homeless-shelter and unwritable, so linking there fails the build.
        # shellHook runs only on `nix develop` entry, which is when a plugin
        # directory is actually wanted.
        #
        # The `ln -sfn` target is a plain symlink into the store — invisible
        # to the garbage collector on its own. Without a registered root, a
        # `nix-collect-garbage` that runs *between* shell entries (direnv only
        # reruns this hook when flake.nix/flake.lock change, not on GC) can
        # collect the store path out from under an already-linked plugin,
        # leaving Pulumi with a dangling symlink and an opaque
        # "loading PulumiPlugin.yaml: no such file or directory" error even
        # though the plugin is still the live pin (jackpkgs#380).
        #
        # Indirect roots live in the *checkout*, not under $PULUMI_HOME:
        #   $PRJ_ROOT/.direnv/pulumi-gcroots/<kind>-<name>-v<ver>
        # Two git worktrees pinning different versions share ~/.pulumi/plugins
        # but each has its own .direnv/; entering B cannot drop A's root.
        # Deleting the worktree removes the symlink, so the root stops
        # counting and the store path is free to GC. Within one checkout the
        # gcroot dir is reconciled to exactly this flake's declared plugin
        # set (multiple declared versions are kept). Prune of that private
        # dir is skipped for a kind+name when any declared version of that
        # plugin failed to realise — otherwise a substituter outage on a
        # bump would delete the previous version's still-valid root.
        #
        # Project-root detection (runtime, ADR-004): prefer `PRJ_ROOT` (direnv),
        # then `FLAKE_ROOT` (srid/flake-root, already injected by the composed
        # jackpkgs shell), then the flake-root executable (same as
        # kubeconfig/python hooks), then `git rev-parse --show-toplevel`.
        # If none yield a directory, warn and skip root registration; the
        # Pulumi plugin symlink is still created.
        #
        # `--realise` failure is not fatal to shell entry (no `set -e`);
        # `ln -sfn` keeps its self-healing behavior, but a missing root is
        # reported on stderr.
        pluginLinkShellHook = let
          plugins = config.jackpkgs.pulumi.plugins;
          flakeRootExe = lib.getExe config.flake-root.package;
          gitExe = lib.getExe pkgs.git;
          nixStore = lib.getExe' pkgs.nix "nix-store";
          keepNames = lib.concatMapStringsSep " " (pl: "${pl.kind}-${pl.name}-v${pl.version}") plugins;
          registerHooks =
            lib.concatMapStringsSep "\n" (pl: ''
              _jackpkgs_plugin_dir="$_jackpkgs_plugins_dir/${pl.kind}-${pl.name}-v${pl.version}"
              mkdir -p "$_jackpkgs_plugin_dir"
              if [ -n "$_jackpkgs_gcroot_dir" ]; then
                if ! ${nixStore} --realise ${pl.package} \
                    --add-root "$_jackpkgs_gcroot_dir/${pl.kind}-${pl.name}-v${pl.version}" --indirect >/dev/null; then
                  echo "jackpkgs: warning: failed to register a GC root for ${pl.kind}-${pl.name}-v${pl.version}; the linked plugin may be collected by a future nix-collect-garbage" >&2
                  _jackpkgs_gcroot_failed="$_jackpkgs_gcroot_failed ${pl.kind}-${pl.name}"
                fi
              fi
              ln -sfn ${lib.getExe' pl.package "pulumi-${pl.kind}-${pl.name}"} "$_jackpkgs_plugin_dir/pulumi-${pl.kind}-${pl.name}"
              rm -f "$_jackpkgs_plugin_dir.partial"
              unset _jackpkgs_plugin_dir
            '')
            plugins;
        in ''
          _jackpkgs_plugins_dir="''${PULUMI_HOME:-$HOME/.pulumi}/plugins"
          mkdir -p "$_jackpkgs_plugins_dir"
          # Earlier #381 revisions registered sibling
          # `$PULUMI_HOME/plugins/<kind>-<name>-v*.gcroot` files. This hook
          # does **not** delete them: another checkout still on that revision
          # may rely on them, and a shared-dir wipe would reintroduce the
          # cross-worktree fight. They extra-pin store paths only. Remove once
          # every checkout is on this revision:
          #   rm -f "''${PULUMI_HOME:-$HOME/.pulumi}/plugins/"*-v*.gcroot

          _jackpkgs_prj_root="''${PRJ_ROOT:-''${FLAKE_ROOT:-}}"
          if [ -z "$_jackpkgs_prj_root" ]; then
            _jackpkgs_prj_root="$(${flakeRootExe} 2>/dev/null)" || true
          fi
          if [ -z "$_jackpkgs_prj_root" ]; then
            _jackpkgs_prj_root="$(${gitExe} rev-parse --show-toplevel 2>/dev/null)" || true
          fi
          _jackpkgs_gcroot_dir=
          if [ -n "$_jackpkgs_prj_root" ] && [ -d "$_jackpkgs_prj_root" ]; then
            _jackpkgs_gcroot_dir="$_jackpkgs_prj_root/.direnv/pulumi-gcroots"
            mkdir -p "$_jackpkgs_gcroot_dir"
          else
            echo "jackpkgs: warning: could not determine project root; skipping Pulumi plugin GC roots (plugin symlinks are still created)" >&2
          fi

          _jackpkgs_gcroot_failed=
          ${registerHooks}

          if [ -n "$_jackpkgs_gcroot_dir" ]; then
            for _jackpkgs_stale_gcroot in "$_jackpkgs_gcroot_dir"/*; do
              [ -e "$_jackpkgs_stale_gcroot" ] || [ -L "$_jackpkgs_stale_gcroot" ] || continue
              _jackpkgs_stale_base="''${_jackpkgs_stale_gcroot##*/}"
              case " ${keepNames} " in
                *" $_jackpkgs_stale_base "*) continue ;;
              esac
              _jackpkgs_stale_ver="''${_jackpkgs_stale_base##*-v}"
              _jackpkgs_stale_key="''${_jackpkgs_stale_base%-v''${_jackpkgs_stale_ver}}"
              case " $_jackpkgs_gcroot_failed " in
                *" $_jackpkgs_stale_key "*) continue ;;
              esac
              rm -f "$_jackpkgs_stale_gcroot"
            done
          fi
          unset _jackpkgs_plugins_dir _jackpkgs_prj_root _jackpkgs_gcroot_dir _jackpkgs_gcroot_failed _jackpkgs_stale_gcroot _jackpkgs_stale_base _jackpkgs_stale_ver _jackpkgs_stale_key
        '';
      in {
        jackpkgs.outputs.pulumiDevShell = pkgs.mkShell {
          packages =
            [pulumiCli]
            ++ (with pkgs; [
              nodejs
              jq
              just
              (google-cloud-sdk.withExtraComponents [google-cloud-sdk.components.gke-gcloud-auth-plugin])
              typescript
            ])
            ++ [pulumiEnvHook];
          # Literal env vars are carried by pulumiEnvHook (setup hook).
          # ADC path uses $HOME and must be set via shellHook for expansion.
          # Force ADC profile assertion to evaluate at shell build time.
          shellHook = builtins.seq assertAdcProfile (adcShellHook + pluginLinkShellHook);
        };

        devShells.ci-pulumi = pkgs.mkShell {
          packages = config.jackpkgs.pulumi.ci.packages ++ [ciPulumiEnvHook];

          # CI shell auth strategy is controlled by jackpkgs.pulumi.ci.authMode:
          #   "workload-identity" (default) — do not bake GOOGLE_APPLICATION_CREDENTIALS;
          #     WIF credentials are injected by the CI runner (google-github-actions/auth).
          #   "application-default-credentials" — set GOOGLE_APPLICATION_CREDENTIALS to
          #     the profile ADC file; requires jackpkgs.gcp.profile to be non-null.
          # Literal env vars are carried by ciPulumiEnvHook (setup hook).
          # ADC path (when enabled) uses $HOME and is set via shellHook.
          # Plugin linking matches the dev shell, so a plugin resolved locally
          # and one resolved on a self-hosted runner are the same store path.
          shellHook =
            lib.optionalString (cfg.ci.authMode == "application-default-credentials") adcShellHook
            + pluginLinkShellHook;
        };

        jackpkgs.shell.inputsFrom = [
          config.jackpkgs.outputs.pulumiDevShell
        ];

        # Verify that the ci-pulumi env block is well-formed and that authMode
        # controls GOOGLE_APPLICATION_CREDENTIALS as expected.
        checks.pulumi-ci-env = pkgs.runCommand "pulumi-ci-env-check" {} ''
          set -euo pipefail
          ciEnv=${lib.escapeShellArg (builtins.toJSON ciPulumiEnv)}
          echo "ci-pulumi env: $ciEnv"

          # PULUMI_IGNORE_AMBIENT_PLUGINS must always be present.
          echo $ciEnv | ${pkgs.jq}/bin/jq -e '.PULUMI_IGNORE_AMBIENT_PLUGINS == "1"' \
            || (echo "FAIL: PULUMI_IGNORE_AMBIENT_PLUGINS missing or wrong"; exit 1)

          authMode='${cfg.ci.authMode}'
          if [ "$authMode" = "workload-identity" ]; then
            # WIF mode: GOOGLE_APPLICATION_CREDENTIALS must NOT be set.
            echo $ciEnv | ${pkgs.jq}/bin/jq -e '.GOOGLE_APPLICATION_CREDENTIALS == null' \
              || (echo "FAIL: GOOGLE_APPLICATION_CREDENTIALS must not be set in workload-identity mode"; exit 1)
          else
            # ADC mode: GOOGLE_APPLICATION_CREDENTIALS must be present.
            echo $ciEnv | ${pkgs.jq}/bin/jq -e '.GOOGLE_APPLICATION_CREDENTIALS != null' \
              || (echo "FAIL: GOOGLE_APPLICATION_CREDENTIALS must be set in application-default-credentials mode"; exit 1)
          fi

          touch $out
        '';

        # The pulumi that jackpkgs exposes must have no bundled provider beside
        # it (jackpkgs#540). Behavioural: with PATH reduced to the CLI's bin
        # dir, no pulumi-resource-* resolves, and the wrapper pins the env var
        # even when the caller's environment lacks it.
        checks.pulumi-cli-no-ambient-providers = pkgs.runCommand "pulumi-cli-no-ambient-providers" {} ''
          set -euo pipefail
          bin=${pulumiCli}/bin
          test -x "$bin/pulumi"
          if compgen -G "$bin/pulumi-resource-*" >/dev/null; then
            echo "FAIL: provider binaries beside the exposed pulumi:"; ls "$bin"/pulumi-resource-*; exit 1
          fi
          # The real executable Pulumi resolves for plugin search must not
          # have providers beside it either.
          real=$(dirname "$(readlink -f "$bin/.pulumi-unwrapped")")
          if compgen -G "$real/pulumi-resource-*" >/dev/null; then
            echo "FAIL: provider binaries beside the real pulumi executable in $real"; exit 1
          fi
          if PATH="$bin" command -v pulumi-resource-gcp >/dev/null; then
            echo "FAIL: pulumi-resource-gcp resolves from the CLI bin dir"; exit 1
          fi
          grep -q 'PULUMI_IGNORE_AMBIENT_PLUGINS' "$bin/pulumi" \
            || (echo "FAIL: wrapper does not pin PULUMI_IGNORE_AMBIENT_PLUGINS"; exit 1)
          compgen -G "$bin/pulumi-language-*" >/dev/null \
            || (echo "FAIL: no pulumi-language-* host exposed"; exit 1)
          touch $out
        '';

        jackpkgs.outputs.pulumiJustfile = let
          hasStacks = stacks != [];
          projectCount = builtins.length stacks;

          allStackNames = lib.unique (lib.concatMap (s: s.stacks) stacks);
          displayStacks = lib.concatStringsSep ", " allStackNames;

          validationLogic =
            [
              "# Validate stack name"
              "valid_stacks=()"
            ]
            ++ map (stack: "valid_stacks+=(${lib.escapeShellArg stack})") allStackNames
            ++ [
              "is_valid=0"
              "for s in \"\${valid_stacks[@]}\"; do"
              "    if [[ \"\$s\" == \"\$env\" ]]; then"
              "        is_valid=1"
              "        break"
              "    fi"
              "done"
              "if [[ \$is_valid -eq 0 ]]; then"
              "    valid_stacks_display=${lib.escapeShellArg displayStacks}"
              "    printf '❌ Unknown stack: %s (valid: %s)\\n' \"\$env\" \"\$valid_stacks_display\""
              "    exit 1"
              "fi"
            ];

          previewRecipe =
            mkRecipeWithParams "preview" [''env="${defaultStack}"''] "Preview changes for all Pulumi projects (run 'just deploy' to apply)"
            ([
                "#!${pkgs.runtimeShell}"
                "set -euo pipefail"
                # just does not pass recipe parameters as positional args to
                # shebang recipes (that needs `set positional-arguments`), so
                # $1 is always unset here and the old `env="${1:-default}"`
                # silently deployed the default stack no matter what the caller
                # asked for. Interpolate the parameter via just instead.
                "env={{quote(env)}}"
                "preview_summaries=()"
                "failed_previews=()"
                ""
                "# run_preview captures pulumi preview output, prints it in full, then"
                "# parses the 'Resources:' summary for create/replace/update/delete counts."
                "run_preview() {"
                "    local project_path=\"\$1\""
                "    local stack_name=\"\$2\""
                "    local preview_output normalized_output resources_summary create_count replace_count update_count delete_count preview_status"
                ""
                "    # Temporarily disable errexit so a failed preview still prints its output."
                "    set +e"
                "    preview_output=$(\"${pulumiExe}\" -C \"\$project_path\" preview --color never --stack \"\$stack_name\" 2>&1)"
                "    preview_status=\$?"
                "    set -e"
                "    printf '%s\\n' \"\$preview_output\""
                "    if [ \"\$preview_status\" -ne 0 ]; then"
                "        return \"\$preview_status\""
                "    fi"
                ""
                "    normalized_output=$(printf '%s\\n' \"\$preview_output\" | tr -d '\\r')"
                "    resources_summary=$(printf '%s\\n' \"\$normalized_output\" | sed -n '/^Resources:/,$p')"
                ""
                "    # Extract counts from the final Resources summary block."
                "    # Use [^0-9]* prefix (not .*) so multi-digit counts are captured fully."
                "    create_count=$(printf '%s\\n' \"\$resources_summary\" | sed -n 's/^[^0-9]*\\([0-9][0-9]*\\) to create.*/\\1/p' | tail -1)"
                "    replace_count=$(printf '%s\\n' \"\$resources_summary\" | sed -n 's/^[^0-9]*\\([0-9][0-9]*\\) to replace.*/\\1/p' | tail -1)"
                "    update_count=$(printf '%s\\n' \"\$resources_summary\" | sed -n 's/^[^0-9]*\\([0-9][0-9]*\\) to update.*/\\1/p' | tail -1)"
                "    delete_count=$(printf '%s\\n' \"\$resources_summary\" | sed -n 's/^[^0-9]*\\([0-9][0-9]*\\) to delete.*/\\1/p' | tail -1)"
                "    create_count=\${create_count:-0}"
                "    replace_count=\${replace_count:-0}"
                "    update_count=\${update_count:-0}"
                "    delete_count=\${delete_count:-0}"
                ""
                "    preview_summaries+=(\"\${project_path} (\${stack_name}) +\${create_count}/+-\${replace_count}/~\${update_count}/-\${delete_count}\")"
                "}"
                ""
              ]
              ++ validationLogic
              ++ [
                ""
                "echo \"🔍 Previewing all Pulumi projects for \$env stack...\""
                ""
              ]
              ++ lib.concatMap (s: let
                escapedPath = lib.escapeShellArg s.path;
                fallbackStack = lib.escapeShellArg (lib.head s.stacks);
                projectStackChecks = lib.concatStringsSep " || " (map (stack: "[[ \"\$env\" == ${lib.escapeShellArg stack} ]]") s.stacks);
              in
                if s.alwaysDeploy
                then [
                  "echo \"\""
                  "project_path=${escapedPath}"
                  "# Determine effective stack: use env if it matches, else fallback to ${lib.head s.stacks}"
                  "if ${projectStackChecks}; then"
                  "    _effective_stack=\"\$env\""
                  "else"
                  "    _effective_stack=${fallbackStack}"
                  "fi"
                  "printf '📦 Previewing %s (stack: %s, alwaysDeploy)...\\n' \"\$project_path\" \"\$_effective_stack\""
                  "if ! run_preview \"\$project_path\" \"\$_effective_stack\"; then"
                  "    failed_previews+=(\"\$project_path (\$_effective_stack)\")"
                  "fi"
                ]
                else [
                  "echo \"\""
                  "project_path=${escapedPath}"
                  "if ${projectStackChecks}; then"
                  "    printf '📦 Previewing %s (stack: %s)...\\n' \"\$project_path\" \"\$env\""
                  "    if ! run_preview \"\$project_path\" \"\$env\"; then"
                  "        failed_previews+=(\"\$project_path (\$env)\")"
                  "    fi"
                  "else"
                  "    printf '⏭️  Skipping %s (stack %s not configured for this project)\\n' \"\$project_path\" \"\$env\""
                  "fi"
                ])
              stacks
              ++ [
                ""
                "echo \"\""
                "echo \"📊 Preview summary:\""
                "for summary in \"\${preview_summaries[@]}\"; do"
                "    printf '%s\\n' \"\$summary\""
                "done"
                "echo \"\""
                "if [ \${#failed_previews[@]} -eq 0 ]; then"
                "    echo \"✅ Preview complete! Run 'just deploy' to apply changes.\""
                "    exit 0"
                "else"
                "    echo \"⚠️  Preview completed with failures\""
                "    echo \"\""
                "    echo \"❌ Failed previews:\""
                "    for stack in \"\${failed_previews[@]}\"; do"
                "        echo \"   - \$stack\""
                "    done"
                "    exit 1"
                "fi"
              ])
            false;

          deployRecipe =
            mkRecipeWithParams "deploy" [''env="${defaultStack}"''] "Deploy all Pulumi projects in dependency order"
            ([
                "#!${pkgs.runtimeShell}"
                "set -euo pipefail"
                # See previewRecipe: $1 is never set in shebang recipes, so the
                # parameter must be interpolated by just.
                "env={{quote(env)}}"
                ""
              ]
              ++ validationLogic
              ++ [
                ""
                "set +e"
                ""
                "echo \"🚀 Deploying all Pulumi projects for \$env stack...\""
                "echo \"\""
                ""
                "failed_stacks=()"
                ""
              ]
              ++ lib.concatLists (lib.imap0 (i: s: let
                stepNum = i + 1;
                escapedPath = lib.escapeShellArg s.path;
                fallbackStack = lib.escapeShellArg (lib.head s.stacks);
                projectStackChecks = lib.concatStringsSep " || " (map (stack: "[[ \"\$env\" == ${lib.escapeShellArg stack} ]]") s.stacks);
              in
                if s.alwaysDeploy
                then [
                  "project_path=${escapedPath}"
                  "# Determine effective stack: use env if it matches, else fallback to ${lib.head s.stacks}"
                  "if ${projectStackChecks}; then"
                  "    _effective_stack=\"\$env\""
                  "else"
                  "    _effective_stack=${fallbackStack}"
                  "fi"
                  "printf '📦 Step ${toString stepNum}/${toString projectCount}: Deploying %s (stack: %s, alwaysDeploy)...\\n' \"\$project_path\" \"\$_effective_stack\""
                  "if ! ${pulumiExe} -C \"\$project_path\" up --yes --stack \"\$_effective_stack\"; then"
                  "    failed_stacks+=(\"\$project_path (\$_effective_stack)\")"
                  "fi"
                  "echo \"\""
                  ""
                ]
                else [
                  "project_path=${escapedPath}"
                  "if ${projectStackChecks}; then"
                  "    printf '📦 Step ${toString stepNum}/${toString projectCount}: Deploying %s...\\n' \"\$project_path\""
                  "    if ! ${pulumiExe} -C \"\$project_path\" up --yes --stack \"\$env\"; then"
                  "        failed_stacks+=(\"\$project_path (\$env)\")"
                  "    fi"
                  "else"
                  "    printf '⏭️  Step ${toString stepNum}/${toString projectCount}: Skipping %s (stack %s not configured for this project)\\n' \"\$project_path\" \"\$env\""
                  "fi"
                  "echo \"\""
                  ""
                ])
              stacks)
              ++ [
                "# Report summary"
                "if [ \${#failed_stacks[@]} -eq 0 ]; then"
                "    echo \"✅ All projects deployed successfully!\""
                "    exit 0"
                "else"
                "    echo \"⚠️  Deployment completed with failures\""
                "    echo \"\""
                "    echo \"❌ Failed projects:\""
                "    for stack in \"\${failed_stacks[@]}\"; do"
                "        echo \"   - \$stack\""
                "    done"
                "    exit 1"
                "fi"
              ])
            false;
        in
          if hasStacks
          then lib.concatStringsSep "\n\n" [previewRecipe deployRecipe]
          else "";
      };
    };
}
