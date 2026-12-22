# pnpm 12.x newer than nixpkgs' `pnpm_12`, pinned in `12.json`.
#
# Interface: `callPackage ./pkgs/pnpm {}` yields nixpkgs' `pnpm_12` rebuilt at
# the version in `12.json`. Callers never touch hashes; to bump, run
# `pkgs/pnpm/update.sh <version>` (see that script for the cargoHash step).
#
# Why `patches = []` / `cargoPatches = []`: nixpkgs carries a CVE-2026-145650
# patch (pnpm commit 6bfdae0f) and a webpki Cargo.lock bump for 12.9.0. Both
# are already in upstream tags >= 12.24.0 (commit is an ancestor of the tag;
# Cargo.lock has rustls-webpki 0.103.17, webpki-root-certs 1.0.12). Re-applying
# would fail. If you pin a version older than the fix, re-add them from nixpkgs.
{
  pnpm_12,
  zstd,
}: let
  pin = builtins.fromJSON (builtins.readFile ./12.json);
in
  (pnpm_12.override {
    inherit (pin) version srcHash cargoHash;
    patches = [];
    cargoPatches = [];
  }).overrideAttrs (old: {
    # Cargo.lock since 12.2x pulls zstd-sys, which probes libzstd through
    # pkg-config; nixpkgs' 12.9.0 expression predates that and omits it.
    buildInputs = (old.buildInputs or []) ++ [zstd];
  })
