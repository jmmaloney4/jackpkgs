#!/usr/bin/env bash
# Usage: pkgs/pnpm/update.sh <pnpm-12.x-version>
# Rewrites pkgs/pnpm/12.json. srcHash is computed directly; cargoHash needs one
# build to learn (the fake-hash trick), which on shared hosts must run as a
# Kueue Job, so this script stops and prints the command instead of building.
set -euo pipefail
v="${1:?version, e.g. 12.30.1}"
here="$(cd "$(dirname "$0")" && pwd)"
case "$v" in 12.*) ;; *)
  echo "expected a 12.x version" >&2; exit 1
  ;;
esac
# Same floor as default.nix (which also asserts it): older tags need nixpkgs'
# CVE-2026-145650 patch and webpki bump, which pkgs/pnpm drops.
floor=12.24.0
[ "$(printf '%s\n%s\n' "$floor" "$v" | sort -V | head -n1)" = "$floor" ] || {
  echo "$v is below the verified floor $floor" >&2; exit 1
}
src=$(nix flake prefetch "github:pnpm/pnpm/v$v" --json | jq -r .hash)
jq -n --tab --arg v "$v" --arg s "$src" \
  '{version:$v, srcHash:$s, cargoHash:"sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}' >"$here/12.json"
cat <<MSG
Wrote $here/12.json with a placeholder cargoHash.
Now build packages.<system>.pnpm_12_pinned (as a Kueue Job on shared hosts); the
cargo-vendor FOD fails with "got: sha256-..."; paste that into cargoHash.
Also check the new upstream tag still contains the CVE fix and webpki bumps
(see the header of default.nix), run packages.<system>.fixture-tests-pnpm12-pinned
(not a check, too slow) to learn the new pnpmDepsHashes, update pnpmDepsHashes.pnpm12Pinned in
flake.nix, and bump what mirrors the old version: packageManager in
tests/fixtures/nodejs-pnpm-pin/package.json and pinnedVersion in
tests/nodejs-module.nix.
MSG
