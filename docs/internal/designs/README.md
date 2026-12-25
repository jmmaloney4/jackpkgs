# Architecture Decision Records (ADRs)

This directory contains Architecture Decision Records for `jackpkgs`.

## Purpose

ADRs document significant decisions and their rationale. They:

- Capture context, constraints, and the chosen approach
- Improve maintainability by explaining “why” behind designs
- Enable collaboration and continuity over time

## Location

All ADRs live in `docs/internal/designs/`.

## Naming Convention

Files are zero-padded and kebab-cased:

- `000-adr-template.md` — canonical template for new ADRs
- `001-some-decision.md`, `002-another-decision.md`, ...

## Status Values

Use one of the following in each ADR:

- Proposed
- Accepted
- Amended
- Superseded
- Deprecated
- Rejected

If an ADR is superseded, add cross-links in both directions.

## Process

1. Draft: copy `000-adr-template.md` to the next number and fill it in
2. Review: share for feedback; iterate until there’s consensus
3. Decide: set status to Accepted (or Rejected)
4. Implement: reference the ADR in PRs/issues
5. Evolve: when revisiting, write a new ADR and mark the old one Superseded

## Authoring Tips

- Prefer bullets over long prose; be explicit and concise
- Document trade-offs, not just the happy path
- Link to related PRs, issues, and prior ADRs
- Use MUST/SHOULD language for normative statements (RFC 2119)

## Index

| #   | Title                                                                                                                        | Status     |
| --- | ---------------------------------------------------------------------------------------------------------------------------- | ---------- |
| 031 | [Notebook Quality Gates via nbqa and jupytext](031-notebook-quality-gates-via-nbqa.md)                                       | Accepted   |
| 036 | [Unified `just cut` Release Recipe](036-cut-release-recipe.md)                                                               | Accepted   |
| 037 | [Bump Python Default Interpreter to 3.14](037-python-314-default-interpreter.md)                                             | Accepted   |
| 038 | [mkHelmChartFromGitHub Helper](038-mk-helm-chart-from-github.md)                                                             | Accepted   |
| 039 | [Shellcheck for Generated Pre-commit Hook Scripts](039-shellcheck-pre-commit-hooks.md)                                       | Accepted   |
| 040 | [Converge Node Workspace Runtime Setup Across `checks` and `pre-commit`](040-node-workspace-runtime-convergence.md)          | Proposed   |
| 041 | [Python Monorepo Type-Check Path Derivation](041-python-monorepo-typecheck-path-derivation.md)                               | Proposed   |
| 042 | [Selective Dependency Groups for Python Environments](042-python-selective-dependency-groups.md)                             | Proposed   |
| 043 | [Standard Lightweight LSP Servers via jackpkgs.lsp](043-standard-lightweight-lsp-servers-via-jackpkgs-lsp.md)                | Proposed   |
| 044 | [Isolated uv2nix Python Environment Helper](044-isolated-uv2nix-env-helper.md)                                               | Accepted   |
| 045 | [Explicit check-environment selection for Python checks](045-explicit-check-environment-selection.md)                        | Accepted   |
| 046 | [Remove mypy; ty becomes the sole type checker](046-remove-mypy-ty-sole-typechecker.md)                                      | Accepted   |
| 047 | [Strip workspace symlinks from the captured `node_modules` tree](047-strip-workspace-symlinks-from-captured-node-modules.md) | Proposed   |
| 048 | [Secondary uv Workspaces via `jackpkgs.python.extraWorkspaces`](048-python-extra-workspaces.md)                              | Proposed   |
| 049 | [`jackpkgs.lean` — Nix-built Lean 4 environments for multiple checkouts](049-lean-toolchain-module.md)                       | Proposed   |
| 050 | [Patching Nixpkgs Packages In Place](050-patching-nixpkgs-packages-in-place.md)                                              | Deprecated |
| 051 | [Shared NixOS / nix-darwin / Home Manager Module Conventions](051-shared-nixos-darwin-home-manager-module-conventions.md)    | Accepted   |
| 052 | [Lake Builds with Nix-Provided Precompiled Dependencies](052-lake-builds-with-nix-prebuilt-dependencies.md)                  | Proposed   |
| 053 | [`jackpkgs.rust` — cargo workspace builds with one shared vendor tree](053-rust-flake-module.md)                             | Proposed   |
| 055 | [Github Packages Auth](055-github-packages-auth.md)                                                                          | Proposed   |
| 056 | [Multi-Project TypeScript Lint in `just lint`](056-multi-project-typescript-lint.md)                                         | Proposed   |
| 057 | [Nixpkgs Package Override Pattern for Critical Tools](057-nixpkgs-package-override-pattern.md)                               | Accepted   |
| 058 | [`jackpkgs.checks.rust` — clippy and test gates, one derivation per check](058-rust-checks.md)                               | Accepted   |

## Template

Start from `000-adr-template.md` for all new ADRs.
