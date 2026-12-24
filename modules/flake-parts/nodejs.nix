{jackpkgsInputs}: {
  inputs,
  config,
  lib,
  jackpkgsLib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.jackpkgs.nodejs;
in {
  imports = [
    jackpkgsInputs.flake-root.flakeModule
  ];

  options = let
    inherit (lib) types mkOption mkEnableOption;
    inherit (jackpkgsInputs.flake-parts.lib) mkDeferredModuleOption;
  in {
    jackpkgs.nodejs = {
      enable = mkEnableOption "jackpkgs-nodejs (opinionated Node.js envs via pnpm)" // {default = false;};

      pnpmDepsHash = mkOption {
        type = types.str;
        default = "";
        example = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
        description = ''
          Hash for the pnpm deps FOD. Set to empty string initially,
          then run nix build to get the correct hash from the error message.

          Note: the deps FOD installs with --frozen-lockfile (see `pnpmDeps`
          below). pnpm 11.4.0+ fails closed with ERR_PNPM_MISSING_TARBALL_INTEGRITY
          on `https://….tgz` (GitHub-release) dependencies whose pnpm-lock.yaml
          `resolution: {tarball: …}` entry has no `integrity` field — pnpm does not
          write one for URL tarballs. Hand-add `integrity: sha512-…` to each such
          resolution block before refreshing this hash. This recurs on every
          tarball-dep version bump.
        '';
      };

      projectRoot = mkOption {
        type = types.path;
        default = config.jackpkgs.projectRoot or inputs.self.outPath;
        defaultText = "config.jackpkgs.projectRoot or inputs.self.outPath";
        description = "Root of the Node.js project (containing pnpm-lock.yaml and pnpm-workspace.yaml).";
      };

      ciNodeModulesLink = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Provide `ci-node-modules-link` (room-of-requirement/seven#1068): put
          it in `.#ci-pulumi`, expose it as `packages.ci-node-modules-link` and
          `jackpkgs.outputs.ciNodeModulesLink`, and add
          `checks.ci-node-modules-link`. Set it in a repo whose sector7
          `pulumi.yml` caller passes `node_modules: nix`; the two are one
          decision, made explicitly on both sides. Off, `.#ci-pulumi` does not
          carry the pinned node_modules closure and no check is added.
          Requires a pnpm-lock.yaml under `projectRoot` (evaluation fails
          without one: there is nothing to pin).
        '';
      };

      worktreeLinks.enable =
        mkEnableOption ''
          the devshell's automatic read-only `node_modules` links (ADR-058): the
          shellHook runs `jackpkgs-node-link` in a checkout with no install of its
          own, and a `pnpm` wrapper sends `install`/`add`/... to
          `jackpkgs-node-install` while such a farm is present. Off by default; with
          it off the shell links nothing and puts neither command on `PATH`. The
          hardening does not depend on it: `jackpkgs-node-install` removes
          dangling, store or foreign links first, `mkWorkspaceRuntime` (hooks,
          checks, CI link) removes them and fails when a `workspace:` dependency
          would resolve outside the checkout, and the recovery text is shared.
          Requires a `pnpm-lock.yaml` under `projectRoot`
        ''
        // {default = false;};

      prePnpmInstall = mkOption {
        type = types.lines;
        default = "";
        example = "export pnpm_config_network_concurrency=4";
        description = ''
          Extra shell commands run inside the pnpm deps FOD right before
          `pnpm install`. Tweaking fetch behavior here cannot invalidate
          `pnpmDepsHash` as long as the fetched content is unchanged (FODs
          are verified by output hash only).
        '';
      };

      pnpmInstallExtraFileset = mkOption {
        type = types.raw;
        default = null;
        description = ''
          Extra `lib.fileset` merged into the narrowed source used for
          `fetchPnpmDeps` and the `node_modules` derivation. The default
          includes `pnpm-lock.yaml`, workspace `package.json` files,
          `pnpm-workspace.yaml` (or `.yml`), `.npmrc`, pnpmfile hooks,
          `pnpm.patchedDependencies` / workspace `patchedDependencies`, and
          local `file:` / `link:` dependency targets declared in package
          manifests. Set this when pnpm reads additional repository files during
          install (for example lifecycle scripts or a pnpmfile that imports
          local modules).
        '';
      };
    };

    perSystem = mkDeferredModuleOption ({
      config,
      lib,
      pkgs,
      system,
      ...
    }: {
      options.jackpkgs.nodejs = {
        package = mkOption {
          type = types.package;
          default = config.jackpkgs.pkgs.nodejs_24;
          defaultText = "config.jackpkgs.pkgs.nodejs_24";
          description = "Node.js package to use.";
        };

        nixOwnedBins = mkOption {
          type = types.listOf types.package;
          default = [];
          description = ''
            Packages whose bin directories take precedence over
            `node_modules/.bin` in the devshell. The devshell otherwise puts
            the project's `node_modules/.bin` first, so an npm dependency that
            ships a bin with the same name as a jackpkgs-provisioned tool
            silently shadows the nix tool (jackpkgs#430). Modules that
            provision a tool a project may also depend on via npm add it here;
            everything not listed keeps project-first resolution.
          '';
        };

        pnpmPackage = mkOption {
          type = types.package;
          # Run pnpm on nodejs-slim_latest instead of its default node runtime:
          # the nixpkgs build of nodejs_24 24.15.0 has broken worker_threads fd
          # tracking on aarch64-darwin — pnpm's install workers spam "File
          # descriptor N opened in unmanaged mode twice" and the process is
          # SIGKILLed (EXC_GUARD) at worker exit, which kills the deps FOD
          # right after `pnpm install` completes. nodejs 26 is unaffected.
          # Revisit once nixpkgs ships nodejs_24 >= 24.16.0.
          # https://github.com/NixOS/nixpkgs/issues/525627
          default = config.jackpkgs.pkgs.pnpm_11.override {
            nodejs-slim = config.jackpkgs.pkgs.nodejs-slim_latest;
          };
          defaultText = "config.jackpkgs.pkgs.pnpm_11.override { nodejs-slim = config.jackpkgs.pkgs.nodejs-slim_latest; }";
          description = ''
            pnpm package to use. The default stays on pnpm 11: moving to pnpm 12
            changes the `fetchPnpmDeps` output of every consumer, so it is an
            opt-in, not a default change. To opt in:

            ```nix
            jackpkgs.nodejs.pnpmPackage = pkgs.pnpm_12;
            ```

            then set `jackpkgs.nodejs.pnpmDepsHash` to the new hash (run once
            with a fake hash and copy the `got:` value) and, if `package.json`
            pins `packageManager`, pin exactly the version nixpkgs ships
            (`pkgs.pnpm_12.version`, not a newer upstream release): the
            `pnpm-version-pin` check fails unless the pin equals this
            package's version. The fixture suite runs against pnpm 12 in
            `checks.fixture-tests-pnpm12`.
          '';
        };
      };

      options.jackpkgs.outputs.nodeModules = mkOption {
        type = types.nullOr types.package;
        default = null;
        description = "The node_modules derivation built via fetchPnpmDeps + pnpmConfigHook.";
      };

      options.jackpkgs.outputs.pnpmDeps = mkOption {
        type = types.nullOr types.package;
        default = null;
        description = "The pnpm deps FOD derivation (useful for debugging/caching).";
      };

      options.jackpkgs.outputs.ciNodeModulesLink = mkOption {
        type = types.nullOr types.package;
        default = null;
        description = ''
          The `ci-node-modules-link` command (jackpkgsLib.nodejs.mkCiNodeModulesLink):
          links `nodeModules` into a CI checkout instead of `pnpm install`, and
          refuses unless the checkout's pnpm-lock.yaml is the one the tree was
          built from. Null when the project has no pnpm-lock.yaml. The Pulumi
          module puts it in `.#ci-pulumi`; sector7's pulumi.yml runs it for
          `node_modules: nix` (room-of-requirement/seven#1068).
        '';
      };

      options.jackpkgs.outputs.nodejsDevShell = mkOption {
        type = types.nullOr types.package;
        default = null;
        description = "Node.js devShell fragment to include in `inputsFrom`.";
      };
    });
  };

  config = mkIf cfg.enable {
    perSystem = {
      pkgs,
      lib,
      config,
      system,
      ...
    }: let
      sysCfg = config.jackpkgs.nodejs;
      # Kept separate from jackpkgsLib (import ../../lib/nodejs-helpers.nix,
      # see modules/flake-parts/lib.nix) rather than merged with `//`: the
      # `nodejs` attrsets in the two libs are disjoint (this one only has
      # mkCaptureNodeModulesCli), and a shallow `//` merge would silently
      # replace jackpkgsLib.nodejs.* (captureNodeModules, findNodeModulesBin,
      # mkWorkspaceRuntime, ...) instead of adding to it.
      pkgsLib = import ../../lib {inherit pkgs;};
      captureNodeModulesCli = pkgsLib.nodejs.mkCaptureNodeModulesCli;

      # Installs with --frozen-lockfile. pnpm 11.4.0+ (pnpmPackage defaults to
      # pkgs.pnpm_11) fails closed on GitHub-release `.tgz` deps whose lockfile
      # resolution has no `integrity` field (ERR_PNPM_MISSING_TARBALL_INTEGRITY);
      # such entries need a hand-added `integrity:` line. See pnpmDepsHash above.
      pnpmInstallExtraFileset =
        if cfg.pnpmInstallExtraFileset == null
        then lib.fileset.empty
        else cfg.pnpmInstallExtraFileset;
      pnpmInstallSrc = jackpkgsLib.nodejs.mkPnpmInstallSource {
        projectRoot = cfg.projectRoot;
        fromYAML = pkgsLib.mkFromYAML {jsonSidecar = true;};
        extraFileset = pnpmInstallExtraFileset;
      };
      pnpmDeps = pkgs.fetchPnpmDeps {
        pname = "pnpm";
        src = pnpmInstallSrc;
        fetcherVersion = 4;
        pnpm = sysCfg.pnpmPackage;
        hash = cfg.pnpmDepsHash;
        prePnpmInstall = cfg.prePnpmInstall;
      };

      nodeModules = pkgs.stdenv.mkDerivation {
        name = "node_modules";
        src = pnpmInstallSrc;

        nativeBuildInputs = [
          sysCfg.package
          sysCfg.pnpmPackage
          pkgs.pnpmConfigHook
        ];

        inherit pnpmDeps;

        CI = true;

        dontBuild = true;

        # Skip stdenv's auditTmpdir fixup hook (#449). It runs a per-file bash
        # loop (isELF, then isScript) over every file in $out — 63s of a 70s
        # fixup for a 40k-file tree on aarch64-darwin — and can detect nothing
        # here: its script check only inspects files with a `.<name>-wrapped`
        # sibling, which pnpm never writes, and its RPATH check covers ELF
        # files copied verbatim from the pnpm store, which nothing in this
        # sandbox links (on darwin it cannot even run: no patchelf). The rest of
        # fixup stays on: patchShebangs rewrites workspace .bin shims and
        # noBrokenSymlinks is the ADR-047 guard below.
        noAuditTmpdir = true;

        # capture-node-modules strips the pnpm workspace symlinks that would
        # dangle (or resolve to skeleton directories) inside $out, so the
        # noBrokenSymlinks fixup check stays enabled as the regression guard
        # (ADR-047; previously silenced via dontCheckForBrokenSymlinks, #160).
        installPhase = ''
          ${captureNodeModulesCli}/bin/capture-node-modules "$out"
        '';
      };

      pnpmPin = jackpkgsLib.nodejs.pnpmPinFromPackageJson (cfg.projectRoot + "/package.json");

      # `ci-node-modules-link` (room-of-requirement/seven#1068). Workspace
      # packages are resolved the way the tsc/vitest checks resolve them;
      # mkFromYAML reads a JSON-content pnpm-workspace.yaml without IFD.
      ciLinkEnabled =
        cfg.ciNodeModulesLink
        && (builtins.pathExists pnpmLockfile
          || throw "jackpkgs.nodejs.ciNodeModulesLink needs a pnpm-lock.yaml in jackpkgs.nodejs.projectRoot (${toString cfg.projectRoot}); there is nothing to pin without one.");
      ciLinkPackages = jackpkgsLib.resolvePackages {
        explicit = null;
        workspaceRoot = cfg.projectRoot;
        fromYAML = pkgsLib.mkFromYAML {jsonSidecar = true;};
      };
      ciNodeModulesLink = pkgs.writeShellScriptBin "ci-node-modules-link" ''
        set -euo pipefail
        ${jackpkgsLib.nodejs.mkCiNodeModulesLink {
          inherit nodeModules;
          workspaceRoot = cfg.projectRoot;
          packages = ciLinkPackages;
          lockfileHash = builtins.hashFile "sha256" pnpmLockfile;
          sha256sum = "${pkgs.coreutils}/bin/sha256sum";
        }}
      '';

      # Every declared dependency of the root and of each workspace package
      # resolves after a link (package-local or hoisted to the root), in a
      # scratch tree holding only the lockfile: no copy of the project source.
      # optionalDependencies and peers are platform- or host-dependent, so
      # they are not asserted.
      ciLinkDeps = pkg: let
        manifest = cfg.projectRoot + "/${pkg}/package.json";
        json =
          if builtins.pathExists manifest
          then builtins.fromJSON (builtins.readFile manifest)
          else {};
      in
        builtins.attrNames ((json.dependencies or {}) // (json.devDependencies or {}));
      ciLinkResolves = pkg: dep: ''
        if [ ! -e ${lib.escapeShellArg "${pkg}/node_modules/${dep}"} ] && [ ! -e ${lib.escapeShellArg "node_modules/${dep}"} ]; then
          echo ${lib.escapeShellArg "ci-node-modules-link: ${pkg} depends on ${dep}, which does not resolve after linking"} >&2
          missing=1
        fi
      '';
      ciLinkAssertions = lib.concatMapStrings (pkg: lib.concatMapStrings (ciLinkResolves pkg) (ciLinkDeps pkg)) (["."] ++ ciLinkPackages);
      mkLinkCheck = cmd:
        pkgs.runCommand cmd.name {nativeBuildInputs = [cmd];} ''
          set -euo pipefail
          mkdir ws && cd ws
          cp ${pnpmLockfile} pnpm-lock.yaml
          ${cmd.name}
          missing=0
          ${ciLinkAssertions}
          [ "$missing" -eq 0 ]
          touch $out
        '';
      ciNodeModulesLinkCheck = mkLinkCheck ciNodeModulesLink;

      # `jackpkgs-node-link` (ADR-058): the same linker in every devshell whose
      # project has a lockfile, run by the shellHook in a checkout that has no
      # node_modules of its own.  Its refusals name the repairs.
      nodeLinkEnabled =
        cfg.worktreeLinks.enable
        && (builtins.pathExists pnpmLockfile
          || throw "jackpkgs.nodejs.worktreeLinks.enable needs a pnpm-lock.yaml in jackpkgs.nodejs.projectRoot (${toString cfg.projectRoot}); there is nothing to pin without one.");
      nodeLink = pkgs.writeShellScriptBin "jackpkgs-node-link" ''
        set -euo pipefail
        ${jackpkgsLib.nodejs.mkCiNodeModulesLink {
          inherit nodeModules;
          name = "jackpkgs-node-link";
          workspaceRoot = cfg.projectRoot;
          packages = ciLinkPackages;
          lockfileHash = builtins.hashFile "sha256" pnpmLockfile;
          sha256sum = "${pkgs.coreutils}/bin/sha256sum";
          onLockMoved = ''
            echo "jackpkgs-node-link: this devshell was built for another lockfile, so its pinned tree would give stale versions. Either:" >&2
            echo "jackpkgs-node-link:   jackpkgs-node-install   (a writable install of this checkout's lockfile; online, because the pinned deps lack the new packages)" >&2
            echo "jackpkgs-node-link:   re-enter the devshell from this checkout (direnv reload / nix develop), which rebuilds the pinned tree for it" >&2
          '';
        }}
      '';

      # `jackpkgs-node-install`: a real, writable install in the checkout,
      # offline from the pinned deps while the lockfile still matches
      # (jackpkgs#467; see lib/default.nix).
      pnpmLockfile = cfg.projectRoot + "/pnpm-lock.yaml";
      pnpmGuard = pkgsLib.nodejs.mkPnpmGuard {
        inherit (sysCfg) pnpmPackage;
        inherit nodeInstall;
      };
      nodeInstall = pkgsLib.nodejs.mkNodeInstall {
        inherit pnpmDeps;
        lockfileHash =
          if builtins.pathExists pnpmLockfile
          then builtins.hashFile "sha256" pnpmLockfile
          else null;
        nodePackage = sysCfg.package;
        inherit (sysCfg) pnpmPackage;
      };
    in {
      jackpkgs.outputs.nodeModules = nodeModules;
      jackpkgs.outputs.pnpmDeps = pnpmDeps;
      jackpkgs.outputs.ciNodeModulesLink = lib.mkIf ciLinkEnabled ciNodeModulesLink;

      # Buildable directly so `just update-pnpm-hash` can provoke the FOD hash
      # mismatch without building the entire devshell closure alongside it.
      # optionalAttrs, not mkIf: `packages` is lazyAttrsOf, where an mkIf'd
      # attribute stays present and throws when forced.
      packages =
        {pnpm-deps = pnpmDeps;}
        // lib.optionalAttrs ciLinkEnabled {ci-node-modules-link = ciNodeModulesLink;};

      # package.json's `packageManager` must name the devshell's own pnpm
      # (seven#761).  On a mismatch pnpm switches itself to a downloaded
      # binary, which cannot run on NixOS (stub-ld), and the deps FOD is
      # fetched by a different pnpm than the one that wrote the lockfile.
      # Pin the version the devshell provides (or change `pnpmPackage`); a
      # Renovate bump of one without the other fails here.
      checks =
        lib.optionalAttrs ciLinkEnabled {ci-node-modules-link = ciNodeModulesLinkCheck;}
        // lib.optionalAttrs nodeLinkEnabled {jackpkgs-node-link = mkLinkCheck nodeLink;}
        // lib.optionalAttrs (pnpmPin != null) {
          pnpm-version-pin =
            if pnpmPin == sysCfg.pnpmPackage.version
            then pkgs.runCommand "pnpm-version-pin" {} "touch $out"
            else
              pkgs.runCommand "pnpm-version-pin" {} ''
                echo ${lib.escapeShellArg "package.json pins pnpm@${pnpmPin}, but the devshell's pnpm (jackpkgs.nodejs.pnpmPackage) is ${sysCfg.pnpmPackage.version}."} >&2
                echo ${lib.escapeShellArg "Set \"packageManager\": \"pnpm@${sysCfg.pnpmPackage.version}\" or change jackpkgs.nodejs.pnpmPackage (seven#761)."} >&2
                exit 1
              '';
        };

      jackpkgs.outputs.nodejsDevShell = pkgs.mkShell {
        packages =
          [
            sysCfg.package
            sysCfg.pnpmPackage
            nodeInstall
          ]
          ++ lib.optionals nodeLinkEnabled [nodeLink pnpmGuard];

        shellHook = ''
          node_modules_bin=""
          ${lib.optionalString (nodeModules != null) ''
            ${jackpkgsLib.nodejs.findNodeModulesBin "node_modules_bin" nodeModules}
          ''}
          if [ -n "$node_modules_bin" ]; then
            export PATH="$node_modules_bin:$PATH"
          else
            export PATH="$PWD/node_modules/.bin:$PATH"
          fi
          ${jackpkgsLib.nodejs.prependNixOwnedBins (sysCfg.nixOwnedBins ++ lib.optional nodeLinkEnabled pnpmGuard)}

          # Never let pnpm replace itself with a downloaded binary inside a
          # Nix shell: on NixOS that binary cannot run (seven#761).  The
          # pnpm-version-pin check keeps the pin and this pnpm equal.
          export pnpm_config_pm_on_fail=ignore
          ${lib.optionalString (pnpmPin != null && pnpmPin != sysCfg.pnpmPackage.version) ''
            echo ${lib.escapeShellArg "jackpkgs: package.json pins pnpm@${pnpmPin}, but this devshell provides pnpm ${sysCfg.pnpmPackage.version}; the pnpm-version-pin check fails until they match."} >&2
          ''}

          ${
            if nodeLinkEnabled
            then ''
              # A fresh checkout or worktree has no node_modules, so source that
              # resolves imports by walking up the tree (pulumi up, tsx) finds
              # nothing even though the tools on PATH work (jackpkgs#467).  Link
              # the pinned tree in (read-only, instant) unless the checkout has its
              # own install.  This also replaces a farm left by an older tree and
              # removes hand-made links to another checkout, so nothing can write
              # through them (ADR-058).  A lockfile that moved since this shell was
              # built is refused with the repairs, never linked.
                jackpkgs_ws="$PWD"
                while [ ! -f "$jackpkgs_ws/pnpm-lock.yaml" ] && [ ! -e "$jackpkgs_ws/.git" ] && [ "$jackpkgs_ws" != / ]; do
                  jackpkgs_ws="''${jackpkgs_ws%/*}"
              [ -n "$jackpkgs_ws" ] || jackpkgs_ws=/
                done
                if [ -f "$jackpkgs_ws/pnpm-lock.yaml" ]; then
                  jackpkgs_fresh=0
                  [ -e "$jackpkgs_ws/node_modules" ] || jackpkgs_fresh=1
                  # A checkout with an install of its own makes this a silent no-op.
                  # Anything else is reported with its repair and the shell goes on.
                  if (cd "$jackpkgs_ws" && JACKPKGS_NODE_LINK_QUIET=1 jackpkgs-node-link); then
                    if [ "$jackpkgs_fresh" = 1 ] && [ -e "$jackpkgs_ws/node_modules" ]; then
                      echo "jackpkgs: linked the pinned node_modules into $jackpkgs_ws (read-only). To change dependencies run 'pnpm install' or 'jackpkgs-node-install'." >&2
                    fi
                  else
                    echo "jackpkgs: node_modules was not linked (see above). For a writable install run: jackpkgs-node-install" >&2
                  fi
                  unset jackpkgs_fresh
                fi
                unset jackpkgs_ws
                    
            ''
            else ''
              # A checks/pre-commit run of mkWorkspaceRuntime against this
              # checkout replaces node_modules entries with read-only links into
              # the captured store tree, which `pnpm install` cannot write
              # through (EROFS); point at the exit instead of leaving it to be
              # rediscovered.
              if [ -L "$PWD/node_modules/.pnpm" ]; then
                echo "jackpkgs: node_modules is linked into the Nix store (left by a jackpkgs check or pre-commit hook run)." >&2
                echo "jackpkgs: pnpm install cannot write through it. To restore a local install:" >&2
                echo "jackpkgs:   jackpkgs-node-install" >&2
              fi
            ''
          }
          ${
            if nodeLinkEnabled
            then jackpkgsLib.nodejs.warnDanglingNodeModules
            else jackpkgsLib.nodejs.mkWarnDanglingNodeModules {linkCommand = false;}
          }
          ${lib.optionalString (!nodeLinkEnabled) ''
            # A fresh checkout or worktree has no node_modules, so source that
            # resolves imports by walking up the tree (pulumi up, tsx) finds
            # nothing even though the tools on PATH work (jackpkgs#467).
            if [ -f "$PWD/pnpm-lock.yaml" ] && [ ! -e "$PWD/node_modules" ]; then
              echo "jackpkgs: no node_modules in this checkout; run 'jackpkgs-node-install' (offline, from the pinned deps)." >&2
            fi
          ''}
        '';
      };

      # Minimal CI devshell for pnpm operations (install, build, pack).
      # Follows ADR-013 CI devshell conventions: no inputsFrom, no dev tools,
      # no interactive shell enhancements. Uses mkShellNoCC to avoid pulling
      # in the full C toolchain (gcc, binutils) — node + pnpm don't need it.
      devShells.ci-pnpm = pkgs.mkShellNoCC {
        name = "ci-pnpm";
        packages = [
          sysCfg.package
          sysCfg.pnpmPackage
          pkgs.gh
          pkgs.jq
        ];
        CI = true;
      };

      jackpkgs.shell.inputsFrom =
        lib.optional (config.jackpkgs.outputs.nodejsDevShell != null)
        config.jackpkgs.outputs.nodejsDevShell;
    };
  };
}
