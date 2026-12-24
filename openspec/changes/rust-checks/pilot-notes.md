# Pilot notes: OpenSpec in jackpkgs

Written 2026-12-23 while using OpenSpec to design #374. Feedback for design 054
(`docs/internal/designs/054-openspec-flake-module.md`) and for the question
"should jackpkgs keep it". This file is not part of the capability spec; the
CLI ignores it.

## What was done

- `openspec/config.yaml`: `schema: spec-driven`, a short `context` and
  `rules`, no presets.
- `flake.nix`: `jackpkgs.openspec.enable = true;`. jackpkgs already imports
  `all.nix`, which includes the module, so that one line is the whole wiring.
- One change, `openspec/changes/rust-checks/`: proposal, design, spec delta,
  tasks.

## Evidence (what was and was not run)

- `openspec validate --all --strict` with the real CLI 2.4.2 (installed with npm
  into a scratch directory, hermetic `HOME`/`XDG_*`): `change/rust-checks`
  passes.
- `nix eval .#checks.x86_64-linux.openspec-validate.drvPath` succeeds, so the
  check exists in `checks` and the module's `config.yaml` assertion holds.
- The check **build** (the script's negative controls) was not run locally:
  itachi runs no nix builds. It runs in the PR's `nix` workflow; the result is
  on the PR, not here.

## What worked

- Enabling is one line plus one file. The module's defaults (`root` =
  project root, no presets) needed no thought.
- The check's source is only `openspec/`, so the design work does not re-key
  any other check.
- The spec format forced the design to state each requirement as something a
  consumer observes in `nix flake check` or at evaluation, with a scenario that
  can fail. Writing "what fails, and where" per invalid state paid off: it made
  the defense-tier list in `design.md` concrete.
- `--strict` caught nothing here, which is the point of the negative controls:
  the check is only worth running if it can refuse, and the module proves that
  on every build.

## What was awkward

- **No local way to run the exact check without a nix build.** The module puts
  the CLI in the devshell, but a fresh worktree has not run direnv, and on a
  host that bans nix builds (itachi) the CLI had to be fetched with npm to get
  a signal before pushing. A documented `nix run .#openspec -- validate --all --strict` (or a `jackpkgs.outputs` app) would close that. Fog for design 054,
  not built here.
- **`openspec/` must be a real directory in the sandbox source.** The check's
  source filter keeps `openspec` and `openspec/**` only. Zeus keeps its specs
  at `docs/openspec` and exposes `openspec` as a symlink to it. From reading
  `lib/openspec-check.nix` (`mkSource`), that symlink would reach the sandbox
  dangling, because `docs/openspec` is filtered out. Not tested; if a consumer
  wants specs elsewhere, `root` cannot express it (it names the parent of
  `openspec/`, not the directory). Worth a decision in 054 before zeus migrates
  off its own copy of the script.
- **Rules in `config.yaml` are advisory.** Nothing checks that a requirement
  follows `rules.specs`, so they only help an agent that reads them. Fine, but
  say so in the README so consumers do not expect enforcement.
- **A design that is an ADR and a change at once.** jackpkgs keeps ADRs in
  `docs/internal/designs/`. The OpenSpec `design.md` here holds the two designs
  and the decision; the ADR (task 1.9) would repeat them. Zeus's rule ("put a
  choice that is costly to reverse in an ADR and link it") is the right one and
  is copied into `config.yaml`; for this change the ADR should be written from
  `design.md` at accept time, not in parallel.
- **The format does not make you check what already exists.** The first draft
  of this change said "Modified Capabilities: None" and "nothing checks
  formatting". An adversarial review found that `checks.treefmt` already gates
  rustfmt by default, which dissolved the `rust-fmt` half of the design. The
  proposal template asks what the change adds, not what the repository already
  does about the same concern. The `rules.proposal` entry in `config.yaml` now
  says so; it is advisory, like all rules. A pilot lesson for design 054 and for
  zeus's rules: add "state what already covers this concern, with the file".
- **A negative from a weak instrument shipped as a decision.** The first
  revision said "no known consumer of `jackpkgs.rust.clippy.*`, so move it with
  no alias", resting on a GitHub code search that returned 0 hits. Reading
  seven's `nix/rust.nix` (done for the follow-up `rust-units` change) showed it
  sets `jackpkgs.rust.clippy.enable = false`. The search could not have shown a
  positive for an index that does not cover those repos, so it measured nothing
  (the same lesson as the treefmt miss above: enumerate the consumers by
  reading them). OpenSpec had no way to flag this; it validates format, not
  claims about other repositories.
- Needing both a `proposal.md` "Capabilities" section and spec deltas is
  ceremony for a single-capability change. It is cheap, and the validator
  insists on the deltas, so it was followed.

## Should jackpkgs keep it

Yes, as a dogfood, at low cost: the check adds one small derivation, the
`openspec/` tree is small, and jackpkgs is the module's only maintainer-side
consumer, so friction like the two items above surfaces here first. Keep it
on `main` only if changes that alter consumer-observable module behaviour
(option shapes, check names, refusals) keep going through it; a spec nobody
updates is worse than none. If after the #374 implementation lands the
`rust-checks` spec has not been kept true by the PR that changed behaviour,
drop `jackpkgs.openspec.enable` rather than let the spec drift.
