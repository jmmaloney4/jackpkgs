## Two designs

**Baseline (ADR 053, `docs/internal/designs/053-rust-flake-module.md`,
Proposed).** One vendored tree (`rustPlatform.importCargoLock`,
`packages.cargo-vendor-dir`) shared by the crate packages, `checks.rust-clippy`
and the devshell, and one typed toolchain (`jackpkgs.rust.toolchain.*`, fenix
stable by default). It has no test check and no toolchain guard, and clippy's
options sit under `jackpkgs.rust.*`, away from every other check. Tests run only
inside per-crate `buildRustPackage` derivations (packages), so
`nix flake check` runs none. That is the gap #374 reports: validating zeus#2172 found no
flake check covering the changed Rust slice.

**Design A (chosen, D1): per-check derivations** over the shared vendor tree and
the one typed toolchain. `rust-clippy` and `rust-test` are separate
`mkDerivation`s over `cargoDeps`, with options under `jackpkgs.checks.rust.*`
beside `jackpkgs.checks.python.*`.

- Buys: parallelism between checks; separate cache keys (a test-only change
  never re-runs clippy); failure attribution by output name; nothing new to
  keep in sync (same vendor tree, same toolchain).
- Costs: host-side proc-macros and build scripts compile once per derivation.

**Design B: one derivation** running clippy then test over one shared `target/`.

- Buys: one build of the host-side proc-macros and build scripts that both modes
  compile fully, shared between clippy and test; one derivation.
- Costs: any edit re-keys everything; no parallelism; no per-check attribution;
  a consumer cannot enable test without re-running clippy.

**Staging.** A crane-style deps-only artifact layer is not built in v1 (fog).
Retrofit cost is local to the check builder: the checks are plain `mkDerivation`
over `cargoDeps`, so the layer slots underneath with no option change. Zeus has
its own layer (`nix/lib/fenix-rust-platform.nix`, crane `mkDummySrc`, the
ADR-359 seed system), not built on `jackpkgs.rust`; ADR-053 lists its migration
as not done (it needs a vendor-patch hook).

## Comparison

**Build reuse.** Cargo reuses a compiled unit when its metadata (features,
profile, dependency hashes) matches; zeus's seed relies on it. Clippy (check
mode, rmeta) and test (codegen) differ for ordinary units, but build scripts and
proc-macros are host-side and compile fully in both, so B may share them. That
is unmeasured. The A-versus-B choice therefore rests on structure and caching
granularity, not on measurement; task 1.1 measures both on the fixture and on
zeus before the ADR is accepted, and the decision is reversible.

**Sandbox and network constraints.** Both designs take dependencies from the
vendor tree with `--offline`. The Linux sandbox removes the network, so tests
needing network or redis fail there. On darwin the sandbox defaults to off, so
the module promises only that cargo never fetches, not network isolation of
tests. `test.extraArgs` (`[ "--" "--skip" "net_" ]`) narrows what runs; the rest
belongs in the consumer's CI. Build scripts needing system libraries get
`jackpkgs.checks.rust.{buildInputs,nativeBuildInputs,env}`.

**Workspaces with feature families.** Zeus's `cargo-families.toml` runs each
family as its own cargo invocation because merging families violates feature
contracts. Its clippy gate is gate-by-default (every member not named in a debt
list), so a package-list-only interface would turn a new member into silent loss
of coverage. v1 does not serve this, in either design: clippy and test are each
one `--workspace` command with `extraArgs` appended (`--exclude x`,
`--features f`, `-p y` are expressible, inside the one invocation, with resolver
2 unifying features once). That is the named fog item `invocations`, triggered
by zeus adopting `jackpkgs.rust`.

**Incremental cost in CI.** jackpkgs `nix` CI runs on runners labelled
`["self-hosted","heavy"]`. Under A a `.rs` edit re-keys clippy and test through
the source cut (D6); a `Cargo.lock` change re-keys the vendor tree and so both;
a toolchain bump re-keys both; `test.extraArgs` re-keys only test. B re-keys
everything on each. Test default off (D4) keeps the default `nix flake check`
near the 053 baseline.

**How fmt relates to treefmt.** F1 first: rustfmt is already gated in
`nix flake check` for every consumer. treefmt-nix (pinned rev a6b1779) adds
`checks.treefmt` by default (`flakeCheck` true) and jackpkgs `fmt.nix` enables
`programs.rustfmt` without touching `flakeCheck`. Only zeus sets
`treefmt.flakeCheck = false` (`flake.nix:689`) and shards the check per
formatter (`nix/checks.nix`). The real defect: treefmt passes a global
`--edition <programs.rustfmt.edition>` (default `"2024"`) with
`skip_children=true` and never reads a manifest, while `cargo fmt` uses each
crate's edition, so they disagree in mixed-edition workspaces (zeus's vendored
subtrees). D2: the module owns no fmt check. The rejected alternative,
`rust-fmt` = `cargo fmt --all --check`, is manifest-edition-correct but would
run beside `checks.treefmt` and could contradict it unless the module also
disabled treefmt's rust check, which mutates the fmt module's settings.

## Decision

Jack can overrule any of these on the PR.

- **D1: Design A.** Smaller re-key blast radius, parallelism and attribution,
  at the cost of compiling host-side units twice. Rests on structure, not
  measurement; task 1.1 measures before the ADR is accepted. The deps-only layer
  is fog.
- **D2: no `rust-fmt` check.** The module owns no fmt check and sets no fmt
  option; #374's `checks.rust.fmt` is answered "defer to treefmt". The README
  documents the remedy: set `treefmt.programs.rustfmt.edition` to the workspace
  edition, or exclude the mixed subtrees via treefmt excludes.
- **D3: no `invocations` option in v1.** Each of clippy and test is one cargo
  command over `--workspace` with `extraArgs`. Names are fixed: `rust-clippy`,
  `rust-test`. No package list means no empty, unknown or unlisted package and no
  count-dependent naming. Retrofit is cheap: a later `invocations` attrset makes
  the current command its default invocation, names unchanged.
- **D4: options.** Declared in `rust.nix`; `checks.nix` is untouched. Not gated
  by `jackpkgs.checks.enable`, because `flakeModules.rust` is self-contained and
  importable without `checks.nix` (a deviation from python).
  `jackpkgs.checks.rust.{enable (default jackpkgs.rust.enable), noiseNames (default [ "CHANGELOG.md" "LICENSE" "NOTICE" ], shared), clippy.{enable (true), denyWarnings (true), extraArgs}, test.{enable (false), extraArgs}}`, plus
  per-system `{buildInputs,nativeBuildInputs,env}` (accepted duplication with
  `crates.<n>.extraArgs`). `clippy.extraArgs` goes before the `-- -D warnings`
  tail; `test.extraArgs` is last, so libtest arguments need an explicit `--`.
  `jackpkgs.rust.clippy.{enable,denyWarnings,noiseNames}` move, with a
  `lib.mkAliasOptionModule` per leaf: seven already consumes `jackpkgs.rust` and
  sets `jackpkgs.rust.clippy.enable = false` (seven `nix/rust.nix:12-23`), so
  removing the paths would break its evaluation. flake-parts has no `warnings`
  option (F3), so the alias is silent; it is therefore a tolerated state with an
  exit: a task migrates seven to the new path and a follow-up deletes the alias.
  (The first draft said "no known consumer"; that was wrong, found while
  reading seven for the `rust-units` change.) Seven's own comment also
  supplies the evidence for per-system `buildInputs`/`nativeBuildInputs`/`env`:
  its build.rs needs `protoc` and `SQLX_OFFLINE`, which is why it disabled the
  module's gate (`nix/rust.nix:8-10`) and runs its own `checks.rust-clippy`
  (`nix/rust.nix:163-169`). Test default false deviates from python's pytest
  default of true (cost, sandbox limits).
- **D5: tiered invalid configurations**, next section.
- **D6: source cut.** Both checks use the 053 allowlist source: root
  `Cargo.toml` and `Cargo.lock`, member directories minus `noiseNames` files,
  `extraSourceDirs`, and the directories leading to them. A positive allowlist,
  not "files outside member sources".
- **D7: build-cost guidance** in the README and option descriptions. Clippy plus
  test compiles the dependency tree twice (check mode and codegen) plus
  first-party code. Test is off by default; network or redis tests go through
  `test.extraArgs`; the rest stays in the consumer's CI. The opt-in test check
  buys test failures and link-stage failures clippy cannot see.
- **D8: records.** Decisions numbered D1 to D8. At accept time a new ADR-055
  supersedes only the checks part of ADR-053's clippy paragraph and records
  them; ADR-053 gets a one-line cross-link. Task 1.1 measures the fenix rustc
  `.version` at eval, A versus B timing, and whether proc-macro and build-script
  sharing is real.

Open question for Jack: `test.enable` default false (recommended: default-on
makes every rust consumer's `nix flake check` compile and run its tests from
scratch on upgrade) or true like python's pytest?

## Invalid configurations

Tiers: 1 unspellable, 2 refused at one chokepoint (eval assertion), 3 fails
loudly at runtime, 4 documented.

- `checks.rust.enable` without `jackpkgs.rust.enable`: tier 2, an assertion
  attached to the perSystem `checks` attrset (forced by `nix flake check` and
  `show`), the style of 053's `packages` assertion. Not tier 1: flake-parts
  cannot make one option's type depend on another's value.
- Member `rust-version` above the toolchain rustc: tier 2. Resolve each member's
  `rust-version`, honouring `rust-version.workspace = true` from the root
  `[workspace.package]`, and refuse when the maximum exceeds
  `lib.getVersion tc.rustc` (`lib.versionOlder`). The message names the member,
  both versions and `jackpkgs.rust.toolchain`. Not tier 1: two independent
  inputs. The checks never pass `--ignore-rust-version`.
- A dependency whose `rust-version` exceeds rustc: tier 3 (cargo refuses in the
  check). Not tier 2: it needs import-from-derivation over the vendor tree.
- A feature or package in `extraArgs` that does not exist: tier 3 (cargo fails).
  Not tier 2: it means parsing every member's `[features]` for little gain.
- A build script needing a system library: tier 3. Not knowable without running
  the script.
- Network or redis tests: tier 4 plus `test.extraArgs`. A property of the test,
  invisible to the module.
- treefmt and manifest edition disagreement: tier 4 (README). Not higher: the
  fix mutates fmt settings.
- Missing `Cargo.lock`: tier 2, already asserted by 053's `lockCheck`; the new
  check derivations are forced under it through the `checks` attrset too.
- Network: the promise is "cargo never fetches" (offline vendored tree), since
  the darwin sandbox defaults to off.

## Fog

Written down, not built, not even as a seam:

- Deps-only artifact layer. Trigger: a consumer measures check wall time or
  cache misses that justify it.
- `invocations` (feature families, per-family package sets, per-crate
  granularity as one invocation per crate). **Designed in the stacked change
  `rust-units`** (families, and lanes for garden's postgres run), not built
  here: zeus needs families (cargo-families.toml) and can reach them through
  pure functions without enabling this module, garden needs a test lane, seven
  a feature contract. This change's single `--workspace` command is the implicit
  `workspace` family there, so the check names `rust-clippy` and `rust-test` do
  not change.
- nextest. `extraArgs` cannot swap the program. Trigger: a second consumer
  wants it.
- Automatic treefmt edition. Trigger: a consumer with a mixed-edition workspace
  adopts `jackpkgs.rust` and does not shard treefmt.
- Doc tests and a rustdoc check. Trigger: a consumer's doc tests break unnoticed.
- `cargo deny` and `cargo audit`. Trigger: a consumer asks for advisory or
  license gating in `nix flake check`.

## Open questions

- Does `lib.getVersion tc.rustc` give a usable version for the fenix toolchain
  at eval time? D5 assumes so; task 1.1 verifies.
- A versus B wall time and cache behaviour on the fixture and on zeus:
  unmeasured.
- Whether proc-macro and build-script artifacts are really shared between clippy
  and test in one target directory: unmeasured.
- The `heavy` runners are believed to be goyle's; the workflow shows only the
  labels `["self-hosted","heavy"]`, not the host name.
