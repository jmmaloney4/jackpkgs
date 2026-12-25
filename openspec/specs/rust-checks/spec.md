# rust-checks Specification

## Purpose

What `nix flake check` does for a workspace that enables `jackpkgs.rust`: the clippy and test gates, agreement between member `rust-version` and the toolchain, source re-keying, and refusal of illegal configurations. Reasons: ADR-058.

## Requirements

### Requirement: Clippy gate

The `rust-clippy` check SHALL fail `nix flake check` when `cargo clippy --workspace` reports an error, or a warning while `jackpkgs.checks.rust.clippy.denyWarnings` is true, and it MUST be present whenever `jackpkgs.checks.rust.enable` is true (which defaults to `jackpkgs.rust.enable`) and absent when it is false.

#### Scenario: Clippy warning fails the check

- **WHEN** a workspace member contains code that triggers a clippy warning and `jackpkgs.checks.rust.clippy.denyWarnings` is left at its default
- **THEN** building `checks.<system>.rust-clippy` fails and the build log shows the clippy diagnostic

#### Scenario: Same workspace without the warning passes

- **WHEN** the offending code is corrected so clippy reports nothing, with every option left at its default
- **THEN** building `checks.<system>.rust-clippy` succeeds

#### Scenario: Warnings allowed when denyWarnings is false

- **WHEN** the warning-triggering workspace is checked with `jackpkgs.checks.rust.clippy.denyWarnings = false`
- **THEN** `checks.<system>.rust-clippy` builds successfully

#### Scenario: A clippy error still fails when denyWarnings is false

- **WHEN** `jackpkgs.checks.rust.clippy.denyWarnings = false` and a workspace member contains code that clippy reports at deny level (an error, not a warning)
- **THEN** building `checks.<system>.rust-clippy` fails

#### Scenario: Enabled by default

- **WHEN** a consumer sets `jackpkgs.rust.enable = true` and sets nothing under `jackpkgs.checks.rust`
- **THEN** `checks.<system>.rust-clippy` exists

#### Scenario: Clippy can be turned off

- **WHEN** a consumer sets `jackpkgs.rust.enable = true` and `jackpkgs.checks.rust.clippy.enable = false`
- **THEN** no `rust-clippy` attribute exists under `checks.<system>`

#### Scenario: clippy extraArgs are spliced before the deny tail

- **WHEN** `jackpkgs.checks.rust.clippy.extraArgs = [ "--exclude" "noisy-crate" ]` and `noisy-crate` is the only member containing a clippy warning
- **THEN** building `checks.<system>.rust-clippy` succeeds, and the generated command line contains the extra arguments before the `--` that precedes `-D warnings`

### Requirement: Test gate

The `rust-test` check SHALL run `cargo test --workspace` and fail `nix flake check` when any test fails, and it MUST be absent unless `jackpkgs.checks.rust.test.enable` is set to true.

#### Scenario: Off by default

- **WHEN** a consumer sets `jackpkgs.rust.enable = true` and does not set `jackpkgs.checks.rust.test.enable`
- **THEN** no `rust-test` attribute exists under `checks.<system>`

#### Scenario: Enabling test produces the check

- **WHEN** a consumer sets `jackpkgs.rust.enable = true` and `jackpkgs.checks.rust.test.enable = true`
- **THEN** `checks.<system>.rust-test` exists

#### Scenario: Failing test fails the check

- **WHEN** `jackpkgs.checks.rust.test.enable = true` and a workspace member contains a deliberately panicking test
- **THEN** building `checks.<system>.rust-test` fails and the build log shows the failing test name

#### Scenario: Same workspace without the failing test passes

- **WHEN** `jackpkgs.checks.rust.test.enable = true` and the deliberately panicking test is removed from the workspace
- **THEN** building `checks.<system>.rust-test` succeeds

#### Scenario: test extraArgs can skip a test

- **WHEN** `jackpkgs.checks.rust.test.enable = true`, a workspace member contains a deliberately panicking test named `net_connects`, and `jackpkgs.checks.rust.test.extraArgs = [ "--" "--skip" "net_connects" ]`
- **THEN** building `checks.<system>.rust-test` succeeds, and without the `extraArgs` the same workspace makes it fail

#### Scenario: test extraArgs are appended last

- **WHEN** `jackpkgs.checks.rust.test.extraArgs = [ "--" "--skip" "x" ]`
- **THEN** the generated cargo command line ends with those arguments in that order, after `--workspace`

### Requirement: Formatting is not duplicated

The module SHALL NOT define a Rust formatting check under `checks.<system>` and MUST NOT change any `treefmt.programs.rustfmt` setting, so that formatting stays gated only by `checks.treefmt` from the `fmt` module.

#### Scenario: No rust-fmt attribute

- **WHEN** a consumer sets `jackpkgs.rust.enable = true` with every other option at its default, and again with `jackpkgs.checks.rust.test.enable = true`
- **THEN** no attribute whose name starts with `rust-fmt` exists under `checks.<system>` in either evaluation

#### Scenario: treefmt check remains

- **WHEN** a consumer imports `flakeModules.fmt` and `flakeModules.rust` and sets `jackpkgs.rust.enable = true`
- **THEN** `checks.<system>.treefmt` exists, and `treefmt.programs.rustfmt.enable` is true with the `edition` value it has when `flakeModules.rust` is not imported

#### Scenario: Rust module does not alter rustfmt settings

- **WHEN** a consumer sets `treefmt.programs.rustfmt.edition = "2021"` alongside `jackpkgs.rust.enable = true`
- **THEN** the evaluated `treefmt.programs.rustfmt.edition` is `"2021"` with no conflicting definition from the Rust module

### Requirement: Toolchain satisfies the manifest

The module SHALL fail evaluation when any workspace member's effective `rust-version`, honouring `rust-version.workspace = true` inheritance from the root `[workspace.package]`, is newer than the version of `jackpkgs.rust.toolchain`'s rustc, and the checks MUST NOT pass `--ignore-rust-version` to cargo.

#### Scenario: Member rust-version above the toolchain

- **WHEN** a member `crate-a` declares `rust-version = "9.0"` and the selected toolchain's rustc is older than 9.0
- **THEN** evaluation of `checks.<system>` fails with a message naming `crate-a`, the declared `9.0`, the toolchain's rustc version, and `jackpkgs.rust.toolchain`

#### Scenario: Inherited rust-version above the toolchain

- **WHEN** the root `[workspace.package]` declares `rust-version = "9.0"`, a member `crate-b` sets `rust-version.workspace = true`, and the toolchain's rustc is older than 9.0
- **THEN** evaluation fails with a message naming `crate-b`, `9.0`, the toolchain version, and `jackpkgs.rust.toolchain`

#### Scenario: Root rust-version not inherited does not apply

- **WHEN** the root `[workspace.package]` declares `rust-version = "9.0"` and no member writes `rust-version.workspace = true` or its own `rust-version`
- **THEN** evaluation succeeds

#### Scenario: Maximum over members decides

- **WHEN** one member declares a `rust-version` the toolchain satisfies and another declares one above it
- **THEN** evaluation fails and the message names the member whose `rust-version` is above the toolchain, not the satisfied one

#### Scenario: The compiler version is a release version

- **WHEN** a consumer leaves `jackpkgs.rust.toolchain` at its default (fenix stable)
- **THEN** `jackpkgs.rust.toolchain.rustcVersion` evaluates to a release version `X.Y.Z` and not to the toolchain's release date, so a member `rust-version` is compared with a compiler version

#### Scenario: An unknown compiler version skips the evaluation guard

- **WHEN** `jackpkgs.rust.toolchain.rustcVersion = null` and a member declares `rust-version = "9.0"`
- **THEN** evaluation succeeds, and the check commands still contain no `--ignore-rust-version` argument, so cargo refuses the build

#### Scenario: Satisfied or undeclared rust-version

- **WHEN** every member's effective `rust-version` is less than or equal to the toolchain's rustc version, or no member declares one
- **THEN** evaluation succeeds, and the generated clippy and test command lines contain no `--ignore-rust-version` argument

### Requirement: Cargo never fetches

The checks SHALL run cargo with `--offline` against the shared vendored dependency tree built from `Cargo.lock`, so that cargo never fetches a crate, and the module MUST NOT promise network isolation of the code under test.

#### Scenario: Dependencies come from the vendor tree

- **WHEN** `checks.<system>.rust-clippy` is built with the network unreachable on a workspace whose dependencies are all in `Cargo.lock`
- **THEN** the build succeeds, and the check's inputs include the same vendored tree (`packages.<system>.cargo-vendor-dir`) the crate packages and the devshell use

#### Scenario: Generated commands are offline

- **WHEN** the clippy and test commands are generated
- **THEN** each contains `--offline`

#### Scenario: Missing Cargo.lock fails evaluation for check outputs

- **WHEN** `jackpkgs.rust.enable = true` and the workspace root has no `Cargo.lock`
- **THEN** evaluating `checks.<system>.rust-clippy` fails with the same missing-lock error that evaluating the package outputs gives

#### Scenario: Network-dependent test fails where the sandbox blocks the network

- **WHEN** `jackpkgs.checks.rust.test.enable = true` and a test opens a network connection, on a host whose Nix sandbox blocks the network
- **THEN** that test fails in `rust-test`, and `jackpkgs.checks.rust.test.extraArgs = [ "--" "--skip" "<name>" ]` makes the check pass

### Requirement: Enablement and option home

The module SHALL declare `jackpkgs.checks.rust.enable` defaulting to the value of `jackpkgs.rust.enable`, MUST refuse evaluation when it is true while `jackpkgs.rust.enable` is false, MUST expose no Rust check when it is false, and MUST NOT depend on `jackpkgs.checks.enable`.

#### Scenario: Default follows the Rust module

- **WHEN** `jackpkgs.rust.enable = true` and `jackpkgs.checks.rust.enable` is not set
- **THEN** `jackpkgs.checks.rust.enable` evaluates to true; and with `jackpkgs.rust.enable = false` it evaluates to false

#### Scenario: Master switch removes the Rust checks

- **WHEN** `jackpkgs.rust.enable = true` and `jackpkgs.checks.rust.enable = false`
- **THEN** evaluation succeeds and no `rust-clippy` or `rust-test` attribute exists under `checks.<system>`

#### Scenario: Checks enabled without the Rust module

- **WHEN** `jackpkgs.checks.rust.enable = true` and `jackpkgs.rust.enable = false`
- **THEN** evaluating `checks.<system>` (as `nix flake check` or `nix flake show` does) fails with a message that names `jackpkgs.rust.enable` as the fix

#### Scenario: Independent of jackpkgs.checks.enable

- **WHEN** `jackpkgs.rust.enable = true`, `flakeModules.checks` is not imported, and `flakeModules.rust` is imported on its own
- **THEN** evaluation succeeds and `checks.<system>.rust-clippy` exists

#### Scenario: Rust checks stay on when checks.enable is false

- **WHEN** `flakeModules.checks` is imported, `jackpkgs.checks.enable = false` and `jackpkgs.rust.enable = true`
- **THEN** `checks.<system>.rust-clippy` exists

#### Scenario: Old clippy option paths keep working

- **WHEN** a consumer sets `jackpkgs.rust.clippy.enable`, `jackpkgs.rust.clippy.denyWarnings` or `jackpkgs.rust.clippy.noiseNames`
- **THEN** evaluation succeeds and the setting takes effect as the corresponding `jackpkgs.checks.rust.clippy.{enable,denyWarnings}` or `jackpkgs.checks.rust.noiseNames` value (an alias; flake-parts offers no warning), and setting both the old and the new path to different values is an evaluation error from the module system

### Requirement: Check outputs and source cut

The module SHALL expose its checks under the fixed names `rust-clippy` and `rust-test`, and each check's source MUST be the allowlist of the root `Cargo.toml` and `Cargo.lock`, the member directories excluding files named in `jackpkgs.checks.rust.noiseNames`, the `extraSourceDirs`, and the directories leading to them.

#### Scenario: Output names are fixed

- **WHEN** `jackpkgs.rust.enable = true` and `jackpkgs.checks.rust.test.enable = true`, whatever the number of workspace members
- **THEN** the Rust checks under `checks.<system>` are exactly `rust-clippy` and `rust-test`

#### Scenario: Noise file edit does not re-key

- **WHEN** a `CHANGELOG.md` inside a member directory is edited, with `noiseNames` at its default
- **THEN** the `drvPath` of `checks.<system>.rust-clippy` and of `checks.<system>.rust-test` are each equal before and after the edit

#### Scenario: Source edit re-keys (control)

- **WHEN** a `.rs` file inside a member directory is edited
- **THEN** the `drvPath` of `checks.<system>.rust-clippy` and of `checks.<system>.rust-test` each differ from before the edit

#### Scenario: noiseNames is shared and configurable

- **WHEN** `jackpkgs.checks.rust.noiseNames = [ "NOTES.md" ]` and a `CHANGELOG.md` inside a member directory is edited
- **THEN** both `drvPath` values change, and editing a `NOTES.md` instead leaves both unchanged
