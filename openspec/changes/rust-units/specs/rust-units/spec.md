## ADDED Requirements

### Requirement: Families are declared once

The module SHALL accept `jackpkgs.rust.families.<name> = { packages; features; minTests; extraSources; lanes; }` as the one definition of how the workspace splits into cargo invocations, and every consumer of the split MUST derive from it. With no family there is one implicit `workspace` family, built by the same builder as a declared one; `rust-clippy` and `rust-test` stay the fixed names, and are aggregates once more than one unit exists.

#### Scenario: No families and no standalone keeps the rust-checks command

- **WHEN** a consumer sets `jackpkgs.rust.enable = true` and declares no `families` and no `standalone`
- **THEN** `checks.<system>.rust-clippy` is one derivation whose cargo command line equals the one `rust-checks` specifies and contains `--workspace`, and no attribute whose name starts with `rust-clippy-` or `rust-test-` exists under `checks.<system>`

#### Scenario: The implicit family goes through the family builder

- **WHEN** no family is declared and both gates are enabled
- **THEN** the `drvPath` of the layer of `jackpkgs.outputs.rustFamilies.workspace` appears in the input derivations of `rust-clippy` and `rust-test`, and `rust-test` applies the test floor with `minTests` 1

#### Scenario: Declared families produce per-family checks and aggregates

- **WHEN** a consumer declares families `a` and `b`, with clippy enabled and `jackpkgs.checks.rust.test.enable = true`
- **THEN** `checks.<system>` contains `rust-clippy-a`, `rust-clippy-b`, `rust-test-a`, `rust-test-b`, `rust-clippy` and `rust-test`, and building `rust-clippy` realises both `rust-clippy-a` and `rust-clippy-b`

#### Scenario: One failing family fails the aggregate and only that family's check

- **WHEN** two families are declared and the only clippy warning in the workspace is in a package of family `b`
- **THEN** building `checks.<system>.rust-clippy-b` fails, building `checks.<system>.rust-clippy-a` succeeds, and building `checks.<system>.rust-clippy` fails

#### Scenario: Disabled gates produce no family attributes

- **WHEN** families are declared and `jackpkgs.checks.rust.clippy.enable = false` while `jackpkgs.checks.rust.test.enable` is left false
- **THEN** no attribute whose name starts with `rust-clippy` or `rust-test` exists under `checks.<system>`

#### Scenario: A family with no packages is unspellable

- **WHEN** a consumer sets `jackpkgs.rust.families.empty.packages = [ ]`
- **THEN** evaluation fails with an option-type error at `jackpkgs.rust.families.empty.packages`, before any coverage check runs

#### Scenario: The name workspace is reserved

- **WHEN** a consumer declares a family named `workspace`
- **THEN** evaluation fails with a message that `workspace` names the implicit family and cannot be declared

#### Scenario: A zeus-shaped TOML table is accepted unchanged

- **WHEN** a consumer sets `jackpkgs.rust.families` and `jackpkgs.rust.standalone` from `builtins.fromTOML` of a file with the shape of `cargo-families.toml` (standalone entries are plain reason strings), one of whose families omits `features`
- **THEN** evaluation succeeds, that family's `features` is `[ ]`, each standalone string becomes `{ reason = <string>; check = true; }`, and no adapter between the TOML and the options is needed beyond selecting the `families` and `standalone` tables

### Requirement: Standalone members are checked on their own

The module SHALL accept `jackpkgs.rust.standalone.<package> = { reason; check; }` (a plain string means `reason` with `check = true`), where `reason` is a non-empty string and `check` defaults to true, and MUST build `rust-clippy-<package>` and `rust-test-<package>` with `-p <package>` for each entry unless `check = false`, so a standalone member never silently loses its checks.

#### Scenario: A standalone member gets its own checks

- **WHEN** `jackpkgs.rust.standalone.py-ext = { reason = "PyO3 extension module"; }` names a workspace member, with both gates enabled
- **THEN** `checks.<system>` contains `rust-clippy-py-ext` and `rust-test-py-ext` whose command lines select `-p py-ext` and contain no `--features`, and `rust-clippy` and `rust-test` aggregate them

#### Scenario: check = false opts the member out of both gates

- **WHEN** `standalone.py-ext = { reason = "extension-module needs libpython"; check = false; }`
- **THEN** no attribute named `rust-clippy-py-ext` or `rust-test-py-ext` exists, and the reason is still required

#### Scenario: The implicit family excludes standalone members

- **WHEN** no family is declared and `standalone.py-ext` names a workspace member
- **THEN** the argv of the implicit `workspace` family is `--workspace --exclude py-ext`, the command line of its clippy check contains it, and `py-ext` is still checked by `rust-clippy-py-ext`

#### Scenario: An empty reason is unspellable

- **WHEN** a consumer sets `jackpkgs.rust.standalone.py-ext = ""` or `{ reason = ""; }`
- **THEN** evaluation fails with an option-type error at `jackpkgs.rust.standalone.py-ext`

#### Scenario: A standalone name and a family name cannot collide

- **WHEN** `standalone.a` and a family `a` are both declared
- **THEN** evaluation fails with a message naming `a` and the check name `rust-clippy-a`

### Requirement: One cargo invocation per family

Each family's clippy check, test check and dev-loop recipe MUST run exactly one cargo invocation selecting `-p <package>` per listed package and `--features <spec>` per listed feature, because resolver 2 unifies features only within one invocation (A329:33-35, CF:5-9), so a feature enabled by one family MUST NOT be visible to another family's build.

#### Scenario: Feature of one family does not leak into another

- **WHEN** a fixture workspace has members `p1` and `p2` that both depend on a path crate `shared` with optional feature `a`, `p1` enables `a` on `shared`, `p2` does not, `p2` has a test asserting that `shared` was compiled without feature `a`, and the families are `one = [ p1 ]` and `two = [ p2 ]`
- **THEN** building `checks.<system>.rust-test-two` succeeds

#### Scenario: Control arm, one family unifies the features

- **WHEN** the same fixture declares one family `all = [ p1 p2 ]`
- **THEN** building `checks.<system>.rust-test-all` fails because `p2`'s test observes feature `a`, which shows the first scenario can fail

#### Scenario: The command line is -p and --features in listed order

- **WHEN** a family declares `packages = [ "b" "a" ]` and `features = [ "a/x" "b/y" ]`
- **THEN** the generated cargo command line of its clippy check contains `-p b -p a --features a/x --features b/y` as one contiguous sequence in that order, and does not contain `--workspace`

#### Scenario: extraArgs apply to every family

- **WHEN** families `a` and `b` are declared and `jackpkgs.checks.rust.test.extraArgs = [ "--" "--skip" "slow_" ]`
- **THEN** the generated command line of both `rust-test-a` and `rust-test-b` ends with those arguments in that order, after the family selection

#### Scenario: Family fidelity is documented as an approximation

- **WHEN** a consumer reads the description of `jackpkgs.rust.families` in the generated options documentation
- **THEN** it states that members of one family are built under the features unified across that family, which may differ from a member's own shipped build, so a family is faithful only where the family is the command

### Requirement: Coverage and consistency are refused at evaluation

The module SHALL fail evaluation unless every workspace member is named by exactly one `packages` entry or `standalone` key when any family is declared, every named package is a workspace member whether or not a family is declared, and no member is implicit (CFP:77-110, CFP:144-162, moved from a derivation to evaluation); each message MUST name the package and every family concerned.

#### Scenario: Member in no family and not standalone

- **WHEN** the workspace has members `a`, `b` and `c`, and the only declared family lists `a` and `b`
- **THEN** evaluation of `checks.<system>` fails with a message naming `c` and stating that it is in no family and not standalone

#### Scenario: Member in two families

- **WHEN** `a` is listed in families `one` and `two`
- **THEN** evaluation fails with a message naming `a`, `one` and `two`

#### Scenario: Member listed twice in one family

- **WHEN** `a` is listed twice in `families.one.packages`
- **THEN** evaluation fails with a message naming `a` and `one`

#### Scenario: Standalone member also in a family

- **WHEN** `py-ext` is a key of `standalone` and is also listed in family `one`
- **THEN** evaluation fails with a message naming `py-ext`, `standalone` and `one`

#### Scenario: Stale family entry

- **WHEN** family `one` lists `gone`, which is not a workspace member
- **THEN** evaluation fails with a message naming `gone` and `one` and stating that it is not a workspace member

#### Scenario: Stale standalone entry with families declared

- **WHEN** `standalone.gone` is set, `gone` is not a workspace member, and a family is declared
- **THEN** evaluation fails with a message naming `gone` and `standalone`

#### Scenario: Stale standalone entry with no family declared

- **WHEN** `standalone.gone` is set, `gone` is not a workspace member, and no family is declared
- **THEN** evaluation fails with the same message, so the refusal does not depend on families existing

#### Scenario: A complete partition evaluates

- **WHEN** every member is in exactly one family or standalone, with the names the same as the workspace members' `[package].name`
- **THEN** evaluation of `checks.<system>` succeeds, and the same workspace with any one entry removed fails as in the scenarios above

#### Scenario: A path dependency that cargo would make an implicit member is refused

- **WHEN** a member depends by path on a crate under `workspaceRoot` that is not in `workspace.members` and not under `workspace.exclude`
- **THEN** evaluation fails with a message naming the crate and the depending member and stating that cargo treats it as an implicit workspace member

#### Scenario: Control arm, excluding it makes the dependency valid

- **WHEN** the same crate is added to `workspace.exclude`
- **THEN** evaluation succeeds, and the crate is in the closure of the depending member's family

#### Scenario: A feature names a workspace member that is not in the family's closure

- **WHEN** family `one` has `packages = [ "a" ]` and `features = [ "b/x" ]`, `b` is a workspace member of another family, and `b` is not a path dependency of `a`
- **THEN** evaluation fails with a message naming `b`, `one` and the entry `b/x`

#### Scenario: A feature of a path dependency is accepted

- **WHEN** family `one` has `packages = [ "a" ]` and `features = [ "core/x" ]`, and `core` is a path dependency of `a`
- **THEN** evaluation succeeds, because the `pkg/feat` form names a dependency's feature

#### Scenario: A feature that does not exist fails at cargo, not at evaluation

- **WHEN** family `one` has `features = [ "a/nope" ]` and `a` has no feature `nope`
- **THEN** evaluation succeeds, and building `rust-clippy-one` fails with cargo's own message about the unknown feature, because whether a dependency's feature exists needs the resolved lock

### Requirement: The dev loop and the checks share one definition

The module SHALL generate, from the same value that builds the checks, a `just` recipe `cargo-family <name> *CMD` and a `cargo-family-list` recipe, so a developer's invocation of a family and the check's cannot disagree; `cargo-family` MUST accept a family or standalone name, refuse any other name, and never run an unscoped cargo build.

#### Scenario: The recipe argv equals the check argv

- **WHEN** family `one` is declared with `packages = [ "a" "b" ]` and `features = [ "a/x" ]`
- **THEN** the argv text in the generated `cargo-family` recipe for `one`, `jackpkgs.outputs.rustFamilies.one.args` and the selection in the command line of `rust-clippy-one` are the same list of strings

#### Scenario: Family arguments precede a double dash

- **WHEN** the generated recipe is run as `just cargo-family one test -- --nocapture` with `cargo` replaced by a command that prints its arguments
- **THEN** the printed arguments are `test -p a -p b --features a/x -- --nocapture`

#### Scenario: Extra cargo flags are passed through

- **WHEN** the generated recipe is run as `just cargo-family one test --ignore-rust-version -- --nocapture` with `cargo` replaced by a command that prints its arguments
- **THEN** the printed arguments are `test -p a -p b --features a/x --ignore-rust-version -- --nocapture`

#### Scenario: A standalone name is accepted

- **WHEN** `py-ext` is standalone and the recipe is run as `just cargo-family py-ext build` with `cargo` replaced by a command that prints its arguments
- **THEN** the printed arguments are `build -p py-ext`

#### Scenario: Unknown name refuses and runs nothing

- **WHEN** the generated recipe is run as `just cargo-family nope build` with `cargo` replaced by a command that records that it was called
- **THEN** the recipe exits non-zero, the message lists the declared family names, the standalone names, and `workspace` where it is implicit, and the recorded-call file is absent

#### Scenario: List names the families

- **WHEN** families `b` and `a` are declared and `just cargo-family-list` is run
- **THEN** it prints `a` and `b`, one per line, and nothing else

#### Scenario: No families still has a recipe

- **WHEN** no family is declared
- **THEN** `just cargo-family-list` prints `workspace`, and `just cargo-family workspace build` passes `--workspace` plus the implicit `--exclude` arguments to cargo

### Requirement: A family's source is the closure of its packages plus stubs

Each family's checks SHALL build from a source holding in full the directories of its packages and their transitive path dependencies, the declared `extraSources` and the `extraSourceDirs` of `rust-checks`, minus `noiseNames` files, plus manifest-only stubs with dummy targets for every other crate cargo loads; an edit outside the closure MUST NOT re-key the family. Root manifest and `Cargo.lock` are always present.

#### Scenario: Editing an unrelated crate leaves the family unchanged

- **WHEN** families `fa = [ a ]` and `fb = [ b ]` are declared, `a` depends on path crate `core`, `b` has no path dependencies, and a `.rs` file of `b` is edited
- **THEN** the `drvPath` of `rust-clippy-fa` and `rust-test-fa` is unchanged and the `drvPath` of `rust-clippy-fb` differs

#### Scenario: Cargo still loads the workspace from an out-of-closure stub

- **WHEN** the source of family `fa` from the previous scenario is built and `cargo metadata --locked --offline` runs over it with the module's vendor tree
- **THEN** it succeeds, lists `b` as a workspace member, and the file `b/src/lib.rs` in that source is a dummy rather than `b`'s real file

#### Scenario: Stubs cover what a manifest names and what cargo discovers

- **WHEN** an out-of-closure member has an auto-discovered `src/main.rs` and `src/bin/tool.rs`, an explicit `[[bin]] path = "cli/main.rs"`, and a `build.rs`
- **THEN** `cargo metadata --locked --offline` over the family source succeeds, and each of those paths exists in it as a dummy target (zeus U:295-297; periscope's stub workspace, A361:1627-1672)

#### Scenario: A patch path crate that is not a member is present as a stub

- **WHEN** the root manifest has `[patch.crates-io] foo = { path = "patches/foo" }`, `patches/foo` is not a workspace member, and `cargo metadata --locked --offline` runs over a family source
- **THEN** it succeeds, `patches/foo/Cargo.toml` is present with a dummy target, and editing a `.rs` file of `patches/foo` leaves the `drvPath` of every check unchanged

#### Scenario: Control arm, extraSourceDirs supplies a patch crate in full

- **WHEN** `patches/foo` is listed in the `extraSourceDirs` of `rust-checks` and a `.rs` file of it is edited
- **THEN** its real files are in every family source and the `drvPath` of every family check changes

#### Scenario: An excluded path dependency is a stub unless it is in the closure

- **WHEN** a crate listed in `workspace.exclude` is a path dependency of `b` but not of `a`
- **THEN** it is present in the source of `fa` as a manifest with a dummy target, and in the source of `fb` in full

#### Scenario: Editing a path dependency re-keys its dependents

- **WHEN** a `.rs` file of `core` is edited
- **THEN** the `drvPath` of `rust-clippy-fa` and `rust-test-fa` changes, and the `drvPath` of `rust-clippy-fb` is unchanged

#### Scenario: A dev-dependency by path is in the closure

- **WHEN** `a` has `[dev-dependencies] testkit = { path = "../testkit" }` and a `.rs` file of `testkit` is edited
- **THEN** the `drvPath` of `rust-test-fa` changes

#### Scenario: A workspace-inherited path dependency is in the closure

- **WHEN** `a` declares `core = { workspace = true }` and the root `[workspace.dependencies]` declares `core = { path = "crates/core" }`, and a `.rs` file of `crates/core` is edited
- **THEN** the `drvPath` of `rust-clippy-fa` changes

#### Scenario: A path dependency on a non-member directory is in the closure

- **WHEN** `a` depends by path on a crate under `workspaceRoot` that is listed in `workspace.exclude`, and a `.rs` file of that crate is edited
- **THEN** the `drvPath` of `rust-clippy-fa` changes

#### Scenario: noiseNames files do not re-key

- **WHEN** a `CHANGELOG.md` inside a closure directory is edited
- **THEN** the `drvPath` of every check of that family is unchanged

#### Scenario: A manifest edit outside the closure re-keys, a source edit does not

- **WHEN** the `Cargo.toml` of an out-of-closure member `b` is edited
- **THEN** the `drvPath` of `rust-clippy-fa` changes, because cargo loads that manifest, while an edit of a `.rs` file of `b` does not change it

#### Scenario: A path dependency outside the workspace root is refused

- **WHEN** a member declares `x = { path = "../../outside" }` where that directory lies outside `workspaceRoot`
- **THEN** evaluation fails with a message naming the member and the dependency path

#### Scenario: An extraSources key outside the closure is refused

- **WHEN** `families.fa.extraSources."crates/b"` is set and `crates/b` is not in `fa`'s closure
- **THEN** evaluation fails with a message naming `fa` and `crates/b`

#### Scenario: A file read outside the closure fails the build

- **WHEN** a package of `fa` has `include_str!("../../b/data.txt")` and `b` is not in `fa`'s closure, and the build runs in a sandbox
- **THEN** building `rust-clippy-fa` fails and the build log contains the missing file's path

#### Scenario: Control arm, extraSources restores the file

- **WHEN** the same workspace sets `families.fa.extraSources."crates/a" = [ "crates/b/data.txt" ]` (the declaration zeus makes for `#[path]` and `include_str!` of files outside the owning package, U:203)
- **THEN** building `rust-clippy-fa` succeeds

#### Scenario: Where the sandbox is off, enforcement is not claimed

- **WHEN** a consumer reads the description of `families.<name>.extraSources` in the generated options documentation
- **THEN** it states that a read outside the closure is refused only on a builder where the Nix sandbox is enabled, and that an unsandboxed builder (a Kueue pod, or a host with `sandbox = false`) does not refuse it

### Requirement: Third-party crates compile once per family and are shared

Each family SHALL have one third-party layer, a derivation that compiles the family's dependencies over the same stub workspace with the module's vendor tree and toolchain, and clippy and test MUST both consume it; profile, target selection, rustflags, env and features are one attrset passed to the layer and the checks, so they cannot diverge, and a first-party edit recompiles no third-party crate.

#### Scenario: A first-party edit leaves the layer unchanged

- **WHEN** a fixture family depends on a vendored third-party crate and a `.rs` file of a family package is edited
- **THEN** the `drvPath` of the family's layer (`jackpkgs.outputs.rustFamilies.<name>.depsLayer`) is unchanged and the `drvPath` of the family's clippy check changes

#### Scenario: A Cargo.lock or manifest change re-keys the layer

- **WHEN** `Cargo.lock` differs in any byte, or the `Cargo.toml` of a member in the family source changes
- **THEN** the `drvPath` of the layer changes

#### Scenario: Clippy and test use the same layer

- **WHEN** both gates are enabled for family `one`
- **THEN** the layer's `drvPath` appears in the input derivations of both `rust-clippy-one` and `rust-test-one`

#### Scenario: Layer and checks receive identical profile, rustflags and env

- **WHEN** `jackpkgs.checks.rust.env.X = "1"` is set for the system
- **THEN** the layer, `rust-clippy-one` and `rust-test-one` all carry `X = "1"` in their derivation environment, and the profile and rustflags attributes of the layer equal those of the checks

#### Scenario: Clippy does not re-check the third-party crate

- **WHEN** the layer has been built and `rust-clippy-one` is then built
- **THEN** its log contains a `Checking` line for the first-party package and no `Checking` line for the vendored third-party crate (clippy prints `Checking`, not `Compiling`, for check units)

#### Scenario: Control arm, clippy without the layer checks the third-party crate

- **WHEN** the same clippy check is built with the layer disabled in the test harness
- **THEN** its log contains a `Checking` line for the vendored third-party crate, which shows the previous scenario can fail

#### Scenario: Test does not recompile the third-party crate

- **WHEN** the layer has been built and `rust-test-one` is then built
- **THEN** its log contains a `Compiling` line for the first-party package and none for the vendored third-party crate

#### Scenario: Control arm, test without the layer compiles the third-party crate

- **WHEN** the same test check is built with the layer disabled in the test harness
- **THEN** its log contains a `Compiling` line for the vendored third-party crate

#### Scenario: Arguments that change features or profile miss the layer and say so

- **WHEN** `jackpkgs.checks.rust.clippy.extraArgs = [ "--all-features" ]` is set on a fixture whose family package has an optional feature that enables a feature of the third-party crate
- **THEN** the clippy check passes, its log shows a `Checking` line for that third-party crate, and the descriptions of `clippy.extraArgs`, `test.extraArgs` and `lanes.<lane>.features` state that arguments changing features or profile (`--all-features`, `--release`) and lane features that reach a dependency miss the layer

### Requirement: Lanes run the same family with more inputs and guaranteed teardown

The module SHALL accept `families.<name>.lanes.<lane>` with `extraArgs`, `features`, `minTests` and per-system `nativeBuildInputs`, `env`, `preCheck` and `postCheck`, SHALL build `rust-test-<family>-<lane>` for each lane while `test.enable` is true, and the lane runner MUST run `postCheck` whenever `preCheck` was started, whether the tests passed or failed.

#### Scenario: Lane environment and inputs reach the tests

- **WHEN** family `one` has a lane `db` with `env.DB_HOST = "x"` and a `nativeBuildInputs` entry providing a program `fixture-tool`, and a test of the family asserts that `DB_HOST` is `x` and that `fixture-tool` is on `PATH`
- **THEN** building `checks.<system>.rust-test-one-db` succeeds, and the test check `rust-test-one` of the same family, which has no lane settings, does not receive them

#### Scenario: Lane environment and inputs do not reach the layer

- **WHEN** the lane `db` of family `one` changes its `env` or `nativeBuildInputs`
- **THEN** the `drvPath` of the family's layer is unchanged and the `drvPath` of `rust-test-one-db` changes

#### Scenario: Lane features and extra args select more tests

- **WHEN** the lane sets `features = [ "a/pg-tests" ]` and `extraArgs = [ "--test" "pg" ]`, and `a`'s `pg` test target has `required-features = [ "pg-tests" ]`
- **THEN** the generated command of `rust-test-one-db` is the family argv, then `--features a/pg-tests`, then `--test pg`, and the `pg` tests run in it and do not run in `rust-test-one`

#### Scenario: Setup runs before the tests and teardown after

- **WHEN** `preCheck` writes a marker file and `postCheck` records whether the marker still exists, and the tests pass
- **THEN** the tests observe the marker, `postCheck` ran after the tests, and the check succeeds

#### Scenario: Teardown runs when the tests fail

- **WHEN** a lane's `postCheck` prints `lane-teardown-ran` and the lane's tests contain a deliberately failing test
- **THEN** building the check fails, the build log shows the failing test name, and the log contains `lane-teardown-ran`

#### Scenario: A failing setup fails the check

- **WHEN** a lane's `preCheck` ends with `exit 1`
- **THEN** building the check fails, no test of that run starts, and the lane's `postCheck` still ran

#### Scenario: A failing teardown fails the check

- **WHEN** a lane's tests pass and its `postCheck` exits non-zero
- **THEN** building the check fails

#### Scenario: Per-system settings are resolved per system

- **WHEN** a lane's `nativeBuildInputs` is defined as a function of `pkgs` and the module is evaluated for two systems
- **THEN** each system's `rust-test-<family>-<lane>` carries the inputs from its own `pkgs`, with no system-independent `extraArgs` workaround

#### Scenario: A lane has the test floor

- **WHEN** a lane selects no tests that pass, with its `minTests` left at the default
- **THEN** building the lane check fails with the floor message of the test floor requirement, and a lane `minTests = 2` over one passing test fails likewise

#### Scenario: Lane checks join the aggregate only while tests are enabled

- **WHEN** family `one` has a lane `db`, first with `jackpkgs.checks.rust.test.enable = true` and then with it false
- **THEN** the first evaluation has `rust-test-one-db` and building `rust-test` realises it, and the second has no attribute whose name starts with `rust-test`

#### Scenario: A lane feature naming a member outside the closure is refused

- **WHEN** a lane of family `one` sets `features = [ "b/x" ]` where `b` is a workspace member that is neither in family `one` nor a path dependency of its packages
- **THEN** evaluation fails with a message naming `b`, `one`, the lane and the entry

#### Scenario: Lane name collides with a family name

- **WHEN** family `a` has a lane `b` and a family `a-b` is also declared
- **THEN** evaluation fails with a message naming both and the check name `rust-test-a-b`

### Requirement: A test check that ran too few tests fails

A test check SHALL fail when fewer than `minTests` tests were reported passed across its test binaries and doctests, and its message MUST give the number run and the floor; `minTests` SHALL be a positive integer, defaulting to `jackpkgs.checks.rust.test.minTests` (default 1), so a floor of zero cannot be written (zeus's floor, U:623-640, A361:880-889).

#### Scenario: All tests gated off fails

- **WHEN** a package's only tests are under `#[cfg(feature = "t")]` and the family's `features` is `[ ]`
- **THEN** building `rust-test-<family>` fails, and the message states that 0 tests ran and `minTests` is 1

#### Scenario: Control arm, the feature restores the tests

- **WHEN** the family's `features` is `[ "<package>/t" ]` and the package has two tests under that feature
- **THEN** building `rust-test-<family>` succeeds

#### Scenario: minTests above the count fails

- **WHEN** a family's tests number two and `minTests = 3`
- **THEN** building `rust-test-<family>` fails and the message states that 2 tests ran and `minTests` is 3

#### Scenario: minTests at the count passes

- **WHEN** the same family has `minTests = 2`
- **THEN** building `rust-test-<family>` succeeds

#### Scenario: Doctests count

- **WHEN** a family's only tests are doctests, two of them, and `minTests = 2`
- **THEN** building `rust-test-<family>` succeeds

#### Scenario: A floor of zero cannot be written

- **WHEN** a consumer sets `families.<name>.minTests = 0` or `jackpkgs.checks.rust.test.minTests = 0`
- **THEN** evaluation fails with an option-type error at that option

#### Scenario: The implicit family and standalone checks have the floor

- **WHEN** no family is declared, `standalone.tool = { reason = "r"; }` names a member with no tests, and both gates are enabled
- **THEN** building `rust-test-tool` fails with the floor message, and building `rust-test` fails, while `check = false` on `tool` removes `rust-test-tool` and the failure

### Requirement: Build scripts and clippy lint tables are supported

A family's checks SHALL build and check a workspace whose first-party packages have a `build.rs` and whose manifests set `[lints.clippy]`, MUST honour those lint levels, and MUST pass the per-system `buildInputs`, `nativeBuildInputs` and `env` of `rust-checks` to the layer, clippy and test alike; zeus's per-unit generator refuses both (GEN:1217-1218, GEN:1001).

#### Scenario: First-party build script output is used by a test

- **WHEN** a fixture package has a `build.rs` that writes a file to `OUT_DIR` which the library includes with `include!(concat!(env!("OUT_DIR"), "/gen.rs"))`, and a test asserts the generated value
- **THEN** building `rust-clippy-<family>` and `rust-test-<family>` both succeed

#### Scenario: A clippy lint table is enforced

- **WHEN** a fixture package sets `[lints.clippy] needless_return = "deny"` and its source contains an explicit `return` as the last statement of a function
- **THEN** building `rust-clippy-<family>` fails and the log shows the `needless_return` diagnostic

#### Scenario: Control arm, the lint table is not ignored when the code is fixed

- **WHEN** the explicit `return` is removed
- **THEN** building `rust-clippy-<family>` succeeds

#### Scenario: A build script needs an environment variable

- **WHEN** a fixture `build.rs` fails unless `FIXTURE_TOOL_DIR` is set, and `jackpkgs.checks.rust.env.FIXTURE_TOOL_DIR` is set for the system
- **THEN** the family's clippy check and test check build, the layer's derivation environment carries `FIXTURE_TOOL_DIR`, and without that setting clippy and test fail with the build script's message

#### Scenario: A first-party build script is not frozen into the layer

- **WHEN** the `build.rs` of a family package is edited
- **THEN** the `drvPath` of the family's layer is unchanged and that of its clippy and test checks changes

### Requirement: Families are exposed read-only as an output

The module SHALL provide the read-only perSystem output `jackpkgs.outputs.rustFamilies` with one entry per family, each having exactly `args`, `source` and `depsLayer`, computed from values the checks already use and settable by no consumer, so a consumer with its own finer build (zeus) can reuse the split without a second definition.

#### Scenario: Entry shape is exactly the three attributes

- **WHEN** a consumer evaluates `builtins.attrNames jackpkgs.outputs.rustFamilies.one`
- **THEN** the result is `[ "args" "depsLayer" "source" ]`

#### Scenario: The output equals what the checks use

- **WHEN** a consumer reads `rustFamilies.one.source` and `rustFamilies.one.depsLayer`
- **THEN** the source is the store path from which `rust-clippy-one` builds, and the layer's `drvPath` appears in the input derivations of `rust-clippy-one`

#### Scenario: The output cannot be written

- **WHEN** a consumer sets `jackpkgs.outputs.rustFamilies.one.args = [ ]`
- **THEN** evaluation fails with the read-only option error for that path

#### Scenario: Standalone members have no entry

- **WHEN** `py-ext` is in `standalone`
- **THEN** `builtins.attrNames jackpkgs.outputs.rustFamilies` does not include `py-ext`, and no argv of any entry selects `py-ext` except as `--exclude py-ext`

#### Scenario: Implicit family is exposed when none is declared

- **WHEN** no family is declared
- **THEN** `builtins.attrNames jackpkgs.outputs.rustFamilies` is `[ "workspace" ]` and its `args` contain `--workspace`
