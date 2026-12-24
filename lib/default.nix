{pkgs}:
with pkgs.lib;
let
  nodejsHelpers = import ./nodejs-helpers.nix {lib = pkgs.lib;};
in rec {
  # Add your library functions here

  # Isolated uv2nix Python environment builder (ADR 044)
  #
  # Requires flake inputs (uv2nix, pyproject-nix, pyproject-build-systems)
  # which are not available at lib/default.nix evaluation time.
  # Consumers call mkIsolatedUvEnvFactory with the inputs from their flake,
  # then use the returned function in perSystem context.
  #
  # Example:
  #   mkIsolatedUvEnv = jackpkgs.lib.python.mkIsolatedUvEnvFactory {
  #     inherit (inputs) uv2nix pyproject-nix pyproject-build-systems;
  #   };
  python.mkIsolatedUvEnvFactory = {
    uv2nix,
    pyproject-nix,
    pyproject-build-systems,
  }:
    import ./python-isolated-env.nix {
      inherit (pkgs) lib;
      inherit pkgs uv2nix;
      pyprojectNix = pyproject-nix;
      pyprojectBuildSystems = pyproject-build-systems;
    };

  # Justfile generation helpers
  # These helpers make it easy to generate justfile content without indentation issues
  justfile = import ./justfile-helpers.nix {lib = pkgs.lib;};

  # Helm chart packaging from GitHub source repos
  helmChart = import ./helm-chart.nix {
    lib = pkgs.lib;
    inherit pkgs;
  };

  # Python workspace path derivation helpers (ADR-041)
  pythonWorkspacePaths = import ./python-workspace-paths.nix {lib = pkgs.lib;};

  # Lean toolchain/manifest resolution helpers behind `jackpkgs.lean` (see
  # docs/internal/designs/049-lean-toolchain-module.md). Pass `pkgs.lib`
  # explicitly (as `justfile` above does) rather than `inherit lib;` -- there
  # is no `lib` binding in this file's own scope (`with pkgs.lib;` brings in
  # pkgs.lib's *attributes*, not a name `lib` itself).
  lean = import ./lean.nix {lib = pkgs.lib;};

  /**
  Build a YAML-to-Nix parser backed by yq-go IFD with an optional JSON
  sidecar optimization.

  Returns a function `fromYAML :: path -> attrset` suitable for passing to
  `discoverPnpmPackages` and other helpers that need to read YAML at
  evaluation time.

  A file whose content is itself a JSON object or array is parsed with
  `builtins.fromJSON` and no derivation is built.

  The `jsonSidecar` flag (default: true) enables the other fast path: if a
  pre-generated `.json` file exists adjacent to the `.yaml`/`.yml` file it
  is read with `builtins.fromJSON` and no derivation is built.  When false
  (or when the sidecar is absent) a `pkgs.runCommand` derivation invoking
  `yq -o=json` is used instead.

  Example:

  ```nix
  let fromYAML = jackpkgsLib.mkFromYAML { jsonSidecar = true; };
  in jackpkgsLib.discoverPnpmPackages { inherit workspaceRoot fromYAML; }
  ```
  */
  mkFromYAML = {
    jsonSidecar ? true,
  }: yamlFile: let
    yamlFileStr = toString yamlFile;
    jsonFile = removeSuffix ".yaml" (removeSuffix ".yml" yamlFileStr) + ".json";
    jsonExists = jsonSidecar && builtins.pathExists jsonFile;
    # A YAML file whose content is a JSON document (JSON is YAML) is parsed
    # directly, with no derivation: one file, nothing to keep in sync, and
    # evaluation stays free of import-from-derivation (cavinsresearch/zeus#5472).
    # Only a document that is one object or array, start to end, is taken
    # this way (a trailing `# comment` keeps the yq path). A flow mapping that
    # is not strict JSON (unquoted keys) fails here loudly, naming the file,
    # rather than silently parsing differently; `tryEval` cannot catch a
    # `fromJSON` parse error, so there is no quiet fallback to offer.
    content = builtins.readFile yamlFile;
    jsonContent = builtins.match "[[:space:]]*[{[].*[]}][[:space:]]*" content != null;
  in
    if jsonExists
    then builtins.fromJSON (builtins.readFile jsonFile)
    else if jsonContent
    then
      builtins.addErrorContext "while parsing ${yamlFileStr} as JSON (mkFromYAML: content that starts with { or [ and ends with } or ] is read as strict JSON; quote its keys, or write it as block YAML)"
      (builtins.fromJSON content)
    else
      builtins.fromJSON (builtins.readFile (pkgs.runCommand "yaml-to-json" {
          nativeBuildInputs = [pkgs.yq-go];
        }
        "yq -o=json '.' ${yamlFile} > $out"));

  /**
  Filter an attribute set so that it is returned only when the
  evaluation `system` is included in `systems`.

  Example:

  ```nix
  myLib.onlyOnSystems ["x86_64-linux" "aarch64-linux"] pkgs.system {
    foo = ...;
  }
  ```
  will yield the `foo` attribute only on the listed systems.
  */
  onlyOnSystems = systems: system: attrs:
    optionalAttrs (elem system systems) attrs;

  /**
  Filter an attribute set of packages using each package's
  `meta.platforms` field. Packages without a `meta.platforms`
  specification are kept.

  Example:

  ```nix
  myLib.filterByPlatforms pkgs.system {
    foo = pkgs.callPackage ./foo {};
    bar = pkgs.callPackage ./bar {};
  }
  ```
  will omit any package whose `meta.platforms` list does not
  include the current system.
  */
  filterByPlatforms = system: attrs:
    filterAttrs (_: pkg: let
      pls = attrByPath ["meta" "platforms"] platforms.all pkg;
    in
      elem system pls)
    attrs;

  # Default exclude patterns for code quality tools.
  #
  # Note: treefmt uses glob patterns, while pre-commit hooks use regular
  # expressions.
  # References:
  # - https://treefmt.com/latest/getting-started/configure/ (excludes are glob patterns)
  # - https://pre-commit.com/#regular-expressions (exclude is a regex)
  #
  # Example:
  #
  # myLib.defaultExcludes.treefmt
  # => ["node_modules/**" "dist/**" ".direnv/**" ".jj/**" ".venv/**" "__pycache__/**" "/nix/**"]
  #
  # myLib.defaultExcludes.preCommit
  # => ["/node_modules/" "/dist/" "/.direnv/" "/.jj/" "/.venv/" "/__pycache__/" "^nix/"]
  defaultExcludeDirs = [
    {name = "node_modules";}
    {name = "dist";}
    {name = ".direnv";}
    {name = ".jj";}
    {name = ".venv";}
    {name = "__pycache__";}
    {
      name = "nix";
      rootOnly = true;
    }
  ];

  treefmtExcludesFromDirs = dirs:
    map (dir: let
      rootOnly = dir.rootOnly or false;
    in
      if rootOnly
      then "/${dir.name}/**"
      else "${dir.name}/**")
    dirs;

  preCommitExcludesFromDirs = dirs:
    map (dir: let
      rootOnly = dir.rootOnly or false;
      name = escapeRegex dir.name;
    in
      if rootOnly
      then "^${name}/"
      else "/${name}/")
    dirs;

  defaultExcludes = {
    treefmt = treefmtExcludesFromDirs defaultExcludeDirs;
    preCommit = preCommitExcludesFromDirs defaultExcludeDirs;
  };

  /**
  A standalone `capture-node-modules <out-dir>` CLI wrapping
  `jackpkgsLib.nodejs.captureNodeModules` (lib/nodejs-helpers.nix).

  `captureNodeModules` is a `lines`-typed shell fragment that every caller
  previously had to splice into its own script, relying on an ambient `$out`
  env var — four separate bugs in that cluster (quoting, `--` separators,
  `ln -sfn` nesting semantics, dangling symlinks) were all instances of the
  same failure mode: correctness depended on how each caller's Nix-string
  concatenation interacted with shell quoting, not on domain logic.

  This wrapper turns the boundary into a real subprocess with typed argv (an
  explicit `<out-dir>` argument, not an ambient env var) instead of text a
  caller must correctly concatenate. It changes only the entry point — the
  capture logic itself (`captureNodeModules`) is unchanged, so ADR-047's
  invariants and the fixture-check coverage for it still apply verbatim.

  Example:

  ```nix
  installPhase = "${jackpkgsLib.nodejs.mkCaptureNodeModulesCli}/bin/capture-node-modules \"$out\"";
  ```
  */
  nodejs.mkCaptureNodeModulesCli = let
    nodejsHelpers = import ./nodejs-helpers.nix {lib = pkgs.lib;};
  in
    pkgs.writeShellApplication {
      name = "capture-node-modules";
      runtimeInputs = [pkgs.coreutils pkgs.findutils];
      text = ''
        if [ "$#" -ne 1 ]; then
          echo "usage: capture-node-modules <out-dir>" >&2
          exit 1
        fi
        out="$1"
        ${nodejsHelpers.nodejs.captureNodeModules}
      '';
    };

  /*
  A writable, local `pnpm install` built from the flake's pinned pnpm deps,
  with no network access (jackpkgs#467).

  The nodejs devshell builds `node_modules` in the store, and only its `.bin`
  reaches PATH, so anything that resolves imports by walking up from a source
  file (Pulumi's Node host, tsx, an ad-hoc script) finds nothing in a fresh
  worktree. Linking the store tree into the checkout fools pnpm's up-to-date
  check (ADR-047), so this makes a real install instead.

  Run from the pnpm workspace root. In order, it:
  - removes a jackpkgs store-link farm (left by checks or hooks), which
    otherwise makes `pnpm install` a silent no-op;
  - when pnpm-lock.yaml still hashes to `lockfileHash` (the lockfile the
    deps were fetched for), unpacks the pinned store once into
    $XDG_CACHE_HOME/jackpkgs/pnpm-store/<deps> (pruning older ones) and runs
    `pnpm install --offline --frozen-lockfile` against it;
  - when the lockfile has moved on, says so and runs an online
    `pnpm install --frozen-lockfile`, since the pinned store lacks the new
    packages.
  Extra arguments are passed to `pnpm install`.

  `pnpmDeps` is the fetchPnpmDeps output (or a shell expression naming it);
  `lockfileHash` is a sha256 hex string or null (null skips the comparison).
  `mkNodeInstallScript` returns the script text, so a test can run it inside
  a build; `mkNodeInstall` wraps it as the `jackpkgs-node-install` command.
  */
  nodejs.mkNodeInstallScript = {
    pnpmDeps,
    lockfileHash,
  }: ''
    if [ ! -f pnpm-lock.yaml ]; then
      echo "jackpkgs-node-install: no pnpm-lock.yaml in $PWD; run it from the pnpm workspace root." >&2
      exit 1
    fi
    # Use the devshell's pnpm. Never let it switch to a downloaded one, which
    # cannot run on NixOS (seven#761); and the lockfile was already verified
    # when the deps were fetched.
    export pnpm_config_pm_on_fail=ignore
    export pnpm_config_trust_lockfile=true

    ${nodejsHelpers.linkHelpers}
    jackpkgs_root="$(pwd -P)"

    # A farm of store links (what mkWorkspaceRuntime leaves) makes `pnpm
    # install` a silent no-op, so it goes first.
    if [ -L node_modules/.modules.yaml ] || [ -L node_modules/.pnpm ]; then
      echo "jackpkgs-node-install: removing node_modules links into the Nix store left by checks or hooks" >&2
      farm=1
    fi
    # Any `node_modules` link that is dangling, into the store, or outside this
    # checkout goes before pnpm runs, wherever it is: pnpm follows a link and
    # writes through it, which is how an install in a worktree whose
    # node_modules was hand-linked to the main checkout wrote into that
    # checkout (ADR-058).  Only the links are removed, never what they point at;
    # a link that stays inside the checkout is the developer's own and is kept.
    jackpkgs_prune_tree
    if [ "''${farm:-}" = 1 ]; then
      rm -rf node_modules
    fi

    ${pkgs.lib.optionalString (lockfileHash != null) ''
      lock_hash="$(sha256sum pnpm-lock.yaml)"
      if [ "''${lock_hash%% *}" != ${pkgs.lib.escapeShellArg lockfileHash} ]; then
        echo "jackpkgs-node-install: pnpm-lock.yaml differs from the one the pinned deps were fetched for; installing online." >&2
        exec pnpm install --frozen-lockfile "$@"
      fi
    ''}
    deps="${pnpmDeps}"
    cache="''${XDG_CACHE_HOME:-$HOME/.cache}/jackpkgs/pnpm-store"
    store="$cache/$(basename "$deps")"
    # The cache is shared by every checkout on the machine, and another
    # jackpkgs-node-install may be reading any store in it. So a store is
    # only ever published whole (unpacked privately, then one rename), and
    # nothing in use is deleted: eviction takes only stores unused for 14
    # days.
    if [ ! -f "$store/.jackpkgs-complete" ]; then
      echo "jackpkgs-node-install: unpacking the pinned pnpm store into $store" >&2
      mkdir -p "$cache"
      unpack="$(mktemp -d "$cache/.unpack.XXXXXX")"
      tar --zstd -xf "$deps/pnpm-store.tar.zst" -C "$unpack"
      chmod -R u+w "$unpack"
      # fetchPnpmDeps ships pnpm 11's index as a SQL dump (reproducibility).
      if [ -f "$unpack/v11/index.db.sql" ]; then
        sqlite3 "$unpack/v11/index.db" < "$unpack/v11/index.db.sql"
        rm "$unpack/v11/index.db.sql"
      fi
      touch "$unpack/.jackpkgs-complete"
      # A store without its marker was never published (a run killed by an
      # older version of this script); nobody can be using it.
      if [ -e "$store" ] && [ ! -f "$store/.jackpkgs-complete" ]; then
        rm -rf "$store"
      fi
      # If a concurrent run published first, its copy wins and ours goes.
      if ! mv -T "$unpack" "$store" 2>/dev/null; then
        rm -rf "$unpack"
      fi
    fi
    # Mark this store as used; evict stores (and abandoned unpacks) idle for
    # 14 days.
    touch "$store/.jackpkgs-complete"
    find "$cache" -mindepth 2 -maxdepth 2 -name .jackpkgs-complete -mtime +14 -printf '%h\0' \
      | xargs -0r rm -rf --
    find "$cache" -mindepth 1 -maxdepth 1 -name '.unpack.*' -mtime +14 -exec rm -rf -- {} +
    exec pnpm install --offline --frozen-lockfile --store-dir "$store" "$@"
  '';

  nodejs.mkNodeInstall = {
    pnpmDeps,
    lockfileHash,
    nodePackage,
    pnpmPackage,
  }:
    pkgs.writeShellApplication {
      name = "jackpkgs-node-install";
      runtimeInputs = [nodePackage pnpmPackage pkgs.coreutils pkgs.findutils pkgs.gnutar pkgs.zstd pkgs.sqlite];
      text = nodejs.mkNodeInstallScript {inherit pnpmDeps lockfileHash;};
    };

  /*
  The `pnpm` the devshell puts first on PATH (ADR-058).

  A checkout holding the read-only link farm (`jackpkgs-node-link`) cannot take
  `pnpm install`/`add`/...: pnpm tries to write into the Nix store and fails
  with EROFS. So when the nearest workspace root (the closest directory at or
  above $PWD with a pnpm-lock.yaml, never crossing a .git) holds a farm, a
  command that changes node_modules first runs `jackpkgs-node-install`, which
  replaces the farm with a writable install, and says so on stderr. Every other
  call (no farm, or a command that does not change node_modules) is
  `exec <pnpm> "$@"`: same arguments, same exit code, no output of its own.

  `pnpm` and `nodeInstall` are absolute command paths.
  */
  nodejs.mkPnpmGuardScript = {
    pnpm,
    nodeInstall,
  }: ''
    jackpkgs_ws="$PWD"
    while [ ! -f "$jackpkgs_ws/pnpm-lock.yaml" ] && [ ! -e "$jackpkgs_ws/.git" ] && [ "$jackpkgs_ws" != / ]; do
      jackpkgs_ws="''${jackpkgs_ws%/*}"
      [ -n "$jackpkgs_ws" ] || jackpkgs_ws=/
    done
    # The command is the first argument that is not an option (or an option's
    # value): `pnpm --filter app add zod` and `pnpm -r install` change
    # node_modules too.
    jackpkgs_cmd=""
    jackpkgs_skip=0
    for jackpkgs_arg in "$@"; do
      if [ "$jackpkgs_skip" = 1 ]; then
        jackpkgs_skip=0
        continue
      fi
      case "$jackpkgs_arg" in
        -C | --dir | -F | --filter | --filter-prod | --reporter | --loglevel) jackpkgs_skip=1 ;;
        -*) ;;
        *)
          jackpkgs_cmd="$jackpkgs_arg"
          break
          ;;
      esac
    done
    case "$jackpkgs_cmd" in
      install | i | add | remove | rm | uninstall | un | update | up | upgrade | dedupe | prune | rebuild | rb | patch | patch-commit | import | link | ln | unlink | fetch)
        jackpkgs_why=""
        if [ -L "$jackpkgs_ws/node_modules/.pnpm" ] || [ -L "$jackpkgs_ws/node_modules/.modules.yaml" ]; then
          jackpkgs_why="is the read-only pinned link farm"
        elif [ -L "$jackpkgs_ws/node_modules" ]; then
          # A node_modules that is itself a link: pnpm would follow it and write
          # into whatever it points at.  A link to a directory inside this
          # checkout is the developer's own layout and is left to pnpm.
          jackpkgs_root="$(cd -P -- "$jackpkgs_ws" 2>/dev/null && pwd -P)"
          jackpkgs_to="$(cd -P -- "$jackpkgs_ws/node_modules" 2>/dev/null && pwd -P)" || jackpkgs_to=""
          case "$jackpkgs_to" in
            "$jackpkgs_root"/*) ;;
            *) jackpkgs_why="is a link to ''${jackpkgs_to:-nowhere}, outside this checkout" ;;
          esac
        fi
        if [ -n "$jackpkgs_why" ]; then
          echo "jackpkgs: node_modules in $jackpkgs_ws $jackpkgs_why; running jackpkgs-node-install first (it replaces it with a writable install of this checkout)." >&2
          (cd "$jackpkgs_ws" && ${nodeInstall}) || exit $?
        fi
        ;;
    esac
    exec ${pnpm} "$@"
  '';

  nodejs.mkPnpmGuard = {
    pnpmPackage,
    nodeInstall,
  }:
    pkgs.writeShellApplication {
      name = "pnpm";
      text = nodejs.mkPnpmGuardScript {
        pnpm = "${pnpmPackage}/bin/pnpm";
        nodeInstall = "${nodeInstall}/bin/jackpkgs-node-install";
      };
    };
}
