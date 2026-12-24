{lib}: let
  # ---------------------------------------------------------------------------
  # Validation helpers
  # ---------------------------------------------------------------------------
  # Private primitive: throw if `needle` is found in `s`, otherwise return `s`.
  # Used to compose validateWorkspacePath and validatePackageName without
  # repeating the hasInfix pattern for every checked substring.
  assertNotContains = needle: msg: s:
    if lib.hasInfix needle s
    then throw msg
    else s;

  validateWorkspacePath = path:
    lib.pipe path [
      (assertNotContains ".." "Invalid workspace path '${path}': contains '..' (path traversal not allowed)")
      (assertNotContains "\n" "Invalid workspace path '${path}': contains newline")
      (p:
        if lib.hasPrefix "/" p
        then throw "Invalid workspace path '${path}': absolute paths not allowed"
        else p)
      # The generated shell removes link destinations before creating them, so
      # an empty segment would turn `rm -rf <pkg>/node_modules` into an
      # absolute `/node_modules`.  Reject it at evaluation time instead.
      (p:
        if p == ""
        then throw "Invalid workspace path: empty string"
        else p)
    ];

  validatePackageName = name:
    lib.pipe name [
      (assertNotContains ".." "Invalid package name '${name}': contains '..' (path traversal not allowed)")
      (assertNotContains "\n" "Invalid package name '${name}': contains newline")
      # Same reasoning as validateWorkspacePath: an empty name would make the
      # destination `node_modules/` itself.
      (n:
        if n == ""
        then throw "Invalid package name: empty string"
        else n)
    ];

  # ---------------------------------------------------------------------------
  # Workspace glob expansion
  # ---------------------------------------------------------------------------

  # Expand a single workspace glob pattern relative to workspaceRoot.
  #
  # Supported patterns:
  #   "dir/*"     - expands to all immediate subdirectories of dir/
  #   "some/path" - returned as-is (treated as a literal package path)
  #
  # Not supported:
  #   "**"        - recursive globs are rejected with a clear error
  #
  # NOTE: workspaceRoot must be a path already present in the Nix store
  # (e.g. inputs.self.outPath) or a local path accessible at evaluation
  # time.  Callers are responsible for providing a store-resident root so
  # that builtins.readDir does not introduce unintentional impurity.
  expandWorkspaceGlob = workspaceRoot: glob: let
    validatedGlob = validateWorkspacePath glob;
  in
    if lib.hasInfix "**" validatedGlob
    then throw "Recursive globs (**) not supported in workspace patterns (got '${validatedGlob}' under ${toString workspaceRoot}). Use explicit paths or 'dir/*' patterns."
    else if lib.hasSuffix "/*" validatedGlob
    then let
      dir = lib.removeSuffix "/*" validatedGlob;
      fullPath = workspaceRoot + "/${dir}";
      entries =
        if builtins.pathExists fullPath
        then builtins.readDir fullPath
        else {};
      subdirs = lib.filterAttrs (name: type: type == "directory" && name != "." && name != "..") entries;
    in
      map (name: "${dir}/${name}") (lib.attrNames subdirs)
    else [validatedGlob];

  # ---------------------------------------------------------------------------
  # Shell link primitives
  # ---------------------------------------------------------------------------

  # `ln -sfn <target> <dest>` does not replace <dest> when <dest> is a real
  # directory: ln resolves it as a destination *directory* and creates
  # <dest>/<basename target> instead.  In a workspace where someone has run
  # `pnpm install` — which materializes real per-package node_modules
  # directories — that produced `<pkg>/node_modules/node_modules -> /nix/store/...`,
  # so the pinned dependency tree was silently ignored and tools resolved
  # whatever local pnpm state happened to be on disk.
  #
  # GNU coreutils has `ln -sfnT` for exactly this, but these scripts also run on
  # darwin, so the destination is removed explicitly instead.
  #
  # jackpkgs_link intentionally clobbers a real directory: the whole point of
  # the runtime is that dependency resolution comes from the pinned tree, and a
  # loud-but-fatal alternative would break every working copy that has run
  # `pnpm install`.  It prints a notice when it does, since the developer loses
  # their local install and needs `jackpkgs-node-install` to get it back.  The
  # notice is self-limiting — after the first run the destination is a symlink.
  #
  # Emitted by both mkWorkspaceSymlinks and mkWorkspaceRuntime; redefining the
  # functions when both are used in one script is harmless.
  # Every path argument is passed after `--` so a destination that begins with
  # `-` (a package directory named `-foo`, say) is treated as an operand rather
  # than as an option bundle.  The eval-time validators do not reject a leading
  # hyphen, so this is the layer that makes it harmless.
  #
  # Two rules hold for everything below (ADR-058): a link is only ever removed
  # with `rm -f` on the link itself, never through it, so no helper can write
  # into the directory a link points at; and a `node_modules` link that is
  # dangling, points into the Nix store, or resolves outside the checkout
  # ($jackpkgs_root, the physical working directory) is "unwanted" and does not
  # survive a jackpkgs step.  A store link is the farm itself (re-created when
  # still wanted); a link outside the checkout is the hand-made
  # `node_modules -> <main checkout>/node_modules` that lets `pnpm install` write
  # into another checkout and lets Node resolve another checkout's packages.
  linkHelpers = ''
    # The directory holding <path> must itself be inside the checkout: a parent
    # component that is a link to another checkout would turn the rm and the ln
    # below into writes there.
    # shellcheck disable=SC2329
    jackpkgs_parent_ok() {
      : "''${jackpkgs_root:=$(pwd -P)}"
      jackpkgs_pdir="''${1%/*}"
      [ "$jackpkgs_pdir" != "$1" ] || jackpkgs_pdir=.
      [ -n "$jackpkgs_pdir" ] || jackpkgs_pdir=/
      jackpkgs_parent="$(cd -P -- "$jackpkgs_pdir" 2>/dev/null && pwd -P)" || return 1
      case "$jackpkgs_parent" in
        "$jackpkgs_root" | "$jackpkgs_root"/*) return 0 ;;
      esac
      echo "jackpkgs: refusing to write $1: its directory resolves to $jackpkgs_parent, outside this checkout ($jackpkgs_root)." >&2
      return 1
    }

    # jackpkgs_real_content <node_modules>: success when <node_modules> is a
    # real directory that holds something a farm never does: a regular file
    # (`.modules.yaml`), a real directory (`.pnpm`, `.bin`) or any other entry
    # that is not a link.  Tool caches written into a farm's own real directory
    # (vite and vitest default to `node_modules/.vite`) and scope directories do
    # not count, or the first test run would turn a farm into an "install" that
    # is never refreshed.
    # shellcheck disable=SC2329
    jackpkgs_real_content() {
      jackpkgs_rc_dir="$1"
      if [ -L "$1" ]; then
        # A link to a directory inside this checkout is the developer's own
        # layout (node_modules -> .nm-real): judge what it points at.  A link
        # to anywhere else is not an install of this checkout.
        jackpkgs_rc_dir="$(cd -P -- "$1" 2>/dev/null && pwd -P)" || return 1
        case "$jackpkgs_rc_dir" in
          "$jackpkgs_root"/*) ;;
          *) return 1 ;;
        esac
      fi
      [ -d "$jackpkgs_rc_dir" ] || return 1
      [ -n "$(find "$jackpkgs_rc_dir" -mindepth 1 -maxdepth 1 ! -type l ! -name '.vite' ! -name '.cache' ! -name '.vitest*' ! -name '@*' -print | head -n 1)" ]
    }

    # jackpkgs_mkdir_p <dir>: mkdir -p, refused when the nearest existing
    # ancestor resolves outside the checkout (a linked parent would make the
    # mkdir create directories in another checkout).
    # shellcheck disable=SC2329
    jackpkgs_mkdir_p() {
      jackpkgs_mk="$1"
      while [ ! -e "$jackpkgs_mk" ] && [ ! -L "$jackpkgs_mk" ]; do
        jackpkgs_up="''${jackpkgs_mk%/*}"
        if [ "$jackpkgs_up" = "$jackpkgs_mk" ]; then jackpkgs_mk=.; break; fi
        [ -n "$jackpkgs_up" ] || { jackpkgs_mk=/; break; }
        jackpkgs_mk="$jackpkgs_up"
      done
      jackpkgs_parent_ok "$jackpkgs_mk/x" || return 1
      mkdir -p -- "$1"
    }

    # With jackpkgs_keep_real set (the developer-facing linker), a real
    # directory is never removed recursively: only an empty one is replaced and
    # anything else is a refusal.  Unset (checks and hooks, ADR-040), a real
    # directory is replaced with a notice, as before.
    # shellcheck disable=SC2329
    jackpkgs_link() {
      jackpkgs_parent_ok "$2" || return 1
      # Already what we would create: leave it, so a farm that is current is not
      # torn down and rebuilt (a reader mid-run would see entries vanish).
      if [ -L "$2" ] && [ "$(readlink -- "$2")" = "$1" ]; then
        return 0
      fi
      if [ -d "$2" ] && [ ! -L "$2" ]; then
        if [ -n "''${jackpkgs_keep_real:-}" ]; then
          rmdir -- "$2" || {
            echo "jackpkgs: refusing to replace the real directory $2 (it is not empty)." >&2
            return 1
          }
        else
          echo "jackpkgs: replacing real directory $2 with a link into the pinned dependency tree (restore a local install with: jackpkgs-node-install)" >&2
          rm -rf -- "$2"
        fi
      fi
      # -n makes ln replace an existing link to a directory instead of writing
      # inside its target, which is what a concurrent run (hook plus shellHook)
      # would otherwise hit.
      ln -sfn -- "$1" "$2"
    }

    # Scope directories (node_modules/@foo) must be real directories we can
    # write into.  A leftover symlink from a previous layout would point at a
    # read-only store path, so replace it rather than link into it.
    # shellcheck disable=SC2329
    jackpkgs_ensure_dir() {
      jackpkgs_parent_ok "$1" || return 1
      if [ -L "$1" ]; then
        rm -f -- "$1"
      fi
      mkdir -p -- "$1"
    }

    # jackpkgs_unwanted_link <path>: success when <path> is a symlink that must
    # not stay (see above).  Sets jackpkgs_why to "foreign" (resolves outside the
    # checkout) or "stale" (dangling, or into the Nix store).
    # shellcheck disable=SC2329
    jackpkgs_unwanted_link() {
      [ -L "$1" ] || return 1
      jackpkgs_why=stale
      jackpkgs_target="$(cd -P -- "$1" 2>/dev/null && pwd -P)" || return 0
      case "$jackpkgs_target" in
        "''${jackpkgs_keep_store:-/nonexistent}"/*) return 1 ;;
        /nix/store/*) return 0 ;;
        "$jackpkgs_root" | "$jackpkgs_root"/*) return 1 ;;
      esac
      jackpkgs_why=foreign
      return 0
    }

    jackpkgs_pruned_foreign=0
    # shellcheck disable=SC2329
    jackpkgs_prune_one() {
      # Not through a parent that resolves outside the checkout.
      jackpkgs_parent_ok "$1" || return 0
      if jackpkgs_unwanted_link "$1"; then
        if [ "$jackpkgs_why" = foreign ]; then
          jackpkgs_pruned_foreign=$((jackpkgs_pruned_foreign + 1))
          echo "jackpkgs: removed $1, a link to $jackpkgs_target outside this checkout (only the link; its target was not touched)" >&2
        fi
        rm -f -- "$1"
      fi
    }

    # jackpkgs_prune_links <node_modules>...: remove unwanted links at
    # <node_modules> itself and among its entries (scope entries included).
    # Only entries whose link target is absolute are examined, which is what a
    # store farm or a hand-made link has and what pnpm's own (relative) links do
    # not.  Plain shell and readlink without -f: these scripts also run on
    # darwin, where find has no -lname.
    # shellcheck disable=SC2329
    jackpkgs_prune_links() {
      for jackpkgs_nm in "$@"; do
        if [ -L "$jackpkgs_nm" ]; then
          jackpkgs_prune_one "$jackpkgs_nm"
          continue
        fi
        [ -d "$jackpkgs_nm" ] || continue
        for jackpkgs_entry in "$jackpkgs_nm"/* "$jackpkgs_nm"/.[!.]*; do
          if [ -L "$jackpkgs_entry" ]; then
            case "$(readlink -- "$jackpkgs_entry")" in
              /*) jackpkgs_prune_one "$jackpkgs_entry" ;;
            esac
          elif [ -d "$jackpkgs_entry" ]; then
            case "$jackpkgs_entry" in
              */@*)
                for jackpkgs_member in "$jackpkgs_entry"/*; do
                  if [ -L "$jackpkgs_member" ]; then
                    case "$(readlink -- "$jackpkgs_member")" in
                      /*) jackpkgs_prune_one "$jackpkgs_member" ;;
                    esac
                  fi
                done
                ;;
            esac
          fi
        done
      done
    }

    # jackpkgs_prune_tree: jackpkgs_prune_links over every node_modules in the
    # checkout (links and real directories alike; real ones are not entered
    # beyond their entries).  Other checkouts nested in this one
    # (.claude/worktrees/*, .worktrees/*) are not this checkout's to clean.
    # shellcheck disable=SC2329
    jackpkgs_prune_tree() {
      # Roots of other checkouts below this one (a `.git` file or directory at
      # depth 2 or more: git worktrees, submodules): not ours to clean.
      jackpkgs_nested=()
      while IFS= read -r -d "" jackpkgs_gitdir; do
        jackpkgs_nested+=("''${jackpkgs_gitdir%/.git}/")
      done < <(find . -mindepth 2 \( -name node_modules \) -prune -o -name .git -print0 -prune)
      while IFS= read -r -d "" jackpkgs_found; do
        jackpkgs_skip=0
        for jackpkgs_n in "''${jackpkgs_nested[@]}"; do
          case "$jackpkgs_found" in "$jackpkgs_n"*) jackpkgs_skip=1 ;; esac
        done
        [ "$jackpkgs_skip" = 1 ] || jackpkgs_prune_links "$jackpkgs_found"
      done < <(find . \( -name .git -o -name .jj -o -path ./.claude/worktrees -o -path ./.worktrees \) -prune -o -name node_modules -print0 -prune)
    }

    # jackpkgs_assert_resolves <package-dir> <dependency>: Node's lookup of
    # <dependency> from <package-dir> (the nearest ancestor node_modules/<name>,
    # symlinks followed) must land inside the checkout.  A package whose own
    # node_modules is a store link has no workspace links, so the lookup walks
    # up; in a worktree nested under another checkout it would walk right out
    # of this one and run that checkout's code (seven#1263).  Prints the
    # resolved location and fails otherwise.  Returns 2 when nothing resolves.
    #
    # With a third argument (the dependency's directory relative to the
    # checkout) the lookup must land on exactly that directory, so a sibling
    # checkout whose path shares a prefix, or a different package of this one,
    # is refused as well.  Without it only "inside the checkout" is required.
    # shellcheck disable=SC2329
    jackpkgs_assert_resolves() {
      jackpkgs_at="$(cd -P -- "$jackpkgs_root/$1" 2>/dev/null && pwd -P)" || jackpkgs_at="$jackpkgs_root/$1"
      while :; do
        if [ -e "$jackpkgs_at/node_modules/$2" ]; then
          jackpkgs_hit="$(cd -P -- "$jackpkgs_at/node_modules/$2" 2>/dev/null && pwd -P)" || {
            echo "jackpkgs: $1 depends on workspace package $2, but $jackpkgs_at/node_modules/$2 is not a directory that resolves (a dangling link, or a link to a file)." >&2
            return 1
          }
          if [ -n "''${3:-}" ]; then
            jackpkgs_want="$(cd -P -- "$jackpkgs_root/$3" 2>/dev/null && pwd -P)" || jackpkgs_want="$jackpkgs_root/$3"
            # The dependency's own directory must be in this checkout too: a
            # package directory that is itself a link elsewhere would make a
            # lookup that follows the same link "equal" to it.
            case "$jackpkgs_want" in
              "$jackpkgs_root"/*) ;;
              *)
                echo "jackpkgs: workspace package $2 ($3) resolves to $jackpkgs_want, outside this checkout ($jackpkgs_root)." >&2
                return 1
                ;;
            esac
            [ "$jackpkgs_hit" = "$jackpkgs_want" ] && return 0
            echo "jackpkgs: $1 depends on workspace package $2, which resolves to $jackpkgs_hit instead of $jackpkgs_want." >&2
            return 1
          fi
          case "$jackpkgs_hit" in
            "$jackpkgs_root"/*) return 0 ;;
          esac
          echo "jackpkgs: $1 depends on workspace package $2, which resolves to $jackpkgs_hit, outside this checkout ($jackpkgs_root)." >&2
          return 1
        fi
        [ "$jackpkgs_at" = / ] && break
        jackpkgs_at="''${jackpkgs_at%/*}"
        [ -n "$jackpkgs_at" ] || jackpkgs_at=/
      done
      return 2
    }
  '';

  # ---------------------------------------------------------------------------
  # Workspace symlink generation
  # ---------------------------------------------------------------------------

  # Generate a shell snippet that creates node_modules symlinks for each
  # workspace package so tools like tsc and biome can resolve cross-package
  # imports.
  #
  # For each package in `packages`:
  #   1. Read package.json from workspaceRoot/<pkg>/package.json to get the
  #      package name (supports @scope/name scoped packages).
  #   2. Emit `jackpkgs_ensure_dir node_modules/@scope` when scoped.
  #   3. Emit `jackpkgs_link $(pwd)/<pkg> node_modules/<name>`.
  #
  # NOTE: workspaceRoot must be a Nix store path (e.g. inputs.self.outPath).
  # builtins.readFile is called at evaluation time against the store copy,
  # not against the mutable workspace.  This is intentional: the source is
  # added to the store via `self` before evaluation, so the read is pure
  # within a given evaluation.
  mkWorkspaceSymlinks = workspaceRoot: packages:
    linkHelpers
    + lib.concatMapStringsSep "\n" (pkg: let
      pkgJsonPath = workspaceRoot + "/${pkg}/package.json";
      rawPkgName =
        if builtins.pathExists pkgJsonPath
        then (builtins.fromJSON (builtins.readFile pkgJsonPath)).name
        else null;
      pkgName =
        if rawPkgName != null
        then validatePackageName rawPkgName
        else null;
      nameparts = lib.optionals (pkgName != null) (lib.splitString "/" pkgName);
      isScoped = pkgName != null && lib.hasPrefix "@" pkgName && builtins.length nameparts == 2;
      scope = lib.optionalString isScoped (builtins.elemAt nameparts 0);
    in
      if pkgName == null
      then "# Skipping workspace symlink for ${pkg}: package.json not found"
      else
        lib.optionalString isScoped "jackpkgs_ensure_dir node_modules/${lib.escapeShellArg scope}\n"
        # `$(pwd)` is quoted on its own and the escaped package path is
        # concatenated outside those quotes.  escapeShellArg only omits its
        # single quotes for the `[[:alnum:],._+:@%/-]` character class, so a
        # workspace path containing anything else (a space, most obviously)
        # comes back as `'my pkg'` — and interpolating that *inside* a
        # double-quoted string would make the quotes literal characters in the
        # symlink target.  Concatenating instead keeps them as shell quoting,
        # which is also correct under the pre-24.05 escapeShellArg that quoted
        # unconditionally (this is library code; consumers pin their own
        # nixpkgs).
        + "jackpkgs_link \"\$(pwd)\"/${lib.escapeShellArg (validateWorkspacePath pkg)} node_modules/${lib.escapeShellArg pkgName}")
    packages;

  # ---------------------------------------------------------------------------
  # pnpm workspace discovery
  # ---------------------------------------------------------------------------

  # Discover pnpm workspace packages from pnpm-workspace.yaml (or .yml).
  #
  # `fromYAML` is a caller-supplied function :: path -> attrset that parses
  # YAML.  It is kept as an argument here (rather than hard-coding yq-go IFD)
  # so that callers can inject a test double or a pre-parsed JSON sidecar
  # during evaluation without triggering IFD.
  #
  # expandWorkspaceGlob is called directly (no jackpkgsLib indirection needed)
  # because all helpers live in the same file.
  discoverPnpmPackages = {
    workspaceRoot,
    fromYAML,
  }: let
    yamlPathYaml = workspaceRoot + "/pnpm-workspace.yaml";
    yamlPathYml = workspaceRoot + "/pnpm-workspace.yml";
    yamlPath =
      if builtins.pathExists yamlPathYaml
      then yamlPathYaml
      else if builtins.pathExists yamlPathYml
      then yamlPathYml
      else null;
    yamlExists = yamlPath != null;
    workspaceYaml =
      if yamlExists
      then fromYAML yamlPath
      else {};
    patterns = workspaceYaml.packages or [];
    workspaceGlobs =
      if builtins.isList patterns
      then patterns
      else [];
    negationPatterns = lib.filter (p: lib.hasPrefix "!" p) workspaceGlobs;
    validatedWorkspaceGlob =
      if negationPatterns != []
      then throw "Negation workspace patterns are not supported in jackpkgs auto-discovery yet: ${lib.concatStringsSep ", " negationPatterns}. Use explicit packages option."
      else workspaceGlobs;
    # expandWorkspaceGlob called directly — no jackpkgsLib self-reference needed
    allPackages = lib.flatten (map (expandWorkspaceGlob workspaceRoot) validatedWorkspaceGlob);
    hasPackageJson = p: builtins.pathExists (workspaceRoot + "/${p}/package.json");
  in
    if yamlExists
    then lib.filter hasPackageJson allPackages
    else [];

  # Resolve the package list a check/hook/recipe should run against: an
  # explicit `packages` option wins if set, otherwise fall back to
  # pnpm-workspace.yaml auto-discovery. `checks.nix`, `pre-commit.nix`, and
  # `just.nix` each need this same "explicit-or-discover" decision for
  # tsc/vitest/biome, and previously reimplemented it independently — one
  # copy (`just.nix`) never called `discoverPnpmPackages` at all, so the
  # default (`packages = null`) silently produced an empty package list
  # instead of discovering the workspace. Centralizing here means the three
  # call sites agree by construction (ADR-040).
  resolvePackages = {
    explicit, # list of workspace-relative paths, or null to auto-discover
    workspaceRoot,
    fromYAML,
  }:
    if explicit != null
    then map validateWorkspacePath explicit
    else discoverPnpmPackages {inherit workspaceRoot fromYAML;};
in {
  inherit
    linkHelpers
    validateWorkspacePath
    validatePackageName
    expandWorkspaceGlob
    mkWorkspaceSymlinks
    discoverPnpmPackages
    resolvePackages
    ;

  nodejs = rec {
    # Paths under `projectRoot` that `pnpm install --frozen-lockfile` reads
    # (workspace root only; workspace `package.json` files are added separately).
    pnpmInstallRootNames = [
      "package.json"
      "pnpm-lock.yaml"
      "pnpm-workspace.yaml"
      "pnpm-workspace.yml"
      ".npmrc"
      "pnpmfile.cjs"
      ".pnpmfile.cjs"
      "pnpmfile.js"
      ".pnpmfile.js"
    ];

    # Narrow `projectRoot` to the files that key `pnpmDeps` / `node_modules`, so
    # unrelated repository edits do not rebuild the pinned install trees
    # (jackpkgs#528).
    mkPnpmInstallSource = {
      projectRoot,
      fromYAML,
      extraFileset ? lib.fileset.empty,
    }: let
      pathUnder = rel: projectRoot + "/${rel}";
      exists = rel: builtins.pathExists (pathUnder rel);
      workspacePackages = discoverPnpmPackages {
        workspaceRoot = projectRoot;
        inherit fromYAML;
      };
      readPackageJson = rel: let
        path = pathUnder rel;
      in
        if builtins.pathExists path
        then builtins.fromJSON (builtins.readFile path)
        else {};
      workspaceYamlPath =
        if builtins.pathExists (pathUnder "pnpm-workspace.yaml")
        then pathUnder "pnpm-workspace.yaml"
        else if builtins.pathExists (pathUnder "pnpm-workspace.yml")
        then pathUnder "pnpm-workspace.yml"
        else null;
      workspaceSettings =
        if workspaceYamlPath != null
        then fromYAML workspaceYamlPath
        else {};
      patchPaths = let
        pkgJson = readPackageJson "package.json";
        patched =
          (pkgJson.pnpm or {}).patchedDependencies or {}
          // (workspaceSettings.patchedDependencies or {});
        paths = map validateWorkspacePath (lib.attrValues patched);
      in
        lib.filter exists paths;
      # Directories (relative to `projectRoot`) whose package.json pnpm reads:
      # the root ("") and every workspace package.
      packageDirs = [""] ++ lib.filter (pkg: exists "${pkg}/package.json") workspacePackages;
      manifestPath = dir:
        if dir == ""
        then "package.json"
        else "${dir}/package.json";
      packageJsonRelPaths = map manifestPath packageDirs;
      # A `file:` / `link:` target is relative to the package that declares it,
      # so `file:../backup/sdks/b2` in `deploy/platform/cnpg` is
      # `deploy/platform/backup/sdks/b2` under `projectRoot`. Resolve it to that
      # root-relative path (dropping `.` and empty segments, popping `..`);
      # a target that leaves `projectRoot` is refused, as is an absolute one,
      # because the fileset cannot name it and the build could not read it.
      resolveLocalDep = dir: target: let
        walk = acc: seg:
          if seg == "" || seg == "."
          then acc
          else if seg == ".."
          then
            if acc == []
            then throw "Invalid workspace path '${target}' in ${manifestPath dir}: leaves the workspace root"
            else lib.init acc
          else acc ++ [seg];
        segments = lib.splitString "/" (
          if dir == ""
          then target
          else "${dir}/${target}"
        );
        resolved = lib.concatStringsSep "/" (lib.foldl' walk [] segments);
      in
        if lib.hasPrefix "/" target
        then throw "Invalid workspace path '${target}' in ${manifestPath dir}: absolute paths not allowed"
        else validateWorkspacePath resolved;
      localFileDepPaths = let
        depSections = pkgJson:
          (pkgJson.dependencies or {}) // (pkgJson.devDependencies or {}) // (pkgJson.optionalDependencies or {});
        specToPath = value:
          if builtins.isString value && lib.hasPrefix "file:" value
          then lib.removePrefix "file:" value
          else if builtins.isString value && lib.hasPrefix "link:" value
          then lib.removePrefix "link:" value
          else null;
      in
        lib.flatten (map (
            dir: let
              targets = lib.filter (v: v != null) (map specToPath (lib.attrValues (depSections (readPackageJson (manifestPath dir)))));
            in
              map (resolveLocalDep dir) targets
          )
          packageDirs);
      relativePaths =
        lib.filter exists pnpmInstallRootNames
        ++ packageJsonRelPaths
        ++ patchPaths
        ++ lib.filter exists localFileDepPaths;
      merged = lib.fileset.unions (
        map (rel: lib.fileset.maybeMissing (pathUnder rel)) relativePaths
        ++ [extraFileset]
      );
    in
      lib.fileset.toSource {
        root = projectRoot;
        fileset = merged;
      };

    findNodeModulesBin = pathVar: storePath: ''
      ${pathVar}="${storePath}/node_modules/.bin"
    '';

    # The pnpm version a package.json pins through `packageManager`
    # ("pnpm@X.Y.Z", optionally "-prerelease" and "+sha512.…"), or null when
    # the file or field is absent or names another package manager.  Pure, for
    # eval-time use.
    #
    # A `pnpm@` value that is not a plain semver THROWS rather than returning
    # null: package.json is repository content, the result is interpolated
    # into shell (the pnpm-version-pin check, the devshell hint), and a
    # skipped check would hide the typo.  So the only strings that can leave
    # this function are [0-9A-Za-z.-].
    pnpmPinFromPackageJson = packageJson: let
      pm =
        if builtins.pathExists packageJson
        then (builtins.fromJSON (builtins.readFile packageJson)).packageManager or null
        else null;
      isPnpm = builtins.isString pm && lib.hasPrefix "pnpm@" pm;
      m = builtins.match "pnpm@([0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?)(\\+[0-9A-Za-z.]+)?" pm;
    in
      if !isPnpm
      then null
      else if m == null
      then throw "jackpkgs: package.json packageManager ${builtins.toJSON pm} is not pnpm@<semver>[+<hash>]"
      else builtins.head m;

    # Shell that re-asserts the bin dirs of `packages` at the front of PATH.
    #
    # Interface: run it AFTER node_modules/.bin has been prepended. Every
    # command the given packages provide then resolves to the nix package,
    # even when an npm dependency ships a same-named bin (jackpkgs#430: the
    # npm `pulumi` shim, which curls the CLI, shadowing pulumi-bin). The bin
    # dirs are computed at eval time, so there is no runtime discovery and no
    # dependence on the order shellHooks are concatenated in via inputsFrom.
    # An empty list emits nothing.
    prependNixOwnedBins = packages:
      lib.optionalString (packages != []) ''
        export PATH="${lib.makeBinPath packages}:$PATH"
      '';

    # Shell for the devshell's shellHook: warn when node_modules links in the
    # checkout point at a store path that no longer exists (jackpkgs#450).
    #
    # Checks and hooks link the pinned tree into the checkout.  The tree a
    # hook currently uses is GC-rooted through git-hooks.nix's config link,
    # but links left by an *older* tree are not, so a GC leaves them dangling
    # and tools report a missing package (Pulumi: "the Pulumi SDK has not been
    # installed") instead of the real cause.  Hook runs re-link and heal
    # themselves; ad-hoc tooling (pulumi up, tsx) does not.
    #
    # Looks at the root node_modules entries (scoped too) and at
    # `node_modules` up to three directories deep, which covers
    # packages/<pkg> and deploy/services/<svc>.  Runs in a subshell so the
    # glob options never leak into the user's shell; prints nothing when
    # nothing dangles.
    mkWarnDanglingNodeModules = {
      linkCommand ? true,
    }: ''
      if jackpkgs_dangling="$(
        shopt -s nullglob dotglob
        n=0
        first=""
        for l in node_modules node_modules/* node_modules/@*/* */node_modules */*/node_modules */*/*/node_modules; do
          # Other checkouts nested here (.claude/worktrees/*) are not this one's.
          case "$l" in .claude/* | .worktrees/*) continue ;; esac
          if [ -L "$l" ] && [ ! -e "$l" ]; then
            n=$((n + 1))
            if [ -z "$first" ]; then first="$l"; fi
          fi
        done
        if [ "$n" -gt 0 ]; then printf '%s %s' "$n" "$first"; else exit 1; fi
      )"; then
        echo "jackpkgs: ''${jackpkgs_dangling%% *} node_modules link(s) point at a Nix store path that no longer exists (e.g. ''${jackpkgs_dangling#* })," >&2
        echo "jackpkgs: left by an older pinned tree and garbage-collected. Tools will report missing packages. Either of these repairs it:" >&2
        ${lib.optionalString linkCommand ''echo "jackpkgs:   jackpkgs-node-link      (relink the pinned tree; instant, while pnpm-lock.yaml is unchanged)" >&2''}
        echo "jackpkgs:   jackpkgs-node-install   (a writable install; offline while pnpm-lock.yaml is unchanged)" >&2
      fi
      unset jackpkgs_dangling
    '';

    # `jackpkgs-node-link` exists only with jackpkgs.nodejs.worktreeLinks.enable;
    # this is the notice for a shell that has it.
    warnDanglingNodeModules = mkWarnDanglingNodeModules {};

    # Capture the pnpm-installed node_modules trees from the current directory
    # into "$out" — the output contract from ADR-028: root dependencies at
    # $out/node_modules, package-local trees at $out/<workspace>/node_modules.
    #
    # pnpm materializes workspace packages as relative symlinks (root
    # node_modules/<name>, .pnpm/node_modules/<name>, and per-package
    # <pkg>/node_modules/<name> for workspace: deps).  Only node_modules
    # subtrees are copied, so inside $out those links either dangle or resolve
    # to a skeleton directory holding nothing but a nested node_modules copy.
    # Every consumer re-links workspace packages against a live source tree
    # (mkWorkspaceRuntime / mkWorkspaceSymlinks), so the captured links are
    # stripped rather than shipped broken (ADR-047) — which is also what lets
    # the noBrokenSymlinks fixup check stay enabled as the regression guard.
    #
    # The strip keeps exactly the links that resolve to a real path inside a
    # node_modules subtree of $out (dependency-store links, .bin entries,
    # per-package links into the root .pnpm store) and removes everything
    # else.  `[ ! -e "$link" ]` also catches symlink loops, so readlink -f
    # only ever runs on resolvable links.
    # The copy find prunes at every node_modules it meets: the root tree is
    # skipped outright (already copied above), and each package-local tree is
    # copied whole by cp -a, so descending into any of them would only re-find
    # subtrees the copy already carries.  Pruning also keeps find from walking
    # the (potentially huge) root tree just to discard its paths afterwards.
    captureNodeModules = ''
      mkdir -p "$out"
      cp -a node_modules "$out/"
      find . -path ./node_modules -prune \
        -o -name 'node_modules' -type d -prune -print | while IFS= read -r dir; do
        mkdir -p "$out/$(dirname "$dir")"
        cp -a "$dir" "$out/$dir"
      done

      find "$out" -type l | while IFS= read -r link; do
        if [ ! -e "$link" ]; then
          rm -- "$link"
          continue
        fi
        target=$(readlink -f -- "$link")
        case "$target" in
          "$out"/node_modules/* | "$out"/*/node_modules/*) ;;
          *) rm -- "$link" ;;
        esac
      done
    '';

    findNodeModulesRoot = rootVar: storePath: ''
      ${rootVar}="${storePath}/node_modules"
    '';

    # Workspace dependencies a runtime over `packages` must resolve inside the
    # checkout (ADR-058): for each package (and the root), every `workspace:`
    # dependency it declares.  `linked` is true when that dependency is itself
    # in `packages`, i.e. this runtime links it, so "resolves nowhere" is a
    # defect there and only "resolves outside the checkout" is one elsewhere.
    workspaceDependencyChecks = workspaceRoot: packages: let
      manifest = pkg: let
        path = workspaceRoot + "/${pkg}/package.json";
      in
        if builtins.pathExists path
        then builtins.fromJSON (builtins.readFile path)
        else {};
      # name -> directory, for every package this runtime links.
      linkedDirs = lib.listToAttrs (lib.concatMap (
          pkg: let
            n = (manifest pkg).name or null;
          in
            lib.optional (n != null) (lib.nameValuePair n pkg)
        )
        packages);
      linkedNames = lib.attrNames linkedDirs;
      workspaceDeps = pkg: let
        m = manifest pkg;
        all = (m.dependencies or {}) // (m.devDependencies or {}) // (m.optionalDependencies or {}) // (m.peerDependencies or {});
      in
        lib.attrNames (lib.filterAttrs (_: v: builtins.isString v && lib.hasPrefix "workspace:" v) all);
    in
      lib.concatMapStringsSep "\n" (
        pkg:
          lib.concatMapStringsSep "\n" (dep: ''
            jackpkgs_rc=0
            jackpkgs_assert_resolves ${lib.escapeShellArg pkg} ${lib.escapeShellArg dep} ${lib.optionalString (linkedDirs ? ${dep}) (lib.escapeShellArg linkedDirs.${dep})} || jackpkgs_rc=$?
            if [ "$jackpkgs_rc" -eq 1 ] || { [ "$jackpkgs_rc" -eq 2 ] && ${
              if lib.elem dep linkedNames
              then "true"
              else "false"
            }; }; then
              echo ${lib.escapeShellArg "jackpkgs: workspace package ${dep} (needed by ${pkg}) does not resolve to this checkout's source after linking. Repair: jackpkgs-node-install (a writable install of this checkout)."} >&2
              exit 1
            fi
          '')
          (
            # The root package is not one of the packages a hook runs against,
            # so only the dependencies this runtime links are held to account
            # there; a root dependency outside the list is not this runtime's.
            if pkg == "."
            then lib.filter (d: lib.elem d linkedNames) (workspaceDeps pkg)
            else workspaceDeps pkg
          )
      ) (["."] ++ packages);

    mkWorkspaceRuntime = {
      nodeModules,
      workspaceRoot,
      packages,
    }: ''
      ${linkHelpers}
      nm_store="${nodeModules}"
      nm_root="$nm_store/node_modules"
      if [ ! -d "$nm_root" ]; then
        echo "ERROR: Unable to find node_modules in $nm_store" >&2
        echo "Expected: node_modules/ at the derivation root" >&2
        exit 1
      fi

      jackpkgs_root="$(pwd -P)"
      jackpkgs_keep_store="$nm_store"
      jackpkgs_prune_links node_modules ${lib.concatMapStringsSep " " (pkg: lib.escapeShellArg "${validateWorkspacePath pkg}/node_modules") packages}
      jackpkgs_ensure_dir node_modules
      shopt -s dotglob nullglob
      for entry in "$nm_root"/*/; do
        entry_name="$(basename "$entry")"
        if [[ "$entry_name" == @* ]]; then
          jackpkgs_ensure_dir "node_modules/$entry_name"
          for scoped_pkg in "$entry"*/; do
            jackpkgs_link "''${scoped_pkg%/}" "node_modules/$entry_name/$(basename "$scoped_pkg")"
          done
        else
          jackpkgs_link "''${entry%/}" "node_modules/$entry_name"
        fi
      done
      shopt -u dotglob nullglob

      ${lib.concatMapStringsSep "\n" (rawPkg: let
          pkg = lib.escapeShellArg (validateWorkspacePath rawPkg);
        in ''
          jackpkgs_mkdir_p ${pkg}
          if [ -d "$nm_store"/${pkg}/node_modules ]; then
            jackpkgs_link "$nm_store"/${pkg}/node_modules ${pkg}/node_modules
          elif [ -d "$nm_root"/${pkg}/node_modules ]; then
            jackpkgs_link "$nm_root"/${pkg}/node_modules ${pkg}/node_modules
          fi
        '')
        packages}

      ${mkWorkspaceSymlinks workspaceRoot packages}

      ${workspaceDependencyChecks workspaceRoot packages}

      nm_bin="$nm_store/node_modules/.bin"
      if [ -d "$nm_bin" ]; then
        export PATH="$nm_bin:$PATH"
      fi
    '';

    # Runtime for pre-commit / pre-push hooks (jackpkgs#502).
    #
    # A Nix check always runs against the source its `nodeModules` was built
    # from.  A hook does not: it runs against a live checkout whose
    # pnpm-lock.yaml may have moved on since the devshell evaluated the hook
    # (a pulled dependency bump, a PR that adds a package, a worktree sharing
    # the main checkout's hook config).  This is the single place that decides
    # which dependency tree a hook resolves against, and every state is named:
    #
    #   1. The checkout has its own pnpm install: node_modules is a real
    #      directory and node_modules/.modules.yaml is a regular file.
    #      (mkWorkspaceRuntime links every root entry, so in a tree it built
    #      that file is a symlink into the store; a node_modules that is itself
    #      a symlink is someone else's tree, not this checkout's.)  Use the
    #      install as-is and touch nothing: overwriting it with store links is
    #      what made the next `pnpm install` fail with Permission denied.
    #   2. No own install, and pnpm-lock.yaml hashes to `lockfileHash`, the
    #      lockfile the pinned tree was built from: link the pinned tree.
    #   3. No own install, and the lockfile differs: refuse before any tool
    #      runs, naming the stale environment and the remedy, instead of
    #      letting tsc/vitest report a "missing package" in application code.
    #
    # `lockfileHash` is the sha256 (hex) of the eval-time pnpm-lock.yaml, or
    # null when the workspace has none, which skips state 3's comparison.
    # `sha256sum` is the command that hashes the live lockfile; this lib has no
    # pkgs, so callers pass an absolute coreutils path.
    mkHookRuntime = {
      nodeModules,
      workspaceRoot,
      packages,
      lockfileHash ? null,
      sha256sum ? "sha256sum",
      hookName ? "hook",
    }: ''
      if [ -d node_modules ] && [ ! -L node_modules ] && [ -f node_modules/.modules.yaml ] && [ ! -L node_modules/.modules.yaml ]; then
        if [ -d node_modules/.bin ]; then
          export PATH="$PWD/node_modules/.bin:$PATH"
        fi
      else
        ${lib.optionalString (lockfileHash != null) ''
        if [ -f pnpm-lock.yaml ]; then
          jackpkgs_lock_hash="$(${sha256sum} pnpm-lock.yaml)"
          jackpkgs_lock_hash="''${jackpkgs_lock_hash%% *}"
          if [ "$jackpkgs_lock_hash" != ${lib.escapeShellArg lockfileHash} ]; then
            {
              echo ${lib.escapeShellArg "jackpkgs: ${hookName}: pnpm-lock.yaml changed after this hook's pinned node_modules was built,"}
              echo 'jackpkgs: so it would run against stale dependencies (a missing package here is not a code error).'
              echo 'jackpkgs: Fix it one of two ways:'
              echo 'jackpkgs:   1. a local install, which hooks prefer from then on (run inside the devshell):'
              echo 'jackpkgs:        jackpkgs-node-install'
              echo 'jackpkgs:   2. re-evaluate the devshell (direnv reload) in the checkout that owns the hook config.'
            } >&2
            exit 1
          fi
        fi
      ''}
        ${mkWorkspaceRuntime {inherit nodeModules workspaceRoot packages;}}
      fi
    '';

    # `ci-node-modules-link`: the pinned node_modules tree, linked into a CI
    # checkout in place of `pnpm install` (room-of-requirement/seven#1068).
    #
    # sector7's reusable pulumi.yml runs it when a caller passes
    # `node_modules: nix`; a job then writes symlinks instead of a pnpm store
    # plus node_modules (~0.45 GB per job on a zeus preview runner), and the
    # tree comes from the runner's /nix.  Linking is mkWorkspaceRuntime, the
    # layout every node-based jackpkgs check already runs against.
    #
    # Unlike mkHookRuntime, which has a fallback for each state, CI has
    # exactly one acceptable state, and every other one refuses before
    # anything is written:
    #   - no pnpm-lock.yaml in $PWD (not the workspace root): exit 2;
    #   - pnpm-lock.yaml does not hash to `lockfileHash`, the lockfile the
    #     tree was built from (the checkout is not the evaluated commit): exit 3;
    #   - node_modules already holds a real pnpm install: exit 4.
    # The caller fails the job on a refusal and never falls back to an
    # install, so a stale tree cannot pass a preview silently.
    #
    # `lockfileHash` is the sha256 (hex) of the eval-time pnpm-lock.yaml and is
    # required: a workspace without one has nothing to pin. `sha256sum` is an
    # absolute path, since this lib has no pkgs.
    mkCiNodeModulesLink = {
      nodeModules,
      workspaceRoot,
      packages,
      lockfileHash,
      sha256sum ? "sha256sum",
      # The command's name, which prefixes every message; `jackpkgs-node-link`
      # is the same linker for a developer's checkout (ADR-058).
      name ? "ci-node-modules-link",
      # Extra lines printed after the lockfile refusal: what to do about it.
      # CI has no fallback and passes nothing; the devshell names the repairs.
      onLockMoved ? "",
    }: ''
      if [ ! -f pnpm-lock.yaml ]; then
        echo "${name}: run it from the pnpm workspace root (no pnpm-lock.yaml in $PWD)" >&2
        exit 2
      fi
      # A checkout with an install of its own is left exactly as it is: no
      # links, no pruning, nothing deleted, and (quiet, as the shellHook runs
      # it) not even a lockfile complaint.  "Own install" is any node_modules
      # holding real content (a regular file, or a real directory other than a
      # scope or a tool cache) at the root or in a workspace package, or a link
      # to such a directory inside this checkout; a farm's own directories hold
      # only links.
      ${linkHelpers}
      jackpkgs_root="$(pwd -P)"
      jackpkgs_own=""
      for jackpkgs_nm in node_modules ${lib.concatMapStringsSep " " (pkg: lib.escapeShellArg "${validateWorkspacePath pkg}/node_modules") packages}; do
        if jackpkgs_real_content "$jackpkgs_nm"; then
          jackpkgs_own="$jackpkgs_nm"
          break
        fi
      done
      if [ -n "$jackpkgs_own" ] && [ -n "''${JACKPKGS_NODE_LINK_QUIET:-}" ]; then
        exit 0
      fi
      jackpkgs_lock_hash="$(${sha256sum} pnpm-lock.yaml)"
      jackpkgs_lock_hash="''${jackpkgs_lock_hash%% *}"
      if [ "$jackpkgs_lock_hash" != ${lib.escapeShellArg lockfileHash} ]; then
        echo "${name}: pnpm-lock.yaml ($jackpkgs_lock_hash) is not the lockfile the pinned tree was built from (${lockfileHash}); refusing" >&2
        ${onLockMoved}
        exit 3
      fi
      if [ -n "$jackpkgs_own" ]; then
        echo "${name}: $jackpkgs_own is a real install of this checkout; leaving it exactly as it is" >&2
        exit 4
      fi
      jackpkgs_keep_real=1
      ${mkWorkspaceRuntime {inherit nodeModules workspaceRoot packages;}}
      if [ -z "''${JACKPKGS_NODE_LINK_QUIET:-}" ]; then
        echo "${name}: linked ${nodeModules} into $PWD (${toString (builtins.length packages)} workspace packages)" >&2
      fi
    '';
  };
}
