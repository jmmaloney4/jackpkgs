#!/usr/bin/env bash
# Usage: pkgs/pnpm/update.sh <pnpm-12.x-version>
# Rewrites pkgs/pnpm/12.json. srcHash is computed directly; cargoHash needs one
# build to learn (the fake-hash trick), which on shared hosts must run as a
# Kueue Job, so this script stops and prints the command instead of building.
set -euo pipefail
v="${1:?version, e.g. 12.30.1}"
here="$(cd "$(dirname "$0")" && pwd)"
case "$v" in 12.*) ;; *) echo "expected a 12.x version" >&2; exit 1 ;; esac
src=$(nix flake prefetch "github:pnpm/pnpm/v$v" --json | jq -r .hash)
jq -n --arg v "$v" --arg s "$src" \
  '{version:$v, srcHash:$s, cargoHash:"sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}' >"$here/12.json"
cat <<MSG
Wrote $here/12.json with a placeholder cargoHash.
Now build packages.<system>.pnpm_12_pinned (as a Kueue Job on shared hosts); the
cargo-vendor FOD fails with "got: sha256-..."; paste that into cargoHash.
Also check the new upstream tag still contains the CVE fix and webpki bumps
(see the header of default.nix) and update pnpmDepsHashes in flake.nix.
MSG
