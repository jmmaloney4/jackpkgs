## Why

jackpkgs#374 asks for `checks.rust.*` options that behave like `checks.python.*`. The motivating gap is real: validating the Rust-only zeus#2172 found no flake check covering the changed slice, so a PR can break `cargo build` and pass `nix flake check` (#374's words; it cites zeus#2200, which is now the "burn down the clippy-debt list" issue).

What `modules/flake-parts/rust.nix` (ADR-053) does today:

- Clippy is gated by `checks.rust-clippy`.
- Formatting is already gated, by `checks.treefmt`. treefmt-nix adds it by default, and jackpkgs `fmt.nix` enables `programs.rustfmt`. The catch is that treefmt passes one global `--edition` (default `"2024"`) and never reads a crate manifest.
- Tests are not gated. They run only inside per-crate `buildRustPackage` derivations, which are packages, so `nix flake check` runs none.
- The clippy options live under `jackpkgs.rust.clippy.*`, while the python checks live under `jackpkgs.checks.python.*`.
- Toolchain and workspace `rust-version` can disagree with no guard; zeus#922 needed `--ignore-rust-version` with fenix stable.
- There is no build-cost guidance, although each check compiles the dependency tree.

## What Changes

Numbered decisions D1 to D8 are in `design.md`.

- **Options home (D4).** `rust.nix` declares `jackpkgs.checks.rust.{enable,noiseNames,clippy.{enable,denyWarnings,extraArgs},test.{enable,extraArgs}}` and per-system `{buildInputs,nativeBuildInputs,env}`. `checks.nix` is untouched, and the Rust checks are not gated by `jackpkgs.checks.enable`, because `flakeModules.rust` is self-contained. `jackpkgs.rust.clippy.{enable,denyWarnings,noiseNames}` move behind a `lib.mkAliasOptionModule` per leaf, because seven sets `jackpkgs.rust.clippy.enable = false` today (`nix/rust.nix:16`); flake-parts has no `warnings` sink, so the alias is silent and a follow-up deletes it once seven migrates.
- **New `rust-test` check, default off (D4, D7).** One `cargo test --workspace` derivation, with `test.extraArgs` appended last so libtest arguments are written with `--`.
- **Shared `noiseNames` source cut (D6).** Clippy and test both use the 053 positive-allowlist source; editing a member `CHANGELOG.md` does not re-key either.
- **Per-member `rust-version` guard (D5).** Each member's `rust-version` is resolved, honouring `rust-version.workspace = true`, and evaluation refuses when the maximum exceeds the toolchain rustc. The checks never pass `--ignore-rust-version`.
- **Enablement assertion (D5).** `checks.rust.enable` without `jackpkgs.rust.enable` is refused, and the lock check is also reached through the `checks` attrset.
- **One command per check (D3).** Clippy and test each run one cargo command over `--workspace` with `extraArgs` appended. Check names are fixed: `rust-clippy`, `rust-test`.
- **README (D2, D7).** A Rust checks section with option examples, cost guidance (clippy plus test compile the dependency tree twice), and the treefmt edition note for mixed-edition workspaces.

Explicitly NOT in this change:

- **`rust-fmt` (D2).** `checks.treefmt` already gates it; issue #374's `checks.rust.fmt` line is answered "defer to treefmt".
- **`invocations` (D3).** Designed in the stacked change `rust-units` (families and lanes), which keeps the same check names; this change implements only the single `--workspace` command.
- **A deps-only artifact layer (D1).** Fog until a consumer measures a need.

## Capabilities

### New Capabilities

- `rust-checks`: what `nix flake check` does for a workspace that enables `jackpkgs.rust`: the clippy and test gates, `rust-version` agreement with the toolchain, source re-keying, and refusal of illegal configurations.

### Modified Capabilities

None. ADR-053 gets a one-line cross-link, and a new ADR-058 is written at accept time. It supersedes only the checks part of ADR-053's clippy paragraph and records D1 to D8.

## Impact

- Module: `modules/flake-parts/rust.nix` only (`checks.nix` is untouched).
- Library and tests: `lib/rust-workspace.nix`, `tests/rust-workspace.nix`, `tests/rust-module.nix`, `tests/rust-fixture.nix`, and `tests/fixtures/rust/workspace` (failing-clippy and failing-test variants).
- Docs: `README.md`; ADR-058 (new, accepted on merge) with a cross-link line in `docs/internal/designs/053-rust-flake-module.md`.
- Consumers: seven consumes `jackpkgs.rust` today (`nix/rust.nix:12-23`, `clippy.enable = false`, its own hand-written `checks.rust-clippy` because its build.rs needs protoc and `SQLX_OFFLINE`), so it is the first adopter of the per-system inputs and `env` and the one that must migrate off `jackpkgs.rust.clippy.*`. Zeus does not use `jackpkgs.rust` (own `nix/lib/fenix-rust-platform.nix`, crane and the ADR-359 seed system; ADR-053 lists its migration as not done). Garden does not either (crane, `nix/ergon-rs.nix`).
- CI cost: jackpkgs `nix` CI runs on the `["self-hosted","heavy"]` runners; the fixture stays small and `test.enable` defaults to false.

`design.md` holds both designs (per-check derivations versus one derivation sharing a target directory), the decisions D1 to D8, the invalid-configuration tiers, and the fog items.
