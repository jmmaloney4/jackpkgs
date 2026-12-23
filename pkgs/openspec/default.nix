{
  lib,
  openspec,
  fetchPnpmDeps,
  src,
  version,
}:
# OpenSpec at the latest upstream release, as an override of nixpkgs' `openspec`.
#
# nixpkgs lags upstream (2.3.0 at the pinned rev; upstream is tracked by
# nvfetcher). Overriding rather than rewriting keeps nixpkgs' build logic
# (pnpm config hook, `pnpm run build`, install layout, shell completions,
# `meta`, `mainProgram = "openspec"`). `src` and `version` come from nvfetcher;
# `pnpmDeps` is a fixed-output derivation and must be recomputed with every
# bump: set `pnpmDepsHash = lib.fakeHash`, build, copy the hash from the error.
# Delete this package when nixpkgs ships >= the nvfetcher version.
let
  version' = lib.removePrefix "v" version;
  pnpmDepsHash = "sha256-bCwlK8iB0dJxugnc4DQWBmWtet9RjSvXtfzBDuCfYMw=";
in
  openspec.overrideAttrs (old: {
    version = version';
    inherit src;
    pnpmDeps = fetchPnpmDeps {
      inherit (old) pname;
      version = version';
      inherit src;
      inherit (old.pnpmDeps) pnpm fetcherVersion;
      hash = pnpmDepsHash;
    };
  })
