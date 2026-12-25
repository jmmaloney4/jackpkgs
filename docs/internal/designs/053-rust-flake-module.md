# ADR-053: `jackpkgs.rust` — cargo workspace builds with one shared vendor tree

## Status

Proposed (2026-12-02).

## Context

`cavinsresearch/zeus` builds a large cargo workspace with Nix and has, over
many incidents, settled the generic part of how:

- a fenix stable toolchain through `makeRustPlatform`, with nixpkgs'
  `cargoUseSystemLibs` turned off (nixpkgs 2074cc6 exports
  `AWS_LC_SYS_USE_SYSTEM=1` and friends into every build using the hook, so
  `aws-lc-sys >= 0.42` — anything linking rustls — refuses to build);
- a workspace source set derived from the root `Cargo.toml`, so adding a
  member needs no Nix edit;
- **one** vendored dependency tree shared by every crate, the clippy check and
  the devshell's bare `cargo`, so a local build and a Nix build compile the
  same sources (zeus#2668);
- per-crate `buildRustPackage` with `buildAndTestSubdir`;
- a clippy gate over a source with noise files filtered out.

The next consumer is `room-of-requirement/seven` (the ADR 042 permission
broker, seven#608), which has no Rust today. Copying zeus' `nix/rust.nix`
would copy 1100 lines of which the generic part is perhaps 150; the rest is
zeus-specific (a nautilus patch queue, maturin wheels, seeded third-party
builds, an eh-frame guard, clippy debt, a redis integration).

> The clippy options and the checks moved to `jackpkgs.checks.rust.*`, and a
> `rust-test` check was added: see [ADR-058](058-rust-checks.md).

## Decision

Add `modules/flake-parts/rust.nix` (`flakeModules.rust`, also in `default`),
backed by `lib/rust-workspace.nix` (pure helpers, tested directly).

Consumer interface, top level (`jackpkgs.rust`):

- `enable`, `workspaceRoot` (default `jackpkgs.projectRoot`),
  `extraSourceDirs`
- `crates.<name> = { subdir; pname; version; doCheck; extraArgs; }`
- `cargoLock.outputHashes`
- `clippy.{enable, denyWarnings, noiseNames}`
- `devshell.vendoredSources` = `"git"` (default) | `"all"` | `"off"`

Per-system: `jackpkgs.rust.toolchain.{cargo, rustc, clippy, rustfmt, rust-analyzer, rust-src}` (typed packages, defaulting to fenix stable).

Outputs: `packages.<name>`, `packages.cargo-vendor-dir`, `checks.rust-clippy`,
`jackpkgs.outputs.{rustPlatform, rustWorkspaceSrc, rustCargoDeps, rustDevShell}`, and the devshell fragment appended to
`jackpkgs.shell.inputsFrom`.

Rules the module enforces rather than documents:

- A crate whose `subdir` is not a workspace member fails evaluation (the
  assertion is attached to the `packages` attribute set, so `nix flake show`
  fails too, not only a build of that crate).
- Only virtual workspaces are accepted; `members` may be literal or a
  trailing `/*`. Other glob forms and a root `[package]` throw. A workspace the
  helper misunderstood would build the wrong sources and look healthy.
- A missing `Cargo.lock` throws. There is no `allowBuiltinFetchGit`: an
  unhashed git dependency fails evaluation.
- The devshell never overwrites a hand-written `.cargo/config.toml`; a
  `workspaceRoot` outside `projectRoot` cannot be mapped to a checkout path and
  throws unless `vendoredSources = "off"`.

Images are **not** part of this module. `container.nix` already builds
nix2container images from `perSystem` packages, so a consumer writes
`jackpkgs.images.images.<name>.packages = [config.packages.<crate>]` and an
`entrypoint`. A second image abstraction would be a wrapper as wide as what it
wraps.

Left in zeus (not extracted): the nautilus patch queue and its vendor-dir
patching, wheels/maturin/pyo3, the rust-units/seed machinery, per-crate test
coverage accounting, the eh-frame guard, clippy debt, redis integration, and
zeus' NAR-hash git source fetcher (`allowBuiltinFetchGit`-free, but specific
to GitHub tarballs; the module exposes `cargoLock.outputHashes` instead).

## Design it twice

**Design A (chosen): a flake-parts module over a derived workspace.** The
consumer names crates; the module derives members from the manifest, builds the
shared source/vendor tree, and wires packages, clippy and the devshell.
Interface: about nine options; hides the platform opt-out, the source cut, the
vendoring, the per-crate recipe and the devshell source replacement.

**Design B: a library of builders** (`jackpkgs.lib.rust.mkWorkspace { root; crates; } -> { packages, checks, devShell }`), with no module options. Smaller
to write and trivially usable outside flake-parts, and it matches how zeus
structures `nix/lib/`. Rejected: every consumer then re-does the wiring that
is the actual repeated part (merging into `packages`/`checks`, adding the
devshell to `jackpkgs.shell.inputsFrom`, choosing the toolchain per system),
and the devshell hook needs `flake-root` from the module system. The builder
library would be nearly as wide as the module and hide less.

Also considered inside A: **vendoring crates.io into the devshell by default**
(what the task sketch suggested). It gives byte-identical local builds, but
`cargo add` and `cargo update` cannot resolve new crates once crates.io is
replaced by a directory, which makes ordinary Rust development hostile.
crates.io is checksum-pinned by the lock; git dependencies are where the two
build paths can actually diverge (zeus' patch queue was the motivating case).
So the default replaces git sources only, and `"all"` is one option away.

Also considered: the toolchain as an opaque fenix channel set (`types.raw`)
versus a typed record of six packages. The record makes a wrong shape
unspellable at the option and lets a consumer override one component; chosen.

## Consequences

### Benefits

- seven and, later, zeus share one maintained implementation of the
  platform opt-out, the source cut and the vendor tree.
- Adding a workspace member needs no Nix edit; adding a crate package needs
  one line.
- The Nix build, clippy check and devshell cannot disagree about sources.

### Trade-offs

- The devshell writes a generated file into the checkout (`.cargo/config.toml`,
  must be gitignored) because cargo has no environment variable for source
  replacement. This is zeus' mechanism; it is marker-guarded and idempotent.
- Only virtual workspaces and simple globs: a deliberate narrowing, loud
  rather than guessed.
- `rust-analyzer` from fenix stable is a large closure on first use.

### Risks & Mitigations

- `extraArgs` can override `src`/`cargoDeps`, leaving the shared tree; the
  option description says so. Left expressible: a consumer with a real reason
  (a patched source) needs it, and a typed escape hatch would be an option per
  `buildRustPackage` argument.
- Cargo ignores a `[source]` table that does not match the lock, silently. The
  tables are derived from `Cargo.lock`, never written by hand, and
  `tests/rust-workspace.nix` pins the rendering.

## Implementation Plan

1. This PR: module, lib, nix-unit tests (members, refusal, shared vendor tree,
   hook shape), and `tests/fixtures/rust/workspace` built end to end by the
   `rust-fixture-*` flake checks (crate builds with `cargo test`, clippy, the
   binary, the devshell hook).
2. seven adopts it for the ADR 042 broker crate (seven#608).
3. Follow-up in zeus: replace `nix/lib/fenix-rust-platform.nix`,
   `nix/lib/workspace-members.nix` (generic half) and the vendor-dir/clippy
   plumbing in `nix/rust.nix` with `jackpkgs.rust`, keeping the nautilus,
   wheel and seed layers on top of `jackpkgs.outputs.rustPlatform` /
   `rustCargoDeps`. Not done here; it needs a hook for patching the vendor tree
   that this module does not yet expose (fog: named, not built).

## Related

- seven#608 (ADR 042 permission broker), zeus#2668, zeus#2856/#2857
- ADR-034 (devshell composition contract), `container.nix` (images)

______________________________________________________________________

Author: Claude
Date: 2026-12-02
