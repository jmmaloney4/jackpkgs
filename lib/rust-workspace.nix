# Pure helpers behind modules/flake-parts/rust.nix: "which directories make up
# this cargo workspace" and "which cargo source replacements point at the Nix
# vendor directory". Depends on nothing but `lib`, so it is evaluable
# standalone and tested directly (tests/rust-workspace.nix).
#
# Interface:
#
#   mkWorkspace { root }   (root: path of a directory holding the root Cargo.toml)
#     -> {
#          members      :: [string]  normalized, root-relative member dirs
#          version      :: dir -> string   `package.version`, resolving
#                                          `version.workspace = true`
#          isMember     :: dir -> bool
#          assertMember :: { crate, subdir } -> bool  (assertion; throws when
#                                                      subdir is not a member)
#        }
#
#   cargoSourceConfig { lockFile, vendorDir, mode } -> string
#     The text of a `.cargo/config.toml` that makes bare `cargo` read the same
#     sources the Nix build reads (`mode` = "git" | "all"; see the module).
#
# Only virtual workspaces (no `[package]` in the root manifest) are accepted,
# and `members` may use a trailing `*` segment (`crates/*`). Anything else is
# refused with a message, never guessed at: a workspace this helper
# misunderstood would build the wrong source set and still look healthy.
{lib}: let
  normalize = dir: lib.removeSuffix "/" (lib.removePrefix "./" dir);

  mkWorkspace = {root}: let
    manifestOf = dir: builtins.fromTOML (builtins.readFile (root + "/${dir}/Cargo.toml"));
    hasManifest = dir: builtins.pathExists (root + "/${dir}/Cargo.toml");

    rootManifest = builtins.fromTOML (builtins.readFile (root + "/Cargo.toml"));

    workspaceTable =
      if rootManifest ? workspace
      then rootManifest.workspace
      else throw "jackpkgs.rust: ${toString root}/Cargo.toml has no [workspace] table; a single crate is a workspace of one only when it declares `[workspace]`.";

    _virtual =
      if rootManifest ? package
      then throw "jackpkgs.rust: ${toString root}/Cargo.toml declares both [package] and [workspace]. Only virtual workspaces are supported (the root crate would make the whole checkout its source directory); move the root crate under crates/."
      else true;

    # `crates/*` -> every subdirectory of crates/ that holds a Cargo.toml.
    # Cargo's other glob forms (`**`, `?`, `[..]`, `*` mid-path) are refused.
    expand = rawPattern: let
      pattern = normalize rawPattern;
      segments = lib.splitString "/" pattern;
      lastSegment = lib.last segments;
      prefix = lib.concatStringsSep "/" (lib.init segments);
      isGlob = lib.any (c: lib.hasInfix c pattern) ["*" "?" "["];
    in
      if !isGlob
      then [pattern]
      else if lastSegment == "*" && !(lib.any (c: lib.hasInfix c prefix) ["*" "?" "["])
      then let
        parent =
          if prefix == ""
          then root
          else root + "/${prefix}";
        entries = builtins.readDir parent;
        dirs = lib.filter (name: entries.${name} == "directory") (builtins.attrNames entries);
        join = name:
          if prefix == ""
          then name
          else "${prefix}/${name}";
      in
        lib.filter hasManifest (map join dirs)
      else throw "jackpkgs.rust: workspace member pattern `${rawPattern}` is not supported; use literal paths or a trailing `/*` segment.";

    excluded = map normalize (workspaceTable.exclude or []);

    members = lib.unique (
      lib.filter (dir: !(lib.elem dir excluded))
      (lib.concatMap expand (workspaceTable.members or []))
    );

    # A literal member without a manifest fails at eval time, here, instead of
    # later as a cargo error from inside a build sandbox.
    checkedMembers =
      lib.seq _virtual
      (map (
          dir:
            if hasManifest dir
            then dir
            else throw "jackpkgs.rust: workspace member `${dir}` has no Cargo.toml under ${toString root}."
        )
        members);
  in rec {
    members = checkedMembers;

    version = dir: let
      v = (manifestOf dir).package.version or null;
    in
      if builtins.isString v
      then v
      else if builtins.isAttrs v && (v.workspace or false)
      then workspaceTable.package.version or (throw "jackpkgs.rust: ${dir} sets `version.workspace = true` but the root manifest has no [workspace.package] version.")
      else throw "jackpkgs.rust: ${dir}/Cargo.toml has no package.version.";

    isMember = dir: lib.elem (normalize dir) checkedMembers;

    # `assert w.assertMember {...}; value` refuses a crate whose `subdir` is
    # not a workspace member. `cargo build` in a subdirectory that is not a
    # member builds a different (or no) workspace, so it is caught at eval.
    assertMember = {
      crate,
      subdir,
    }:
      lib.assertMsg (isMember subdir)
      "jackpkgs.rust.crates.${crate}: subdir `${subdir}` is not a member of the workspace in ${toString root}. Members: ${lib.concatStringsSep ", " checkedMembers}";
  };

  # `git+https://host/org/repo?rev=<sha>#<sha>` -> { url, kind, ref }.
  parseGitSource = id: let
    m = builtins.match "git\\+([^?#]+)(\\?(rev|tag|branch)=([^#]+))?(#.*)?" id;
  in
    if m == null
    then throw "jackpkgs.rust: cannot parse git source `${id}` from Cargo.lock."
    else {
      url = builtins.elemAt m 0;
      kind = builtins.elemAt m 2;
      ref = builtins.elemAt m 3;
    };

  # Exactly the `[source.*]` tables cargo needs to read `vendorDir` instead of
  # the network. Cargo ignores a table whose `git`/`rev` does not match a
  # source in the lock, silently, so the tables are derived from the lock
  # rather than written by hand.
  cargoSourceConfig = {
    lockFile,
    vendorDir,
    mode,
  }: let
    packages = (builtins.fromTOML (builtins.readFile lockFile)).package or [];
    sources = lib.filter (s: s != null) (map (p: p.source or null) packages);
    gitIds = lib.unique (lib.filter (s: lib.hasPrefix "git+" s) sources);
    # The `#<sha>` suffix is the resolved commit, not part of the source key.
    sourceKey = id: builtins.head (lib.splitString "#" id);
    gitTable = id: let
      p = parseGitSource id;
    in
      lib.concatStringsSep "\n" (
        ["[source.\"${sourceKey id}\"]" "git = \"${p.url}\""]
        ++ lib.optional (p.kind != null) "${p.kind} = \"${p.ref}\""
        ++ ["replace-with = \"jackpkgs-vendored\"" ""]
      );
    cratesIo = lib.optionalString (mode == "all") ''
      [source.crates-io]
      replace-with = "jackpkgs-vendored"

    '';
  in
    assert lib.assertMsg (lib.elem mode ["git" "all"]) "cargoSourceConfig: mode must be \"git\" or \"all\", got `${mode}`";
      cratesIo
      + lib.concatMapStringsSep "\n" gitTable gitIds
      + lib.optionalString (mode == "all" || gitIds != []) ''

        [source.jackpkgs-vendored]
        directory = "${vendorDir}"
      '';
in {
  inherit mkWorkspace cargoSourceConfig parseGitSource;
}
