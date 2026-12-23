## Two designs

Citation key. Every `path:line` is into `origin/main` of the named repo, fetched 2026-12-23. Zeus: `U` = `nix/lib/rust-units.nix`,
`C` = `nix/lib/rust-unit-command.nix`, `S` = `nix/lib/rust-unit-suites.nix`, `GEN` = `scripts/rust_unit_graph.py`, `CF` =
`cargo-families.toml`, `CFP` = `scripts/cargo_family.py`, `JF` = `justfile`, `A361`, `A329`, `A290` = zeus ADRs 361, 329, 290 under
`docs/internal/decisions/`. Other repos are spelled out. Anything not cited is tagged [unverified] or [inferred].

**State of #559.** #559 (rust-checks) is OPEN and holds only design documents; nothing in it is implemented.
`modules/flake-parts/rust.nix` still has `jackpkgs.rust.clippy` and no `rust-test`; the coarse checks exist only as a spec (its
tasks 1.1-1.12 are unchecked). This change is stacked on a design, and its implementation phases sit behind a P0, the rust-checks
implementation PR (RU1, RU8).

The question is how much of zeus's Rust check machinery jackpkgs should take. Zeus's ADR 361 Decision 6: the machinery "moves to
jackpkgs only after Gate 2, with a second consumer and a fixture workspace in jackpkgs' tests (jackpkgs#374)" (A361:105-106).
Both conditions have a candidate: garden's `services/ergon-rs` is the second consumer, and seven already consumes `jackpkgs.rust`.

**Design A: lift `mkRustUnits` and its tooling behind a module.** One derivation per first-party cargo unit, built by a Python tool
replaying a rustc command that Nix synthesises at eval time from a committed `cargo --unit-graph` JSON (U:3, U:281-289, C:300-325).
Third-party crates come from a prebuilt seed archive (U:15-19). An oracle derivation fails if the synthesised commands differ from
what cargo ran (U:644-652). jackpkgs would take `mkRustUnits`, `rust-units-tool.py`, the generator, the seed contract and the graphs.

- What a consumer stops knowing: cargo's flag logic (C:224-259), unit dependencies, how a test binary is linked and run, how
  third-party artifacts are found. Real depth.
- Measured wins, zeus scale: a 300-commit replay on the 17-crate hades closure rebuilt 17 crates on average before, 1.7 with one
  derivation per crate (A361:27-37); a hades test edit went red in 432 s against 941-1373 s (A361:797-799); a spotgamma negative
  control in 28 s against 222 s (A361:917-920).
- Interface: `mkRustUnits` takes 11 arguments (U:163-215) over a module function of 9 (U:48-72), a seed (U:52-54, 88-98), one
  committed graph per root per system, and the refresh and review flow.
- Refusals that exclude real consumers: a first-party `build.rs` (GEN:1217-1218; C:301-302), `[lints.<tool>]` other than `rust`
  (GEN:1001), a path dependency outside the workspace root (GEN:1065-1068). seven has a `build.rs` needing `protoc` and
  `SQLX_OFFLINE` (seven `nix/rust.nix:8-10`), so A cannot serve it.
- Costs, measured on zeus and NOT an estimate for jackpkgs or garden: 12.9 GiB seed per manifest graph per system (A361:629-631), a
  61-minute cold seed on aarch64-darwin (A361:1150-1153), 65 committed graphs of 12.8 MB per system (measured on x86_64-linux),
  regenerated through a code PR plus an artifact PR because GitHub refuses a diff past 20,000 lines (`docs/internal/TESTING.md: 951-958`, `justfile:871-925`), with the unstable `--unit-graph` and `RUSTC_BOOTSTRAP=1` (GEN:1526-1528). These scale with zeus's
  roughly 2,346-unit graph (A361:20-21); no fixture or garden figure exists. jackpkgs has no seed builder.
- Command synthesis is coupled to cargo 1.100 (C:73, C:173) and held honest only by the oracle: "Between a flag-logic change and
  the gate, a unit can build with a command cargo would not use" (A361:570-572).
- garden/ergon in a day: no. It needs a seed, graphs per system, and nextest for the postgres lane (`lanes` need nextest, U:183).

**Design B (chosen, RU2): families plus per-family derivations, with a filtered source and a shared third-party layer.** jackpkgs
owns one surface: `jackpkgs.rust.families.<name> = { packages; features; lanes; ... }` and `jackpkgs.rust.standalone.<package> = { reason; check }`. Each family is one cargo invocation, because resolver 2 unifies features per invocation (A329:33-35, CF:5-9).
From that datum jackpkgs derives the clippy and test checks, the source, the dependency layer and the just recipes.

- What a consumer stops knowing: a family's argv, whether every member is covered, which directories a family's build reads, how to
  build third-party crates once and reuse them, how to start and always stop a database around a test run.
- Interface: three fields per family, a reason and a flag per standalone member, optional `extraSources`, `minTests`, and lanes.
  Small against what it hides, and deep only if the source contract and the layer are right; hence P2 and P3 negative controls.
- Cost: unmeasured. P3 includes one measurement Job.

**What B does not get.**

- Unit-level incrementality. B rebuilds a family's whole first-party closure when any member changes. Zeus's replay says a
  per-check source filter alone still reran `hades-tests` on about 89% of commits (A361:163-166, unverified there), and one layer of
  low-churn crates reached 6.3 to 8.8 crates per commit against 1.7 per crate (A361:27-37). B should land near the filter, not near
  A [inferred]. Zeus's `base` family has 34 packages (CF:48-83), so most edits re-key it.
- Fidelity to the shipped build. A family unifies features across members, so a member tested in a family may see different
  features than its shipped build. Zeus measured it: "The wire family is faithful, the base family is not" (A361:275-280:
  `cavins-pyjson` gains `serde_json/arbitrary_precision`, which `cargo-families.toml` says the wire lane must never compile with).
  Jack's ruling (A361:297-304, 2026-11-12): per-artifact graphs are the rule; family-as-command only where the family is the
  command, "the execution lane ... and the wire family". Zeus would use families only there; for every other check B is an
  approximation of the shipped build. Tier 4 (RU9); the README says so.
- Why A is deferred, plainly: zeus is A's only beneficiary and already has it. The trigger to reopen A is "a second consumer,
  besides zeus, measures first-party recompilation dominating its per-family check wall time and accepts committed per-system
  graphs" (RU2). Zeus having measured it does not fire it; A361:216 plans the jackpkgs move after Gate 2, and this change is that
  move taken as far as a second consumer can use.

**Choice.** B. A is deeper per consumer but excludes seven, needs a seed and graphs jackpkgs lacks, and its wins are on zeus's hades
closure. B is a narrow interface over cargo's own behaviour, serves all three consumers, and does not close the door on A (RU5).

## Consumers

**zeus.** Full machinery: `mkRustUnits` with seed, graphs, lanes, floors, `releaseBin` (U:163-215, 684-739), plus families (CF:13-100)
enforced by `cargo_family.py` (CFP:144-162) and read by Nix at `roots.nix:29-33`. Zeus does not use `jackpkgs.rust`: it has its own
`nix/lib/fenix-rust-platform.nix`, crane `mkDummySrc`, the ADR-359 seed. ADR-053 (`:144-145`) lists the migration as not done: the
vendor-patch hook (zeus's nautilus patch queue) is not exposed, and zeus's `Cargo.lock` has 25 `git+` sources. Enabling the module
is out of reach: its config sits behind `mkIf cfg.enable` (`modules/flake-parts/rust.nix:260`) and forces `importCargoLock` over
that lock (`:330-333`, `:427-431`). So zeus's first step is the pure functions in `lib/rust-workspace.nix` only (RU10). Zeus
already knows the source problem: `mkDummySrc` stubs what a manifest names, and auto-discovered targets vanish (U:295-297); its
periscope amendment chose a `mkDummySrc` stub workspace over the ADR-359 seed (A361:1627-1672), the precedent for the Source
contract. Zeus's own `buildDepsOnly` user is `nix/packages/nautilus-trader-src-wheel.nix:511`.

**garden `services/ergon-rs`.** `nix/ergon-rs.nix`: crane `buildDepsOnly` (35), `buildPackage` with `doCheck = true` (38-42),
`cargoTest` as `ergon-rs-postgres` with `--features pg-tests --test pg`, `postgresql_17`, a `preCheck` running `initdb` and
`pg_ctl start` on a unix socket and a `postCheck` that stops it (45-61). `SQLX_OFFLINE = "true"` is in `commonArgs` (27-35), reaching
deps, package and tests; `.sqlx/` and `schema/` are kept sources (17-20) inside `services/ergon-rs`. Checks are `ergon-rs` and
`ergon-rs-postgres` (`nix/checks.nix:1195-1203`); `checks.ergon-rs` is the release `buildPackage` (`:1201`). `Cargo.lock` has no git
sources; garden builds with nixpkgs rustc (`nix/ergon-rs.nix:14`; edition 2024 needs 1.85+). Garden has 7 crane build derivations
(bb; brain2-graph package and brain2-web in `nix/brain2-graph.nix:41,93`; ergon-rs package and postgresTests; dobby;
voicememos-reader) and 6 `buildDepsOnly`. Its 8 members: hello, libs/brain2-graph, libs/proxy-telemetry, services/brain2-web,
services/ergon-rs, tools/bb, tools/dobby, tools/voicememos-reader.

**seven.** Consumes `jackpkgs.rust` (`nix/rust.nix:12-23`) with `clippy.enable = false` (`:16`), because "the module's
`checks.rust-clippy` cannot take extra build inputs or environment, and this workspace's build.rs needs `protoc` and
`SQLX_OFFLINE`" (`:8-10`), and defines its own `checks.rust-clippy` (`:163-181`). `crates.<n>.extraArgs` is system-independent so it
cannot name `pkgs.postgresql` (`:39-40`); four crates are hand-built with `buildRustPackage` (`:41-103`); `checks.caller-identity`
is a hand-written `cargo test` (`:107-128`). seven also has a family contract check, `checks.k8s-mcp-no-gateway-trust` (`:130-161`):
`cargo tree -e features -i caller-identity` per package with positive controls, because only gandalf may enable
`trust-gateway-metadata`. seven shows that per-system inputs and env are needed on the check path, that A cannot serve a
first-party `build.rs`, and that feature contracts exist outside zeus. The alias: rust-checks keeps `jackpkgs.rust.clippy.*` as
aliases (its D4), so a bump does not break seven. Once seven drops `clippy.enable = false`, the module's `rust-clippy` collides with
seven's own definition, so seven's PR must drop its hand-written `checks.rust-clippy` in the same bump (a task).

## Decisions

Jack can overrule any of these on the PR. The verify step may attack them.

- **RU1: stacked design PR; implementation behind P0.** #559 holds only design documents. This change is a second design PR
  stacked on #559's branch, design only, same shape, merging after it. Implementation order: #559 (design) -> P0 (the rust-checks
  implementation PR, its tasks 1.1-1.12, which also archives rust-checks) -> P1..P4 here. P1 builds on code P0 writes (check names,
  the `workspace` command, per-system env, the `noiseNames` cut); no sentence here assumes any of it exists.
- **RU2: Design B; Design A rejected for now.** Reasons above. Trigger to reopen A: a second consumer, besides zeus, measures
  first-party recompilation dominating its per-family check wall time and accepts committed per-system graphs. Until then zeus keeps
  `mkRustUnits` and reads jackpkgs' pure family functions (RU10), later `rustFamilies`.
- **RU3: what B is.** (i) Families and standalone, defined once in Nix; a family is the feature-unification domain, the cache domain
  and the CI lane at once. With none declared there is one implicit `workspace` family (`--workspace`) built by the same family
  builder (RU4). (ii) Coverage: every member is in exactly one family or standalone, an eval assertion; the CFP:144-162 invariant
  moved from a derivation to evaluation. (iii) Source contract (below). (iv) Deps layer (below). (v) Lanes:
  `families.<name>.lanes.<lane>` with `extraArgs`, `features`, `minTests`, per-system `nativeBuildInputs`, `env`, `preCheck`,
  `postCheck`, so garden's postgres run is a lane. Zeus's lane shape is `{select,args,env,inputs,setup}` (U:178, run at U:588-593 in
  a subshell, no teardown); guaranteed teardown is new here. (vi) Just recipes `cargo-family <name|standalone>` and
  `cargo-family-list`, from the same data, so the dev loop and the checks cannot disagree; extra cargo flags pass through (zeus
  passes `--ignore-rust-version`, JF:267) and family flags go before `--`. (vii) Test floor: a test check fails when fewer than
  `minTests` (default 1) tests ran (U:623-640; "a feature that gated every test off would leave a green check", U:38-41); the
  implicit family's test check and each lane's carry it. (viii) Read-only `jackpkgs.outputs.rustFamilies`, per family
  `{ args; source; depsLayer }`, the seam `mkRustUnits` can read. (ix) Standalone members are checked: `standalone.<pkg> = { reason (non-empty); check = true }` generates `rust-clippy-<pkg>` and `rust-test-<pkg>` with `-p <pkg>`; `check = false`
  opts out, which zeus needs for PyO3 extension-module and Tauri crates (CF:89-93, A329:85-92). Standalone means "never unified into
  a family", not "never checked" (CFP:117-119, 136-137).
- **Deps layer (RU3 iv).** Per family, third-party crates compiled once over the stub workspace of the Source contract, shared by
  the family's clippy, test and lanes. crane's `buildDepsOnly` is the model (garden uses it). It runs `cargo check --all-targets`,
  `cargo build` and `cargo test --no-run` (v0.20.3 `lib/buildDepsOnly.nix:75-81` per the review; task 1.1 verifies on the pinned
  crane), so one layer can serve clippy (check mode) and test (codegen) PROVIDED profile, target selection, rustflags, env and
  features equal the checks'. crane defaults `CARGO_PROFILE` to release (`configureCargoCommonVarsHook.sh:19`, seen in a crane
  store copy) while jackpkgs' checks use the dev profile. So profile, target selection, rustflags and env are explicit layer inputs,
  and the same attrset feeds the layer and the checks: divergence is unspellable (tier 1). The misses that remain are tier 4 (RU9):
  lane features, and clippy or test `extraArgs` that change features or profile (`--all-features`, `--release`). Lane env and inputs
  do not reach the layer. Whether crane takes jackpkgs.rust's vendor tree and toolchain (ADR-053's one-vendor-tree rule) is task 1.1;
  the fallback is a hand-written layer over the same stubs; crane would become an explicit input (today flake-iter's only, locked
  0.20.3; garden follows 0.24.0). This answers the old question "does one layer serve clippy and test": yes under equal inputs,
  measured in P3.
- **RU4: one code path, the implicit family included.** The implicit `workspace` family goes through the same family builder, so it
  gets the layer and the floor. Contractual: its command line equals rust-checks' command; its derivation inputs may add the layer.
  With no families declared, `rust-clippy` and `rust-test` keep rust-checks' names and commands, and `rustFamilies.workspace`
  exists. With families declared they become aggregates (a `linkFarm`) of the per-family and per-standalone checks, so the names
  consumers and CI use stay. The implicit family excludes standalone members (`--exclude`); those are checked on their own.
- **RU5: unit-level derivations (A) are fog with RU2's trigger.** The reserved seam is `rustFamilies` and the families schema,
  nothing else, for a named consumer (zeus); its adapter is data that already exists.
- **RU6: the family, not the crate, is the unit; no per-crate derivations over a shared layer.** A per-crate derivation over a
  family's layer would run `-p x` alone, which unifies different features than the family (A361:275-280, A329:31-35), so its
  third-party artifacts differ and the layer would be silently missed. Zeus measured 63 third-party feature differences for `hx` and
  36 for `cavins-pyjson` in `base`. The same passage is the fidelity cost above; B accepts it only where the family is the command.
- **RU7: what stays in zeus.** The seed (U:119-161, `rust-test-deps.nix` per S:5), graphs, generator, stamps, artifact-PR flow
  (JF:871-925), `rust-units-tool.py`, `rust-unit-command.nix`, `releaseBin` and `cdylib` (U:684-798), the eh-frame guard (U:76-78),
  the nautilus patch queue, wheels and maturin, suites data (S:26-267), `roots.nix` content, family names and members (CF:13-83),
  `check-test-layout` (CFP:165-551), ADR 290's pin guard (A290:227-235), the `AWS_LC` unset (U:260). `--ignore-rust-version` rides
  the recipe's extra-flag slot. In jackpkgs: the schema, checker and argv (CFP:42-162, roots.nix:29-33), the source contract and
  `extraSources` (U:397-465, U:203), the floor, lanes with guaranteed teardown, implicit-member detection (RU9), the fixture and
  negative-control pattern with `testers.testBuildFailure` (zeus `nix/rust-units.nix:913-1015`), and ADR 290's advice to hoist
  workspace dependencies (documentation only). Argued in [boundary.md](boundary.md).
- **RU8: phased plan, one jackpkgs PR per phase, behind P0.** Files: `modules/flake-parts/rust.nix`, `lib/rust-workspace.nix`,
  tests, README.
  - P0 (not this change's code): the rust-checks implementation PR.
  - P1: families, standalone checks, coverage, the implicit family via the builder, recipes, `rustFamilies`. Eval-only tests plus a
    seconds-long fixture with two families and no third-party deps.
  - P2: source contract, `extraSources`, implicit-member detection. `drvPath` tests, a `cargo metadata` fixture build, an
    `include_str!` negative control.
  - P3: the deps layer. Fixture with a vendored third-party crate, a `build.rs` and `[lints.clippy]` (the requirement that justifies
    B over A for seven), and one Kueue measurement Job (RU11).
  - P4: lanes, the floor, `postCheck` teardown.
  - Not in this repo: a zeus PR (RU10), a garden PR, a seven PR dropping its own `checks.rust-clippy`.
  - **Garden PR, honestly scoped.** Declaring any family triggers the coverage assertion over all 8 members, so garden declares
    family `ergon` = [ergon-rs] and the other seven as `standalone` with a reason each. They then get their own clippy and test
    (RU3 ix): garden GAINS checks it lacks, up to 7 more clippy, 7 more test and 7 more layers; `check = false` opts out per member
    (brain2-web is the likely one if it is a trunk build [inferred]). That cost is garden's call. `SQLX_OFFLINE` goes through the
    module-wide per-system `jackpkgs.checks.rust.env`, because it must reach layer, clippy and test (crane puts it in `commonArgs`);
    `.sqlx` and `schema` are inside `services/ergon-rs`, so no `extraSources`. The postgres run is a lane (`postgresql_17`, the
    socket `preCheck`, `pg_ctl` stop as `postCheck`, `--features pg-tests --test pg`). `checks.ergon-rs` is the release
    `buildPackage` (`nix/checks.nix:1201`) and stays on crane, so third-party crates compile twice (two toolchains) until the package
    itself moves. "In a day" means the postgres lane plus new clippy and test via jackpkgs, not deleting crane. bb, brain2-graph,
    brain2-web, dobby, voicememos-reader and the ergon-rs package stay on crane. Toolchain: override `jackpkgs.rust.toolchain.*` to
    nixpkgs' or accept the module's.
- **RU9: every illegal state has a tier.** Listed in Invalid configurations.
- **RU10: zeus's first step is pure functions, not the module.** `lib/rust-workspace.nix` exposes the schema check, the argv function,
  the coverage check and implicit-member detection as pure Nix (an attrset in, errors or argv out) that zeus imports without enabling
  `jackpkgs.rust`. The generated recipe keeps what zeus's has: standalone `-p <pkg>` (CFP:136-137), pass-through of extra cargo
  flags, family flags before `--`. Zeus's `check` can then be replaced without dropping its unlisted-package guard (CFP:601-604).
  `mkRustUnits` reads `rustFamilies` only once zeus can enable the module (the ADR-053 hook).
- **RU11: CI budget; the layer is not a check attribute.** In the sector7 matrix each flake check attribute is a job: `batch-size`
  defaults to 0, "one job per target", with ~66 s fixed cost per job at zeus (`.github/workflows/nix.yml` `inputs.batch-size`,
  verified; `batch-size` and `solo` are the mitigation). Count: per family 2 (clippy, test) plus 1 per lane, per checked standalone
  2, plus 2 aggregates. Garden's PR: 1 family + 7 standalone = 16, + 1 lane + 2 aggregates = 19, against 2 today. The layer is NOT an
  attribute; it builds inside the clippy and test jobs, so a cold run builds it twice concurrently (open question). P3's measurement
  pins the same toolchain and profile as the crane arm and compares with crane `cargoTest`, not the release package.

### Source contract

Cargo loads the whole workspace even with `-p`, so a family's source is more than its closure (RU3 iii; the spec states it):

1. the closure directories in full: the family's packages and the transitive path dependencies (read with `fromTOML`, resolving
   workspace-inherited, dev-, build- and target-specific path deps), minus `noiseNames`, whole directories, no per-file filter, as
   zeus does (U:397-406);
2. manifest-only STUB workspace members for every other member: the manifest plus dummy targets for what it names and for the
   auto-discovered ones (`src/lib.rs`, `src/main.rs`, `tests/`, `benches/`, `examples/`, `build.rs`), the problem zeus records at
   U:295-297;
3. manifests and stubs of excluded path dependencies and of `[patch]` path crates that are not members (zeus `Cargo.toml:630`
   patches a non-member path);
4. rust-checks' `extraSourceDirs` and this change's `extraSources` (a key outside the closure is refused, as U:441-442);
5. the root manifest and `Cargo.lock`.

The same stub mechanism builds the third-party layer, so layer and checks load the same workspace. Precedent: zeus periscope
(A361:1627-1672). Scenarios: editing an out-of-closure member's `.rs` leaves the family unchanged and `cargo metadata` over the
family source succeeds; a `[patch]` path crate that is not a member is present as a stub.

## Relation to rust-checks (#374)

rust-checks' single `--workspace` command is the implicit `workspace` family, through the same builder (RU4). Declaring families
changes what the check names mean without changing them: `rust-clippy` and `rust-test` become aggregates. P0 lands first; each
phase adds a layer under the same names.

**Archive interaction.** When rust-checks archives in P0, its canonical spec says the Rust checks "are exactly `rust-clippy` and
`rust-test`", that test runs `cargo test --workspace`, and that each check's source is the member allowlist. This change then gains
`## MODIFIED Requirements` deltas against 'Clippy gate', 'Test gate' and 'Check outputs and source cut', or it would contradict the
canonical spec. They cannot be written now: `openspec validate` checks MODIFIED against an existing archived spec. They are a task
in the PR after P0's archive (tasks; proposal 'PR shape').

**The `invocations` fog item.** rust-checks left `invocations` as fog with the trigger "zeus adopts `jackpkgs.rust`". The need is
split: zeus needs families (reachable through the pure-function route, RU10), garden needs lanes, seven needs per-system env and a
feature contract. This change builds `invocations` as FAMILIES plus LANES; the trigger is met for zeus-via-lib only, a deviation
Jack can overrule. #559 amendments (by the parent): D3's "no `invocations` option" sentence points here; the Fog entries
`invocations` and "deps-only artifact layer" point to RU3 (iv) and RU8 P3; rust-checks proposal line 47 ("seven has not adopted")
is corrected. The per-system `{buildInputs,nativeBuildInputs,env}` of rust-checks are the defaults for every family and lane; a
lane's own values add.

## Invalid configurations

Tiers: 1 unspellable by type or option, 2 refused at one chokepoint (an eval assertion), 3 fails loudly at runtime, 4 documented.
Below tier 1 the reason is given.

- Empty package list: tier 1, `nonEmptyListOf str`. Two families with one name: tier 1, `attrsOf`.
- Empty standalone `reason`: tier 2. Not tier 1: `types.str` admits `""`, and a custom non-empty type adds an interface for one
  check; one refusal at the coverage chokepoint is cheaper. A family named `workspace` (reserved): tier 2. A lane name equal to a
  family name (their attributes collide): tier 2.
- Layer profile, target, rustflags or env differing from the checks': tier 1, one attrset feeds both (RU3 iv).
- A member in no family and not standalone: tier 2. Not tier 1: membership comes from the manifest, a second input. A member in two
  places, a family or standalone naming a non-member, a standalone member also in a family: tier 2. Stale standalone entries are
  refused even when no family is declared.
- `features` entry `<pkg>/<feat>` where `<pkg>` is neither a family member nor a path dependency of one: tier 2. The CLI form can
  name a dependency's feature, so that is not refused.
- A feature that does not exist: tier 3, cargo fails. Not tier 2: dependency feature forms (`dep/feat`, `dep?/feat`) need the lock.
- An implicit member: a path dependency that resolves under `workspaceRoot`, is not a member and not under `exclude`: tier 2
  (cargo would treat it as a member, CFP:77-110, CFP:601-604; it would sit in no `-p` list and never be checked). Twin: listed as a
  member or excluded, it evaluates. Read from the manifests P2 already reads, so no new input.
- A lane teardown skipped on failure: tier 1. The runner invokes `postCheck` under an exit trap and no option spells a skip. A
  failing `postCheck` fails the check: tier 3.
- Lane test checks: `rust-test-<f>-<lane>` joins the `rust-test` aggregate only while `test.enable` is true (default false in
  rust-checks), and carries the floor.
- `extraSources` key outside the closure: tier 2 (U:441-442). A path dependency outside `workspaceRoot`: tier 2, as 053's workspace
  parse and zeus's generator refuse it (GEN:1065-1068).
- A source file read outside the closure (`include_str!`, `#[path]`): tier 3 in a sandbox, tier 4 on an unsandboxed builder. The
  darwin default is [unverified] (the Nix manual's `sandbox` setting, or `nix config show sandbox` on the host, decides it). Kueue
  pods are unsandboxed too, so P3's measurement Job does not enforce the closure: "a Kueue pass is weaker evidence than a sandboxed
  one" (A361:1888-1892, about unsandboxed builders, not darwin). Not higher: eval reads no sources (A361:761-767).
- Test floor at zero: tier 1, `types.ints.positive`. Zeus refuses it at the library chokepoint, tier 2 (A361:880-889; U:623-624).
- Layer miss from lane features, or clippy/test `extraArgs` that change features or profile (`--all-features`, `--release`): tier 4,
  measured in P3. Not higher: whether a feature reaches a dependency needs the resolved graph. Fog: a miss report.
- Fidelity gap (a member tested under family-unified features unlike its shipped build, A361:275-280): tier 4; the README says
  families are for where the family is the command.
- Family contract violation (wire must not unify `serde_json`'s `arbitrary_precision`, CF:25-40): tier 4. Zeus has no mechanical
  check for the wire/base contract (digest r3 c3); seven has one (`nix/rust.nix:130-161`, with positive controls). With no families
  declared the implicit `workspace` family unifies features across all members, so a seven-style contract needs families declared;
  the README says so.
- First-party `build.rs` and `[lints.clippy]`: supported, no refusal. This is where B differs from A (GEN:1001, GEN:1217-1218).

## Fog

Written down, not built, not even a seam.

- Unit-level derivations (Design A). Trigger: RU2's, a second consumer besides zeus measures first-party recompilation dominating
  per-family check wall time and accepts committed per-system graphs.
- Per-family `forbidFeatures` contract check, a `cargo tree -e features -i` run with positive controls (the shape of seven's
  `nix/rust.nix:130-161`). Trigger: seven migrates its hand-written check.
- nextest lanes and partition (U:175-197, 237-239). Trigger: a second consumer wants nextest, or one family's test wall time
  dominates and sharding would cut it.
- `[no-rust-tests]` (CF:95-98). Trigger: a consumer runs per-crate nextest and has crates with no tests.
- Miss report for a deps layer that was not hit, like zeus#5336 [unverified: the number is from the coordinator brief]. Trigger: the
  first silent miss measured in P3 or in a consumer.
- Per-file source filters (precedent `rust-graph-source.nix`, A361:1716-1720). Trigger: a closure directory whose irrelevant edits
  dominate re-keying.
- A reduced generator source tree: relevant only with committed graphs, so tied to Design A.

(Implicit-member detection moved out of fog into RU9, tier 2, P2.)

## Open questions

- Can crane take jackpkgs.rust's vendor tree (`importCargoLock`) and the module toolchain? Unverified; task 1.1. If not, the layer is
  hand-written over the same stubs.
- Does `buildDepsOnly`'s output serve both `cargo clippy` and `cargo test` under the dev profile? Plausible from its commands; P3
  measures with the right instruments: for clippy `Checking <third-party>` lines (clippy never prints `Compiling` for check units),
  for test `Compiling <first-party>` only, each with a layer-disabled control.
- Cold-run duplication: the layer is not an attribute, so the clippy and test jobs both build it. Mitigation, undecided: expose it
  as a flake check so the first job caches it to attic. Recorded for P3's measurement.
- Path-dependency closure edge cases: `workspace.dependencies` inheritance (path relative to the workspace root), optional and
  target-specific path deps, dev-dependencies, `package = "..."` renames. Over-inclusion is safe but costs re-keying.
- darwin: is the sandbox on by default? Unverified. Does the module need a darwin note or a sandboxed-builder check?
- goyle timing: the heavy runners are believed to be goyle's; no timing for any phase exists yet.
- For Jack: crane as an explicit jackpkgs input, or a hand-written layer. Recommendation: try crane first (task 1.1), because garden
  already follows crane and the layer is the part most likely to be wrong when hand-written.
