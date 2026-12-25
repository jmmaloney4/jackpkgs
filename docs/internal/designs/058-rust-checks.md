# ADR-058: `jackpkgs.checks.rust` — clippy and test gates, one derivation per check

## Status

Accepted (2026-12-23, on merge). Supersedes only the checks part of
[ADR-053](053-rust-flake-module.md)'s clippy paragraph. Behaviour is specified
in `openspec/specs/rust-checks/spec.md`; this record carries the reasons.
Issue: jackpkgs#374.

## Context

`jackpkgs.rust` (ADR-053) gated clippy and nothing else. `nix flake check` ran
no test (tests ran only inside the per-crate `buildRustPackage` packages), the
clippy options sat under `jackpkgs.rust.clippy.*` away from the python checks
(`jackpkgs.checks.python.*`), and a toolchain older than a member's
`rust-version` was not noticed until cargo refused inside a build (zeus#922 needed
`--ignore-rust-version`). Formatting was already gated, by `checks.treefmt`.

## Two designs

**A (chosen): per-check derivations.** `rust-clippy` and `rust-test` are
separate `mkDerivation`s over the shared source cut, the one vendored tree
(`packages.cargo-vendor-dir`) and the one typed toolchain. Buys parallelism, a
cache key per check (a test-only change never re-runs clippy), failure
attribution by output name, and nothing new to keep in sync. Costs: host-side
proc-macros and build scripts compile once per derivation.

**B: one derivation** running clippy then test over one shared `target/`. Buys
one compile of the host-side units both modes build in full. Costs: any edit
re-keys everything, no parallelism, no per-check attribution, and a consumer
cannot enable test without re-running clippy.

A was chosen on structure, not measurement. The sharing B relies on (build
scripts and proc-macros between check mode and test) is unmeasured; the choice
is reversible because the checks are plain derivations over `cargoDeps`.

## Decision

- **D1: Design A.** A deps-only artifact layer (crane style) is fog; trigger: a
  consumer measures check wall time or cache misses that justify it. It slots
  underneath the check builder with no option change.
- **D2: no `rust-fmt`.** `checks.treefmt` already gates rustfmt for every
  consumer. The module owns no fmt check and sets no `treefmt` option. The real
  defect is that treefmt passes one global `--edition` (default `"2024"`) and
  never reads a manifest; the README documents the remedy (set
  `treefmt.programs.rustfmt.edition`, or exclude mixed-edition subtrees).
- **D3: no `invocations` option.** Each of clippy and test is one cargo command
  over `--workspace` with `extraArgs`. Names are fixed (`rust-clippy`,
  `rust-test`), so no package list means no empty, unknown or unlisted package
  and no count-dependent naming. Feature families and lanes are designed in the
  stacked change `rust-units`; the single command is its implicit `workspace`
  family and the check names do not change.
- **D4: options** `jackpkgs.checks.rust.{enable, noiseNames,
  clippy.{enable,denyWarnings,extraArgs}, test.{enable,extraArgs}}` plus
  per-system `{buildInputs,nativeBuildInputs,env}`, declared in `rust.nix`.
  `enable` defaults to `jackpkgs.rust.enable`; it is not gated by
  `jackpkgs.checks.enable` because `flakeModules.rust` is self-contained
  (deviation from python). `test.enable` defaults to **false** (python's pytest
  is true): default-on would make every consumer's `nix flake check` compile and
  run its tests from scratch on upgrade, and tests needing the network or a
  service fail in the Linux sandbox. `clippy.extraArgs` goes before the
  `-- -D warnings` tail; `test.extraArgs` is last, so harness arguments need an
  explicit `--`. The old `jackpkgs.rust.clippy.{enable,denyWarnings,noiseNames}`
  stay as `lib.mkAliasOptionModule` aliases because seven sets
  `jackpkgs.rust.clippy.enable = false` (`nix/rust.nix:16`). flake-parts has no
  `warnings` sink, so the alias is silent: a tolerated state with an exit
  (migrate seven, delete the alias).
- **D5: invalid configurations**, by tier (1 unspellable, 2 refused at one
  chokepoint, 3 fails loudly at runtime, 4 documented):
  - `checks.rust.enable` without `jackpkgs.rust.enable`: tier 2, a refusal
    attached to the perSystem `checks` attrset (forced by `nix flake check` and
    `show`). Not tier 1: a flake-parts option cannot depend on another's value.
  - A member `rust-version` above the toolchain's rustc: tier 2, same attrset.
    Each member's version is resolved, honouring `rust-version.workspace = true`;
    the message names the member, both versions and `jackpkgs.rust.toolchain`.
    The checks never pass `--ignore-rust-version`.
  - A dependency whose `rust-version` exceeds rustc, a bad feature or package in
    `extraArgs`, a build script needing a system library: tier 3 (cargo fails).
    Network or redis tests: tier 4 plus `test.extraArgs`. Edition mismatch
    between treefmt and the manifests: tier 4.
  - A missing `Cargo.lock`: tier 2, 053's lock assertion, now also reached
    through `checks`.
- **D6: one source cut.** Both checks use 053's positive allowlist (root
  `Cargo.toml` and `Cargo.lock`, member directories minus `noiseNames` files,
  `extraSourceDirs`, and the directories leading to them), so editing a member
  `CHANGELOG.md` re-keys neither.
- **D7: cost guidance** lives in the README and option descriptions: clippy
  plus test compile the dependency tree twice (check mode and codegen). Cargo
  runs `--offline` against the vendored tree, so it never fetches; the module
  does not promise network isolation (the darwin sandbox defaults to off).
- **D8: records.** This ADR; one cross-link line in ADR-053.

## Measured while implementing (2026-12-23)

- **`lib.getVersion` on a fenix rustc is a date.** The derivations are named
  `rustc-stable-2026-11-27` and `.version` is `"2026-11-27"`, which sorts above
  every real `rust-version`; a guard written as designed would have passed
  silently on every toolchain. The fenix manifest has no version field either,
  but its download URLs do (`rustc-1.100.1-<triple>.tar.gz`). So
  `jackpkgs.rust.toolchain.rustcVersion` (per-system, `nullOr str`) defaults to
  the version read from those URLs when `rustc` is fenix stable, to the package's
  own version when that is a plain `X.Y.Z`, and to null otherwise. Null skips
  the eval guard (tier 3: cargo still refuses a member newer than the compiler,
  because `--ignore-rust-version` is never passed). A custom toolchain should set
  it alongside `rustc`.
- **Clippy derivation unchanged.** For a consumer that only enables
  `jackpkgs.rust`, `rust-clippy` on the fixture workspace has the same
  `drvPath` before and after this change.
- **Not measured:** Design A against B wall time and the proc-macro/build-script
  sharing in B; no zeus measurement was run. The decision rests on structure
  (D1) and stays reversible.

## Fog

Written down, not built, not even as a seam: the deps-only layer (D1);
`invocations` (built by `rust-units`); nextest (`extraArgs` cannot swap the
program; trigger: a second consumer wants it); automatic treefmt edition
(trigger: a mixed-edition consumer adopts `jackpkgs.rust` without sharding
treefmt); doc tests; `cargo deny` / `cargo audit` (trigger: a consumer asks for
gating in `nix flake check`).

## Consequences

- A consumer opts in with `jackpkgs.rust.enable = true` (clippy as before) and
  adds `jackpkgs.checks.rust.test.enable = true` for the test gate.
- A flake that does not enable `jackpkgs.rust` sees no change.
- seven must move `clippy.enable` to `jackpkgs.checks.rust.clippy.enable`
  before the alias is deleted, and can drop its hand-written `checks.rust-clippy`
  using the per-system inputs and `env`.
