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
  lib,
  pnpm_12,
  zstd,
}: let
  pin = builtins.fromJSON (builtins.readFile ./12.json);
  # Lowest version verified to contain both fixes above. Below it the dropped
  # nixpkgs patches would be needed, so the state is unbuildable, not warned.
  floor = "12.24.0";
in
  assert lib.assertMsg (lib.versionAtLeast pin.version floor)
  "pkgs/pnpm/12.json pins pnpm ${pin.version}, below ${floor}: nixpkgs' CVE-2026-145650 and webpki patches are dropped here and are not in that tag. Re-add them from nixpkgs' pnpm/default.nix before lowering the floor.";
    (pnpm_12.override {
      inherit (pin) version srcHash cargoHash;
      patches = [];
      cargoPatches = [];
    }).overrideAttrs (old: {
      # Cargo.lock since 12.2x pulls zstd-sys, which probes libzstd through
      # pkg-config; nixpkgs' 12.9.0 expression predates that and omits it.
      buildInputs = (old.buildInputs or []) ++ [zstd];
    })
