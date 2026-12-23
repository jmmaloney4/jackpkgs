#!/usr/bin/env bash
# Structural check of an `openspec/` directory, run inside a Nix sandbox.
#
# Usage: openspec-check [--preset <repo-url> <rev> <src-dir>]... <root>
#
#   <root>      directory that holds `openspec/`
#   --preset    a preset collection the project may link from config.yaml:
#               the exact URL string config.yaml uses, the commit <src-dir> is
#               a checkout of, and the checkout. The check puts it where the
#               CLI looks, so validation never goes online.
#
# Checks format only. A pass says nothing about whether a requirement is right
# or whether the code conforms to it.
#
# Exit 0 means every check held. Every refusal prints one line starting
# `openspec-check:` that names the cause. The refusals, in the order they are
# applied to the project:
#   1. config.yaml does not set `schema: spec-driven` (the CLI accepts an
#      unknown schema name, so this is asserted here);
#   2. config.yaml links a preset collection by `path` (not reproducible) or
#      without `repo` and `sha`;
#   3. config.yaml links a collection that no `--preset` provides;
#   4. config.yaml's `sha` differs from the provided `<rev>` (the CLI trusts
#      the cache directory name, not its content, so it would validate against
#      the wrong rules);
#   5. a presets link exists and the CLI is older than 2.4.0 (2.2.0 and 2.3.0
#      ignore `presets:` silently);
#   6. `openspec validate --all --strict` or `validate --archived` fails.
# Then negative controls: each broken fixture built here must be refused, or a
# pass above could mean the validator looked at nothing.
set -euo pipefail
# Without this, `set -e` is dropped inside command substitutions, so a half-built
# `$(fixture ...)` would return 0 and a negative control could be refused (or
# pass) for the wrong reason.
shopt -s inherit_errexit

die() {
  echo "openspec-check: $*" >&2
  exit 1
}

seed_url=()
seed_rev=()
seed_src=()
while [ $# -gt 0 ]; do
  case $1 in
  --preset)
    [ $# -ge 4 ] || die "--preset needs <repo-url> <rev> <src-dir>"
    seed_url+=("$2")
    seed_rev+=("$3")
    seed_src+=("$4")
    shift 4
    ;;
  -*) die "unknown option: $1" ;;
  *) break ;;
  esac
done
[ $# -eq 1 ] || die "usage: openspec-check [--preset <repo-url> <rev> <src-dir>]... <root>"
root=$1

# Hermetic: nothing about the machine (a populated preset cache, a config
# file, telemetry) may decide the outcome.
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home"
export XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config"
export XDG_CACHE_HOME="$work/cache"
export OPENSPEC_TELEMETRY=0
mkdir -p "$HOME" "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"

# Directory name the CLI caches a preset collection under, relative to
# $XDG_DATA_HOME/openspec/presets/. Mirrors presetCollectionDir() in
# OpenSpec src/core/presets/download.ts (2.4.2): the last path segment of the
# URL without `.git`, then the first 12 hex digits of sha256 of the URL exactly
# as written in config.yaml. A URL this cannot mirror exactly is refused, never
# approximated: a wrong directory name reads as "collection missing" at best.
collection_dirname() { # <repo-url>
  local url=$1 path name hash
  case $url in
  *[[:space:]]*) die "preset repo URL contains whitespace: '$url'" ;;
  esac
  [[ $url =~ ^[A-Za-z][A-Za-z0-9+.-]*://[^/]+/(.+)$ ]] ||
    die "preset repo URL must look like scheme://host/path (scp-style URLs are not supported by this check): '$url'"
  path=${BASH_REMATCH[1]}
  path=$(printf '%s' "$path" | sed -E 's/\.[gG][iI][tT]\/?$//; s/\/+$//')
  name=${path##*/}
  [[ $name =~ ^[A-Za-z0-9_.-]+$ ]] && [ "$name" != . ] && [ "$name" != .. ] ||
    die "cannot derive the CLI's cache directory name from '$url' (last path segment must be [A-Za-z0-9_.-]+)"
  name=${name:0:40}
  hash=$(printf '%s' "$url" | sha256sum | cut -c1-12)
  printf '%s-%s' "$name" "$hash"
}

# Seeds the CLI's preset cache with one provided collection.
seed_collection() { # <index>
  local i=$1 d
  d="$XDG_DATA_HOME/openspec/presets/$(collection_dirname "${seed_url[$i]}")"
  mkdir -p "$d" || die "cannot create $d"
  ln -sfn "${seed_src[$i]}" "$d/${seed_rev[$i]}" || die "cannot seed the preset cache at $d"
}

# The presets links of a project as US-separated `repo sha path` lines.
preset_links() { # <config.yaml>
  yq -o=json '.presets // []' "$1" |
    jq -r 'if type != "array" then error("presets must be a list") else .[] | [(.repo // ""), (.sha // ""), (.path // "")] | map(tostring) | join("\u001f") end'
}

# Refuses (exit 1) unless `<project>/openspec` passes every check. Run it in
# a subshell: it exits on refusal.
check_project() { # <project root>
  local proj=$1 config out l links=() repo sha path i found have
  config=$proj/openspec/config.yaml
  [ -f "$config" ] || die "$config does not exist"

  [ "$(yq '.schema // ""' "$config")" = spec-driven ] ||
    die "openspec/config.yaml must set 'schema: spec-driven'"

  out=$(preset_links "$config") ||
    die "openspec/config.yaml: cannot read 'presets' (it must be a list of {repo, sha, use})"
  [ -z "$out" ] || mapfile -t links <<<"$out"
  for l in "${links[@]}"; do
    IFS=$'\037' read -r repo sha path <<<"$l"
    [ -z "$path" ] ||
      die "openspec/config.yaml links a preset collection by path ($path); a path is not reproducible in the sandbox, link it by repo and sha"
    { [ -n "$repo" ] && [ -n "$sha" ]; } ||
      die "openspec/config.yaml has a presets entry without both 'repo' and 'sha'"
    found=-1
    for i in "${!seed_url[@]}"; do
      [ "${seed_url[$i]}" = "$repo" ] && found=$i
    done
    [ "$found" -ge 0 ] ||
      die "openspec/config.yaml links the preset collection $repo, but no source was provided for that URL (the spelling must match config.yaml exactly). Provide it as jackpkgs.openspec.presets.\"$repo\" = {src = ...; rev = \"$sha\";};"
    [ "$sha" = "${seed_rev[$found]}" ] ||
      die "openspec/config.yaml pins $repo at $sha, but the provided source is at ${seed_rev[$found]}. The CLI trusts the cache directory name and not its content, so a mismatch would validate against the wrong rules. Move one of them (openspec preset update; bump the flake input) so they name the same commit"
  done

  if [ ${#links[@]} -gt 0 ]; then
    have=$(openspec --version) || die "cannot run 'openspec --version'"
    # GNU sort -V orders a digit-leading string before any other, so a prefixed
    # `v2.3.0` would pass the floor below. Refuse what is not a bare version.
    [[ $have =~ ^[0-9]+(\.[0-9]+)*([-+.][0-9A-Za-z.+-]*)?$ ]] ||
      die "cannot read a bare version from 'openspec --version' (got '$have'); need >= 2.4.0 when presets are linked"
    # sort -C succeeds iff the two lines are already in ascending version order.
    printf '2.4.0\n%s\n' "$have" | sort -V -C ||
      die "openspec $have ignores 'presets:' in config.yaml silently; need >= 2.4.0"
    for l in "${links[@]}"; do
      IFS=$'\037' read -r repo sha path <<<"$l"
      for i in "${!seed_url[@]}"; do
        [ "${seed_url[$i]}" != "$repo" ] || seed_collection "$i"
      done
    done
  fi

  (
    cd "$proj"
    # --archived refuses an archived change that still has unchecked tasks.
    openspec validate --all --strict --no-interactive &&
      openspec validate --archived --no-interactive
  ) || die "openspec validate refused $proj"
}

(check_project "$root")

# ---------------------------------------------------------------------------
# Negative controls
# ---------------------------------------------------------------------------
tmp=$work/fixtures
mkdir -p "$tmp"

fixture() { # <name> <requirement-line> <tasks-line> <dir-under-changes> [config-extra]
  local d="$tmp/$1"
  mkdir -p "$d/openspec/changes/$4/specs/fixture"
  printf 'schema: spec-driven\n%s' "${5:-}" >"$d/openspec/config.yaml"
  printf '## Purpose\n\nA fixture that exists to be validated by the check.\n\n## ADDED Requirements\n\n### Requirement: Fixture\n\n%s\n\n#### Scenario: It runs\n\n- **WHEN** it runs\n- **THEN** it has run\n' "$2" \
    >"$d/openspec/changes/$4/specs/fixture/spec.md"
  printf '# Tasks\n\n%s\n' "$3" >"$d/openspec/changes/$4/tasks.md"
  echo "$d"
}

good='The fixture SHALL run.'
ok=$(fixture ok "$good" '- [x] 1.1 done' fixture)
(check_project "$ok")
ok_archived=$(fixture ok-archived "$good" '- [x] 1.1 done' archive/2026-01-01-fixture)
(check_project "$ok_archived")

# A collection that exists only for the controls below, linked at a commit the
# check makes up. Its URL is not one a consumer would provide.
ctl_url=https://example.invalid/openspec-check/control-presets.git
ctl_sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
ctl_other=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
mkdir -p "$tmp/control-collection/presets"
printf 'schema: spec-driven\ncontext: |\n  A collection that exists to be linked by the check.\n' \
  >"$tmp/control-collection/presets/control.yaml"
link() { # <sha>
  printf 'presets:\n  - repo: %s\n    sha: %s\n    use: [control]\n' "$ctl_url" "$1"
}

refused() { # <why> <dir> [<stderr substring that names the refusal>]
  # An unbuilt fixture also fails `check_project`, which must not count as a
  # refusal.
  [ -f "$2/openspec/config.yaml" ] ||
    die "negative control fixture was not built: $1"
  local rc=0 err
  err=$(
    (check_project "$2") 2>&1 >/dev/null
  ) || rc=$?
  [ "$rc" -ne 0 ] || die "negative control passed, expected refusal: $1"
  # A refusal for some other reason does not prove this one is checked.
  [ -z "${3:-}" ] || [[ $err == *"$3"* ]] ||
    die "negative control refused for the wrong reason: $1 (wanted '$3', got: $err)"
}

# Assigned first so that a failing `fixture` stops the script.
no_shall=$(fixture no-shall 'The fixture runs.' '- [x] 1.1 done' fixture)
refused "requirement without SHALL or MUST" "$no_shall"
unfinished=$(fixture unfinished "$good" '- [ ] 1.1 not done' archive/2026-01-01-fixture)
refused "archived change with an unchecked task" "$unfinished"

unprovided=$(fixture unprovided "$good" '- [x] 1.1 done' fixture "$(link "$ctl_sha")")
refused "preset link with no provided source" "$unprovided" "no source was provided for that URL"

# From here the control collection is provided, so the link resolves and only
# the sha decides: the pair proves the sha comparison is what refuses.
seed_url+=("$ctl_url")
seed_rev+=("$ctl_sha")
seed_src+=("$tmp/control-collection")
linked=$(fixture linked "$good" '- [x] 1.1 done' fixture "$(link "$ctl_sha")")
(check_project "$linked")
mismatch=$(fixture sha-mismatch "$good" '- [x] 1.1 done' fixture "$(link "$ctl_other")")
refused "preset sha differs from the provided revision" "$mismatch" "pins $ctl_url at $ctl_other"
