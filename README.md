# jackpkgs (flake)

Jack's Nix flake providing packages, overlays, reusable flake-parts modules, and NixOS / nix-darwin / Home Manager modules.

## TL;DR

- Add as a flake input: `jackpkgs = "github:jmmaloney4/jackpkgs"`.
- Use packages via `jackpkgs.packages.${system}` or `jackpkgs.overlays.default`.
- Import flake-parts modules from `inputs.jackpkgs.flakeModules` (`default` or named).
- Import host modules from `inputs.jackpkgs.{nixosModules,darwinModules,homeModules}`.

## Repo map

Consumer-facing flake outputs and the trees that feed them:

| Tree                                     | Flake output                                                                 |
| ---------------------------------------- | ---------------------------------------------------------------------------- |
| `modules/flake-parts/`                   | `flakeModules` (`default` plus named modules)                                |
| `modules/nixos/`, `modules/common/`      | `nixosModules`                                                               |
| `modules/nix-darwin/`, `modules/common/` | `darwinModules`                                                              |
| `modules/home-manager/`                  | `homeModules`                                                                |
| `pkgs/`                                  | `packages.<system>` (platform-filtered)                                      |
| `overlay.nix`                            | `overlays.default`                                                           |
| `templates/`                             | `templates.just`                                                             |
| `lib/`                                   | `lib` (flake-level) and per-system `jackpkgs.lib` via `flakeModules.default` |
| `tests/`                                 | this flake's own `checks` (not a consumer import)                            |

```mermaid
flowchart LR
  consumer["Consumer flake"]
  consumer -->|"imports = [ inputs.jackpkgs.flakeModules.default ]"| fp["flake-parts modules"]
  consumer -->|"overlays = [ inputs.jackpkgs.overlays.default ]"| nixpkgs["nixpkgs"]
  consumer -->|"nixosModules / darwinModules / homeModules"| hosts["NixOS / darwin / Home Manager"]
```

Detail by area is below: [input](#add-as-a-flake-input), [packages](#use-packages-flake-only) / [package list](#packages-available), [overlays](#overlays), [host modules](#nixos--nix-darwin--home-manager-modules), [flake-parts](#flake-parts-modules), [templates](#templates).

______________________________________________________________________

## Add as a flake input

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable"; # or your chosen channel
    jackpkgs.url = "github:jmmaloney4/jackpkgs";
  };
}
```

## Use packages (flake-only)

- Directly reference packages:

```nix
{
  outputs = { self, nixpkgs, jackpkgs, ... }:
  let
    system = "x86_64-linux"; # or aarch64-linux, aarch64-darwin, etc.
  in {
    packages.${system} = {
      inherit (jackpkgs.packages.${system}) biome tod; # example; not every attr exists on every system
    };

    # Or build one-off from CLI:
    # nix build .#codex-proxy
    # nix build github:jmmaloney4/jackpkgs#codex-proxy
  };
}
```

- Via overlay (for seamless `pkgs.<name>`):

```nix
{
  outputs = { self, nixpkgs, jackpkgs, ... }:
  let
    system = "x86_64-linux";
    pkgs = import nixpkgs {
      inherit system;
      overlays = [ jackpkgs.overlays.default ];
    };
  in {
    devShells.${system}.default = pkgs.mkShell {
      packages = [ pkgs.csharpier pkgs.codex-proxy pkgs.docfx pkgs.tod ];
    };
  };
}
```

______________________________________________________________________

## NixOS / nix-darwin / Home Manager modules

Module outputs under `inputs.jackpkgs.{nixosModules,darwinModules,homeModules}` (conventions: ADR-051):

```nix
# NixOS host (nixosConfigurations):
modules = [ inputs.jackpkgs.nixosModules.default ];        # every module below; each is inert until enabled
# nix-darwin host:
modules = [ inputs.jackpkgs.darwinModules.default ];       # or darwinModules.imessage-bridge / darwinModules.<common name> alone
# Home Manager:
modules = [ inputs.jackpkgs.homeModules.tod ];             # or homeModules.default for the whole tree
```

NixOS fleet modules (`nixosModules.<name>`, each gated on `jackpkgs.<name>.enable`): `agenix`, `attic`, `build-user`, `cache-target-pruner`, `claude-managed-settings`, `determinate`, `disks`, `docker`, `fonts`, `gnupg-agent`, `guest-user`, `nix`, `nixbuild`, `operator`, `packages`, `profile`, `repo-sync`, `ssh`, `tailscale`, `user`, `zenith`, `zsh`. Identity and topology values have no defaults — enabling a module without them fails at eval:

```nix
{
  jackpkgs.user = { enable = true; username = "alice"; };
  jackpkgs.nix = { enable = true; substituters.enable = true; };
  jackpkgs.ssh = { enable = true; authorizedKeys = [ "ssh-ed25519 AAAA…" ]; authorizedKeysUsers = [ "root" "alice" ]; };
  jackpkgs.attic = { enable = true; endpoint = "https://attic.example.ts.net"; pullCaches.mycache = "mycache:…="; };
  jackpkgs.tailscale.enable = true;
  jackpkgs.agenix.enable = true;       # imports agenix; secrets decrypt with /etc/ssh/ssh_host_ed25519_key (mkDefault)
  jackpkgs.determinate.enable = true;  # upstream determinate.enable defaults to true; jackpkgs gates it
}
```

`cache-target-pruner` deletes `CACHEDIR.TAG`-marked build caches (Cargo `target/`, uv, ...) under a user's `~/.cache`, but only when the root filesystem drops below 15% free (stopping at 20%), via a systemd timer. Required: `jackpkgs.cache-target-pruner.user` (declared in `users.users`). Thresholds are fixed. NixOS only.

`claude-managed-settings` installs Claude Code's file-based managed settings system-wide (`/etc/claude-code/managed-settings.json`, the pinned and audited message-timestamps hooks, and the statusline). `jackpkgs.claude-managed-settings.enable = true;` ships garden's vendored default payload (not policy-neutral: it sets `permissions.defaultMode = "auto"` and `skipAutoPermissionPrompt = true` for every user on the host); point `settingsFile` / `statuslineSource` at your own files to replace it (the settings JSON is `jq`-validated at build time, since invalid JSON stops Claude Code from starting). NixOS only.

`profile` is the fleet baseline: it `mkDefault`-enables `user`, `fonts`, `nix`, `attic`, `ssh` and `tailscale`, so a host on it must also wire their required values above (and on NixOS it imports Home Manager's NixOS module and sets the locale). The account modules create users: `operator` creates the account `jackpkgs.user.username` names and wires it to Home Manager, `build-user` and `guest-user` create the others.

`repo-sync` is a timer-driven service that commits agent-authored edits from a dedicated checkout (`repoPath`) to a branch of `repo` and keeps a PR to `baseBranch` open. It needs `user`, `repo` (`owner/name`), `repoPath`, `branch`, `paths` and `commitAuthor.{name,email}` (no defaults); `flattenSkillsDir`, `githubTokenEnvFile` and `onePassword.*` are optional. It is not covered by `profile`.

```nix
{
  jackpkgs.profile.enable = true;
  jackpkgs.operator = {
    enable = true;
    # Required and non-empty. Define home.stateVersion in one of them.
    home.modules = [ ({ ... }: {
      home.stateVersion = "26.05";
      jackpkgs.shell.enable = true;
      jackpkgs.git = { enable = true; userName = "Alice Example"; userEmail = "alice@example.com"; };
    }) ];
    # home.extraSpecialArgs = { inherit inputs; };  # `hostname` is always supplied
  };
  jackpkgs.build-user = { enable = true; username = "builder"; };
  jackpkgs.guest-user = { enable = true; username = "carol"; uid = 1002; authorizedKeys = [ "ssh-ed25519 AAAA…" ]; };
}
```

Home Manager modules (`homeModules.<name>`): `shell` (zsh, starship, zellij, direnv, eza, fzf, bat, ssh client; optional `localSshAgentSocket`; gated on `jackpkgs.shell.enable`), `git` (required `userName`/`userEmail`; optional `signing.{key,program}`), `jujutsu` (takes its identity from `jackpkgs.git`), `cargo`, `build-user`, `tod` (gated on `programs.tod.enable`, not `jackpkgs.tod.enable`). They need nothing from `specialArgs`. The operator module imports them into the account for you; standalone Home Manager users import `homeModules.default`. Heavy or personal pieces (nixvim, Claude Code, host-specific wiring) are consumer-side.

Garden's darwin-only `modules/darwin/` tree does not promote (ADR-051 Decision 5, amended 2026-09-25), so `imessage-bridge` is the only darwin-only module. The platform-agnostic modules (`attic`, `build-user`, `fonts`, `gnupg-agent`, `guest-user`, `nix`, `nixbuild`, `operator`, `packages`, `profile`, `ssh`, `tailscale`, `user`, `zsh`) are additionally exported as `darwinModules.<name>` (amended 2026-10-14). Those darwin exports are **not validated against a real nix-darwin evaluation** (jackpkgs has no nix-darwin input); they are only evaluated against stub option declarations in `tests/darwin-modules.nix`. `pkgs.homeManagerModules` (via the overlay) remains the legacy path.

______________________________________________________________________

## Flake-parts modules

This flake exposes reusable flake-parts modules under `inputs.jackpkgs.flakeModules` sourced from `modules/flake-parts/`. Named exports (`modules/flake-parts/default.nix`); `flake.flakeModule` is the same value as `flakeModules.default`:

- `default` — imports the full set in `modules/flake-parts/all.nix` (named modules below, plus `lib`, `project-root`, `nodejs`, and `checks`, which have no named `flakeModules.*` export).
- `pkgs` — provides `jackpkgs.pkgs` option for consumer-provided overlayed nixpkgs. Required for à la carte imports when using `jackpkgs.pkgs`.
- `fmt` — treefmt integration (Alejandra, Biome, Ruff, Rustfmt, Taplo, Yamlfmt, etc.).
- `just` — just-flake integration with curated recipes (direnv, infra, python, git, nix, nodejs). Also imports `gcp.nix` (options under `jackpkgs.gcp`; not a named flakeModule).
- `pre-commit` — pre-commit hooks (treefmt, nbstripout, ADR checks, author-gate, Python/TS/JS quality gates). Hook enables/args via `jackpkgs.checks`, packages via `jackpkgs.pre-commit`. The checks module is loaded only by `flakeModules.default` (there is no `flakeModules.checks` output).
- `author-gate` — `apps.author-gate` / `apps.git-bot-identity` and `just author-gate`. Git-history gate; not a pure flake check (store copies have no `.git`).
- `shell` — shared dev shell output to include via `inputsFrom` (`modules/flake-parts/devshell.nix`). Always carries `just`, kubelogin (`kubectl oidc-login`), and a `logcli` that logs in through Dex, using that name's own org connector, when pointed at one of the hosted Loki names (from `grafana-loki`, about 380 MiB). Set `jackpkgs.shell.lokiAddr` to choose the repo's `LOKI_ADDR`.
- `pulumi` — emits a `pulumi` devShell fragment (Pulumi CLI) for inclusion via `inputsFrom`, plus generated `preview`/`deploy` just recipes.
- `quarto` — emits a Quarto devShell fragment, with configurable Quarto and Python packages.
- `python` — opinionated Python environments via uv2nix; exposes env packages and a devShell fragment.
- `container` — Linux OCI images under `config.flake.images` (options under `jackpkgs.images`; file `container.nix`).
- `kubeconfig` — Pulumi-backed `just kubeconfig` recipe and `KUBECONFIG` devShell fragment.
- `lsp` — optional lightweight LSP servers on the composed devShell PATH.
- `lean` — Nix-built Lean 4 toolchains, dependency closures (with Nix-provided precompiled Mathlib) and sandboxed `lake build` packages; see [Lean projects](#lean-projects).
- `rust` — cargo workspace builds: fenix toolchain platform, one shared vendored dependency tree, per-crate packages, a clippy check and a devshell fragment; see [Rust workspaces](#rust-workspaces).
- `openspec` — opt-in `checks.openspec-validate` for a repo's `openspec/` directory, with OpenSpec presets validated offline; see [OpenSpec validation](#openspec-validation).

Loaded only via `flakeModules.default` (files exist; no named `flakeModules.<name>`):

- `lib` (`lib.nix`) — per-system `config.jackpkgs.lib`.
- `project-root` (`project-root.nix`) — `jackpkgs.projectRoot`.
- `nodejs` — `node_modules` via `fetchPnpmDeps` / `pnpmConfigHook`.
- `checks` — CI checks and quality-gate controls shared with pre-commit.

Imported by path from other flake-parts modules (files exist; no named `flakeModules.*` export):

- `just-features` (`modules/flake-parts/just-features.nix`) — declares `perSystem.jackpkgs.justFeatures` so contributor modules can register just-flake features without importing `just-flake.flakeModule` (avoids duplicate `just-flake` option declarations). Imported by path from `just.nix`, `lean-recipes.nix`, and `author-gate.nix`.
- `lean-recipes` (`modules/flake-parts/lean-recipes.nix`) — imported by `lean.nix`; registers `just lean-toolchain-fetch <version>` via `jackpkgs.justFeatures` to vendor Lean toolchain manifests into `pkgs/lean4-toolchains/`. Jackpkgs-maintainer recipe (intended for this repo's checkout; not a separate named flakeModule).

### Import (one-liner: everything)

```nix
flake-parts.lib.mkFlake { inherit inputs; } {
  systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
  imports = [ inputs.jackpkgs.flakeModules.default ];
}
```

### Import (a la carte)

```nix
flake-parts.lib.mkFlake { inherit inputs; } {
  systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
  imports = [
    inputs.jackpkgs.flakeModules.pkgs  # Required when using jackpkgs.pkgs with overlayed nixpkgs
    inputs.jackpkgs.flakeModules.fmt
    inputs.jackpkgs.flakeModules.just
    inputs.jackpkgs.flakeModules.pre-commit
    inputs.jackpkgs.flakeModules.shell
    inputs.jackpkgs.flakeModules.pulumi
    inputs.jackpkgs.flakeModules.quarto
    inputs.jackpkgs.flakeModules.python
    inputs.jackpkgs.flakeModules.author-gate
    inputs.jackpkgs.flakeModules.container
    inputs.jackpkgs.flakeModules.kubeconfig
    inputs.jackpkgs.flakeModules.lsp
    inputs.jackpkgs.flakeModules.lean
    inputs.jackpkgs.flakeModules.rust
    inputs.jackpkgs.flakeModules.openspec
  ];
}
```

Note: When importing modules a la carte, include `flakeModules.pkgs` if you want to set `jackpkgs.pkgs` to propagate overlayed nixpkgs. The `default` module includes it automatically.

`nodejs` and `checks` are not named flakeModules. Repos that need `jackpkgs.nodejs` or the shared quality-gate options should import `flakeModules.default` rather than assembling a la carte.

### Author gate

Reject `cursoragent@cursor.com` as **author or committer** on commits in `merge-base(origin/<default>, HEAD)..HEAD` (and at git-hook stages). Jack's address and other authors are ignored unless they use a blocked email.

**Run the CLIs** (from a git worktree):

```bash
nix run github:jmmaloney4/jackpkgs#author-gate
export GROKBOT_GIT_NAME='…' GROKBOT_GIT_EMAIL='…'
ident_exports="$(nix run github:jmmaloney4/jackpkgs#git-bot-identity)" || exit 1
[ -n "$ident_exports" ] || exit 1
eval "$ident_exports"
# or: nix run github:jmmaloney4/jackpkgs#git-bot-identity -- --exec -- git commit ...
# verify before commit: git var GIT_AUTHOR_IDENT && git var GIT_COMMITTER_IDENT
```

With `jackpkgs.author-gate.enable` (default `true` via `flakeModules.default` or `flakeModules.author-gate`): `just author-gate`, `nix run .#author-gate`, and `nix run .#git-bot-identity` (`apps.author-gate` / `apps.git-bot-identity`).

**Not a pure `nix flake check` gate:** Nix copies a flake into the store **without `.git`**, so a sandboxed check cannot read `git log` authors. Fleet merge is `nix flake check -L` in a worktree — that still builds those git-less copies. Enforcement is this worktree CLI plus git hooks (`commit-msg` / `post-commit` / `pre-push` via `jackpkgs.pre-commit.authorGate`, default enable `true`).

**Launch env for cloud agents** (set on the bot launch; also export `GIT_AUTHOR_*` / `GIT_COMMITTER_*` for one-shot commits):

```bash
export GROKBOT_GIT_NAME='bede (Personal Docs Writer)' GROKBOT_GIT_EMAIL='bede@bots.roomofrequirement.xyz' GIT_AUTHOR_NAME="$GROKBOT_GIT_NAME" GIT_AUTHOR_EMAIL="$GROKBOT_GIT_EMAIL" GIT_COMMITTER_NAME="$GROKBOT_GIT_NAME" GIT_COMMITTER_EMAIL="$GROKBOT_GIT_EMAIL"
```

Cavins bots: use `<name>@bots.cavinsresearch.io` for `GROKBOT_GIT_EMAIL`. Both `GROKBOT_GIT_NAME` and `GROKBOT_GIT_EMAIL` must be set in the launch environment; `git-bot-identity` does not infer identity from `Bot:` trailers or git history. On failure it exits non-zero with stderr only (no stdout exports). Cursor VMs often default to `cursoragent@cursor.com` when unset — set `GROKBOT_*` in the launch prompt and in **every** shell that commits, then run checked capture + `eval "$ident_exports"` (or use `--exec --`) so `GIT_AUTHOR_*` / `GIT_COMMITTER_*` apply to git subprocesses; verify `git var GIT_AUTHOR_IDENT` and `git var GIT_COMMITTER_IDENT` before committing. Exports are process-only (`.cursor/environment.json` `install` does not persist into later agent shells). It never writes `git config --local user.*` (worktrees share `.git/config`). Fleet doctrine: [jmmaloney4/garden#3115](https://github.com/jmmaloney4/garden/pull/3115).

**Consumer adoption** (after bumping `inputs.jackpkgs`):

1. Keep `flakeModules.default` (or `flakeModules.author-gate` + `flakeModules.pre-commit`).
2. Leave `jackpkgs.pre-commit.authorGate.enable` at default `true` (per-system). Cavins: set both domain overrides inside `perSystem`:

```nix
perSystem = { ... }: {
  jackpkgs.pre-commit.authorGate.botEmailDomain = "bots.cavinsresearch.io";
  jackpkgs.author-gate.botEmailDomain = "bots.cavinsresearch.io";
};
```

3. Put the `GROKBOT_*` export block in each bot's cloud-agent **launch prompt** (and re-export in every shell that commits). Optional: pin `nix run github:jmmaloney4/jackpkgs/<rev>#git-bot-identity` with checked stdout capture + `eval "$ident_exports"` or `--exec -- git …` — do not treat `.cursor/environment.json` `install` or a one-time worktree setup script as sufficient; those run in their own process and exports do not carry into later shells.
4. Before the first commit in each shell, verify `git var GIT_AUTHOR_IDENT` and `git var GIT_COMMITTER_IDENT`.
5. Wrap merge: run `nix run github:jmmaloney4/jackpkgs#author-gate` (or `just author-gate`) **before** `nix flake check -L`.

On failure, `author-gate` prints a `git rebase --exec` rewrite hint (uses your `botEmailDomain` and the `Bot: <name> (<Title>)` trailer shape).

### Using overlayed nixpkgs

When you set `_module.args.pkgs` to provide an overlayed nixpkgs, jackpkgs modules won't see those overlays by default (due to module evaluation order). To propagate your overlays to all jackpkgs package defaults, also set `jackpkgs.pkgs`:

```nix
perSystem = { system, ... }: let
  overlayedPkgs = import inputs.nixpkgs {
    inherit system;
    overlays = [
      (self: super: {
        deno = super.deno.overrideAttrs (_: { doCheck = false; });
      })
    ];
  };
in {
  _module.args.pkgs = overlayedPkgs;
  jackpkgs.pkgs = overlayedPkgs;  # Propagates to all jackpkgs module defaults
};
```

### Module reference (concise)

- pkgs (`modules/flake-parts/pkgs.nix`)

  - Exposes `jackpkgs.pkgs` (per-system, type `pkgs`, default `pkgs`).
  - Modules with package defaults use `config.jackpkgs.pkgs`.
  - Set this to your overlayed nixpkgs to propagate overlays to all jackpkgs package defaults.

- core (`modules/flake-parts/project-root.nix`) — included by `flakeModules.default` only; no named `flakeModules.project-root`

  - Exposes `jackpkgs.projectRoot` (path, default `inputs.self.outPath`).
  - Other modules resolve relative project files against this path.

- lib (`modules/flake-parts/lib.nix`) — included by `flakeModules.default` only; no named `flakeModules.lib`

  - Per-system `config.jackpkgs.lib` is `import ./lib { inherit pkgs; }` for the current system.
  - Prefer this over `inputs.jackpkgs.lib` when building derivations: the flake-level `lib` instantiates pkgs from the first entry of `inputs.systems` (`aarch64-darwin` today).
  - Also sets `_module.args.jackpkgsLib` to the nodejs helpers.
  - Isolated uv2nix helper: `config.jackpkgs.lib.python.mkIsolatedUvEnvFactory { inherit (inputs) uv2nix pyproject-nix pyproject-build-systems; }`.

- fmt (`modules/flake-parts/fmt.nix`)

  - Enables treefmt and sets `formatter = config.treefmt.build.wrapper`.
  - Options under `jackpkgs.fmt`:
    - `treefmtPackage` (package, default `config.jackpkgs.pkgs.treefmt`)
    - `projectRootFile` (str, default `config.flake-root.projectRootFile`)
    - `excludes` (list of str, default `["**/node_modules/**" "**/dist/**"]`)
    - `mdformat.validate` (bool, default `true`) — set to `false` to skip mdformat's validation step (`--no-validate`); useful for markdown files with extended/non-standard syntax (e.g., LaTeX).
  - Enables formatters: Alejandra (Nix), Biome (JS/TS), HuJSON, latexindent, mdformat (MD, incl. frontmatter/GFM/footnote/MyST plugins), Ruff (check + format), Rustfmt, Shfmt (shell), Taplo (TOML), Yamlfmt.

- just (`modules/flake-parts/just.nix`)

  - Integrates `just-flake` features; provides a generated `justfile` with:
    - direnv: `just reload` (`direnv reload`)
    - infra: `just auth` (GCloud ADC), `just new-stack <project> <stack>` (Pulumi)
    - python: `just nbstrip [<notebook>]` (strip outputs)
    - git: `just pre`, `just pre-all` (pre-commit)
    - nix: `just build-all`, `just build-all-verbose` (flake-iter)
    - nodejs: `just update-pnpm-hash` (refresh `pnpm-lock.yaml` and rewrite `pnpmDepsHash` in `flake.nix`), `just update-pnpm-deps` (alias)
  - Options under `jackpkgs.just` to replace tool packages used by generated `just` recipes:
    - `biomePackage`, `direnvPackage`, `fdPackage`, `flakeIterPackage`, `googleCloudSdkPackage`, `jqPackage`, `tyEnvironmentPackage`, `nbstripoutPackage`, `preCommitPackage`, `pulumiPackage`, `ruffPackage`, `tyPackage`
    - `tyEnvironmentPackage` defaults to the dev-tools Python environment used by `checks` / `pre-commit` (ty's `--python` target for `just lint`)
    - `tyPackage` defaults to `pkgs.ty` (nixpkgs); the ty binary itself
    - `ruffPackage` defaults to the same dev-tools Python environment as `tyEnvironmentPackage`
    - `pulumiBackendUrl` (nullable string)
  - `just auth` always runs a full login (`gcloud auth login --force`), so every run needs a browser or paste step; a stored login is never reused. If ADC needs reauth, run `just auth` rather than `gcloud auth application-default login`, which does not pin the account.
  - `just auth-status` (when `jackpkgs.gcp.profile` is set) reports the gcloud credential and ADC separately.
  - `just auth` automatically passes `--no-launch-browser` to `gcloud auth login` when `SSH_CONNECTION` or `SSH_TTY` is set (remote sessions can't open a browser), so you paste the printed URL into a local browser instead.
  - Options under `jackpkgs.gcp` (declared in `modules/flake-parts/gcp.nix`, imported by `just`):
    - `iamOrg` (nullable string, default `null`) - GCP IAM organization domain for the `auth` recipe. When set, `just auth` uses `--account=$GCP_ACCOUNT_USER@<domain>` where `GCP_ACCOUNT_USER` defaults to `$USER`. Example: `iamOrg = "example.com";`
    - `quotaProject` (nullable string, default `null`) - when set, `just auth` runs `gcloud auth application-default set-quota-project <quotaProject>`.
    - `profile` (nullable string, default `mkDefault` of `iamOrg`) - gcloud profile directory name under `~/.config/gcloud-profiles/`. When set, the composed devShell exports `CLOUDSDK_CONFIG` to isolate credentials per project.

- author-gate (`modules/flake-parts/author-gate.nix`)

  - `jackpkgs.author-gate.enable` (bool, default `true`) — `apps.author-gate`, `apps.git-bot-identity`, and `just author-gate`. Does not add a pure flake check of consumer history.
  - Per-system `jackpkgs.author-gate`:
    - `package` (default `jackpkgs#author-gate`)
    - `identityPackage` (default `jackpkgs#git-bot-identity`)
    - `botEmailDomain` (str, default `"bots.roomofrequirement.xyz"`; Cavins: `"bots.cavinsresearch.io"`)
    - `blockedEmails` (list of str, default `["cursoragent@cursor.com"]`)

- pre-commit (`modules/flake-parts/pre-commit.nix`)

  - Enables pre-commit with `treefmt`, `nbstripout` (`.ipynb`), ADR checks, Python hooks (`ty`, `ruff`, `pytest`; opt-in: `numpydoc`), and `tsc`/`vitest` (at `pre-push` stage).

  - `numpydoc` is **opt-in** via `jackpkgs.checks.python.numpydoc.enable = true;`.

  - **Dependency:** `jackpkgs.checks` options and CI check derivations come from `modules/flake-parts/checks.nix`, which is imported only by `flakeModules.default`. There is no `flakeModules.checks` named export. A la carte `flakeModules.pre-commit` alone does not load the checks module.

  - **Important:** Python tooling hooks require dev tools in the selected Python environment. See [Common Patterns: Dev Tools with Pre-commit](#common-patterns-dev-tools-with-pre-commit) below.

  - Hook enables and `extraArgs` are controlled by `jackpkgs.checks` (see below). `jackpkgs.pre-commit` controls only **package** and **nodeModules** overrides.

  - Python package defaults are chained: set `python.ty.environment` once, and `python.ruff.package`, `python.pytest.package`, and `python.numpydoc.package` inherit it by default.

  - Minimal import that actually loads both pre-commit and checks:

    ```nix
    imports = [
      inputs.jackpkgs.flakeModules.default
    ];
    ```

  - Options under `jackpkgs.pre-commit`:

    - `enable` (bool, default `true`)
    - `treefmtPackage` (defaults to `config.treefmt.build.wrapper`)
    - `nbstripoutPackage` (default `config.jackpkgs.pkgs.nbstripout`)
    - `adr.enable` (default `true`)
    - `adr.directory` (default `docs/internal/decisions`)
    - `adr.package` (default `config.packages."adr-conflict-check"`)
    - `adr.requireContiguous` (default `true`; `false` passes `--allow-gaps`, so a gap is not an error but duplicates and malformed names still are)
    - `adr.allowSkipped` (list of 3-digit strings, default `[]`; legacy ADR gaps to suppress, e.g. `["017" "018"]`)
    - `authorGate.enable` (bool, default `true`) — reject `cursoragent@cursor.com` as author or committer at `commit-msg`, `post-commit`, and `pre-push`
    - `authorGate.package` (default `jackpkgs#author-gate`)
    - `authorGate.botEmailDomain` (str, default `"bots.roomofrequirement.xyz"`; Cavins: `"bots.cavinsresearch.io"`)
    - `authorGate.blockedEmails` (list of str, default `["cursoragent@cursor.com"]`)
    - `python.ty.environment` (dev-tools env selection: prefers `jackpkgs.checks.python.environment` when set, then a non-editable env with `includeGroups = true`; falls back to `pythonDefaultEnv`, then `pkgs.ty`) — ty's `--python` target, inherited by the ruff/pytest/numpydoc hooks
    - `python.ty.package` (defaults to `pkgs.ty`; the ty binary)
    - `python.ruff.package`, `python.pytest.package`, `python.numpydoc.package` (each defaults to `python.ty.environment`)
    - `typescript.tsc.package` (defaults to `pkgs.nodePackages.typescript`)
    - `typescript.tsc.nodeModules` (nullable package, default `null` -> falls back to `jackpkgs.outputs.nodeModules`)
    - `javascript.vitest.package` (defaults to `pkgs.nodejs`)
    - `javascript.vitest.nodeModules` (nullable package, default `null` -> falls back to `jackpkgs.outputs.nodeModules`)

- checks (`modules/flake-parts/checks.nix`) — included by `flakeModules.default` only; no named `flakeModules.checks`

  - Adds CI checks **and controls quality-gate enables/args** for both CI checks and pre-commit hooks. Setting `jackpkgs.checks.python.ty.enable = false` disables the CI check *and* the pre-commit hook with a single option.
  - **Python CI Environment Selection (ADR 045):**
    - Set `jackpkgs.checks.python.environment` to declare, in one place, the environment all Python checks (and the pre-commit/just tool selection) resolve against. Per-check overrides live at `python.pytest.environment`, `python.ty.environment`, `python.ruff.environment`, and `python.numpydoc.environment` (the notebook-ruff checks follow `ruff.environment`).
    - **These env options (and `python.ty.package`) are per-system** — set them inside a `perSystem = { config, ... }:` block, which is where `config.jackpkgs.outputs.pythonEnvironments.*` resolves. The scalar `enable`/`extraArgs` knobs stay at the flake top level (mirrors how `jackpkgs.pre-commit.python.*` is structured).
    - Resolution per check: per-check `.environment` → global `checks.python.environment` → legacy fallback chain. Falling through to the legacy chain emits an eval-time warning recommending the explicit option.
    - Legacy fallback chain (unchanged; used only when neither option is set):
      1. `config.jackpkgs.outputs.pythonDefaultEnv` when defined
      2. `dev` environment if it's non-editable and has `includeGroups = true`
      3. Any non-editable environment with `includeGroups = true`
      4. Auto-create a temporary CI environment with all dependency groups enabled
    - Editable environments are never used for CI (they can't be used in pure Nix builds).
  - Options under `jackpkgs.checks`:
    - `enable` (bool, default auto-enabled when `jackpkgs.python.enable` or `jackpkgs.nodejs.enable`)
    - `python.enable` (bool, default `jackpkgs.python.enable`)
    - `python.environment` (nullable package, default `null`; **per-system** — set in `perSystem`) — global check-environment override (ADR 045)
    - `python.ty.enable` (bool, default `true`), `python.ty.package` (nullable package, default `pkgs.ty` — the ty binary; **per-system**), `python.ty.environment` (nullable package — ty's `--python` target; **per-system**), `python.ty.extraArgs` (list, default `[]`)
    - `python.ruff.enable` (bool, default `true`), `python.ruff.environment` (nullable package), `python.ruff.extraArgs` (list, default `["--no-cache"]`)
    - `python.pytest.enable` (bool, default `true`), `python.pytest.environment` (nullable package), `python.pytest.extraArgs` (list, default `["--import-mode=importlib"]`)
    - `python.numpydoc.enable` (bool, **default `false`** - explicit opt-in), `python.numpydoc.environment` (nullable package; `python.numpydoc.package` is a deprecated alias), `python.numpydoc.extraArgs` (list, default `[]`)
    - `typescript.tsc.enable` (bool, default `jackpkgs.nodejs.enable`), `typescript.tsc.packages`, `typescript.tsc.nodeModules`, `typescript.tsc.extraArgs`
    - `vitest.enable` (bool, default `jackpkgs.nodejs.enable`), `vitest.packages`, `vitest.nodeModules`, `vitest.extraArgs`, `vitest.maxWorkers` (nullable int, default `$NIX_BUILD_CORES` else 2), `vitest.timeoutFactor` (int, default 4; scales vitest's 5 s test and 10 s hook timeouts)
    - `beancount.enable` (bool, default `false`), `beancount.ledgerFile` (nullable path, default `null`), `beancount.extraArgs` (list, default `[]`)

**Quality-gate controls (single switch across CI + pre-commit):**

```nix
# Disable the ty type check in both CI checks and pre-commit hook:
jackpkgs.checks.python.ty.enable = false;

# Select the environment all Python checks resolve against (ADR 045);
# set inside a perSystem block — it is a per-system option:
perSystem = { config, ... }: {
  jackpkgs.checks.python.environment = config.jackpkgs.outputs.pythonEnvironments.dev;
};

# Enable numpydoc in both surfaces (opt-in):
jackpkgs.checks.python.numpydoc.enable = true;

# Override ruff args for both surfaces:
jackpkgs.checks.python.ruff.extraArgs = ["--no-cache" "--select" "ALL"];

# Add opt-in Beancount ledger validation in CI checks:
jackpkgs.checks.beancount = {
  enable = true;
  ledgerFile = ./books/ledger/main.beancount;
  extraArgs = ["--verbose"];
};

# Override the ty environment used only by the pre-commit hook:
jackpkgs.pre-commit.python.ty.environment = myCustomPythonEnv;
```

**Quality-gate surface matrix:**

| Tool       | CI check derivation | Pre-commit hook | Stage        | Default                             |
| ---------- | ------------------- | --------------- | ------------ | ----------------------------------- |
| `ty`       | `ty`                | `ty`            | commit       | enabled                             |
| `ruff`     | `ruff`              | `ruff`          | commit       | enabled                             |
| `pytest`   | `pytest`            | `pytest`        | **pre-push** | enabled (`--import-mode=importlib`) |
| `numpydoc` | `numpydoc`          | `numpydoc`      | commit       | **disabled**                        |
| `tsc`      | `tsc`               | `tsc`           | commit       | enabled when `nodejs.enable`        |
| `vitest`   | `vitest`            | `vitest`        | **pre-push** | enabled when `nodejs.enable`        |

The Node hooks (`tsc`, `vitest`, `biome`) run against the pinned `nodeModules`
derivation, so they replace the working copy's root and per-package
`node_modules` with symlinks into `/nix/store` (printing a notice when they
replace a real directory). Run `pnpm install` to get a writable local install
back.

- shell (`flakeModules.shell`, `modules/flake-parts/devshell.nix`)

  - `jackpkgs.shell.enable` (bool, default `true`).
  - Produces a composable dev shell output: `config.jackpkgs.outputs.devShell`.
  - The shell aggregates dev environments from `just-flake`, `flake-root`, `pre-commit`, and `treefmt`.
  - Per-system `jackpkgs.shell.inputsFrom` / `jackpkgs.shell.packages` extend the composed shell.
  - When `jackpkgs.gcp.profile` is set, the shell exports `CLOUDSDK_CONFIG` to `~/.config/gcloud-profiles/<profile>` (profile names limited to `[a-zA-Z0-9._-]`).
  - When `jackpkgs.pulumi.enable` is true, the composed dev shell exports the shared Pulumi environment: `PULUMI_BACKEND_URL`, `PULUMI_SECRETS_PROVIDER`, `PULUMI_IGNORE_AMBIENT_PLUGINS=1`, Pulumi non-interactive output defaults, and `NODE_OPTIONS=--async-context-frame`.

- pulumi (`modules/flake-parts/pulumi.nix`)

  - Provides Pulumi CLI in a devShell fragment: `config.jackpkgs.outputs.pulumiDevShell`.
  - Provides generated justfile fragment: `config.jackpkgs.outputs.pulumiJustfile` with `preview`/`deploy` recipes.
  - Provides CI devshell: `devShells.ci-pulumi` with minimal dependencies for CI environments. When `jackpkgs.nodejs.enable` is true, this shell also includes the configured `pnpmPackage` so Pulumi CI can install Node.js dependencies, and, with `jackpkgs.nodejs.ciNodeModulesLink`, `ci-node-modules-link` (see nodejs below) so it can link the pinned tree instead.
  - When enabled, Pulumi shells export `PULUMI_OPTION_COLOR=never` and `PULUMI_OPTION_SUPPRESS_PROGRESS=true` for clean CLI output, plus `NODE_OPTIONS=--async-context-frame` for better Node/Pulumi async stack traces. The CI shell (`ci-pulumi`) additionally sets `PULUMI_OPTION_NON_INTERACTIVE=true`; local devshells omit it so interactive commands work.
  - Declared native plugins (`perSystem.jackpkgs.pulumi.plugins`) are `ln -sfn`'d into `$PULUMI_HOME/plugins/<kind>-<name>-v<ver>/` on every shell entry. Indirect Nix GC roots for those store paths live **in the checkout**, not under `$PULUMI_HOME`: `$PRJ_ROOT/.direnv/pulumi-gcroots/<kind>-<name>-v<ver>` (falling back to `FLAKE_ROOT`, the `flake-root` executable, then `git rev-parse --show-toplevel`). That keeps two worktrees pinning different versions from pruning each other; deleting or `git worktree remove`'ing a checkout drops its roots automatically. Each shellHook reconciles that directory to **exactly this checkout's declared plugin set** (multiple declared versions are kept). If `--realise` fails for a plugin, prune for that kind+name is skipped so a substituter outage cannot drop a still-valid previous root. If no project root can be determined, the hook warns and still creates the Pulumi plugin symlink. Leftover `$PULUMI_HOME/plugins/*-v*.gcroot` files from earlier revisions of this fix are **not** deleted automatically (another worktree still on that revision may still need them); after every checkout is upgraded, remove them with `rm -f "${PULUMI_HOME:-$HOME/.pulumi}/plugins/"*-v*.gcroot`. `.direnv/` is gitignored by jackpkgs itself, the default template, and `defaultExcludes`.
  - Options under `jackpkgs.pulumi`:
    - `enable` (bool, default `true`)
    - `backendUrl` (str, required) - Pulumi backend URL
    - `secretsProvider` (str, required) - Pulumi secrets provider
    - `defaultStack` (str, default `"dev"`) - Default stack used by generated `preview`/`deploy` just recipes
    - `plugins` (list of `{ name, kind, version, package }`, per-system, default `[]`) - Native plugins to link into `$PULUMI_HOME/plugins` with checkout-local GC roots as above
    - `ci.packages` (list of packages) - Packages included in ci-pulumi devshell
    - `ci.authMode` (enum, default `"workload-identity"`) - Authentication strategy for `ci-pulumi`:
      - `"workload-identity"`: relies on `GOOGLE_WORKLOAD_IDENTITY_PROVIDER` / `GOOGLE_SERVICE_ACCOUNT_EMAIL` injected by the CI runner (GitHub Actions WIF). `GOOGLE_APPLICATION_CREDENTIALS` is **not** set.
      - `"application-default-credentials"`: sets `GOOGLE_APPLICATION_CREDENTIALS` to the per-profile ADC file. Requires `jackpkgs.gcp.profile` to be non-null. Use for self-hosted runners or local testing of the CI shell.

- nodejs (`modules/flake-parts/nodejs.nix`) — included by `flakeModules.default` only; no named `flakeModules.nodejs`

  - Builds `node_modules` using `fetchPnpmDeps` + `pnpmConfigHook` and exposes `jackpkgs.outputs.nodeModules`.
    - `fetchPnpmDeps` and the `node_modules` derivation build from a narrowed source, not the whole `projectRoot` (`jackpkgsLib.nodejs.mkPnpmInstallSource`, `lib.fileset`). It holds only the files pnpm reads to install: the root `package.json`, `pnpm-lock.yaml`, `pnpm-workspace.yaml` (or `.yml`), `.npmrc`, any pnpmfile (`pnpmfile.cjs`, `.pnpmfile.cjs`, `pnpmfile.js`, `.pnpmfile.js`), every workspace `package.json`, the paths in `pnpm.patchedDependencies` or the workspace file's `patchedDependencies`, and local `file:` / `link:` dependency targets (resolved relative to the package that declares them; a target outside `projectRoot` is refused at evaluation). Editing other files no longer rebuilds `pnpm-deps` or `node_modules`; if pnpm reads more during install, add it with `pnpmInstallExtraFileset`.
  - Provides a Node.js devShell fragment: `jackpkgs.outputs.nodejsDevShell` with `pnpm` CLI.
  - When `package.json` pins pnpm via `packageManager`, the `pnpm-version-pin` check fails unless the pin equals the devshell's pnpm (`jackpkgs.nodejs.pnpmPackage`). For pnpm 12, set `pnpmPackage = pkgs.pnpm_12` and pin exactly the version nixpkgs ships (`pkgs.pnpm_12.version`); a newer upstream release cannot be matched. The devshell exports `pnpm_config_pm_on_fail=ignore`, so pnpm never switches to a downloaded binary, which cannot run on NixOS.
  - The devshell's `jackpkgs-node-install` makes a real, writable `node_modules` in a fresh checkout or worktree. It installs offline from the pinned deps while `pnpm-lock.yaml` still matches them, and online otherwise. Shell entry prints a one-line hint when `node_modules` is missing.
  - `jackpkgs.nodejs.ciNodeModulesLink = true` (default `false`) provides `ci-node-modules-link`, which links the pinned `nodeModules` into a CI checkout instead of `pnpm install`, so a job writes symlinks rather than a pnpm store plus `node_modules`. Set it together with `node_modules: nix` on the repo's sector7 `pulumi.yml` caller: the two are one decision, explicit on both sides. When it is on, the command is in `.#ci-pulumi` and is also exposed as `packages.ci-node-modules-link` and `jackpkgs.outputs.ciNodeModulesLink`, and `checks.ci-node-modules-link` is added. It requires a `pnpm-lock.yaml`, and evaluation fails without one. When it is off, `.#ci-pulumi` does not carry the node_modules closure. The command accepts exactly one state, the checkout's `pnpm-lock.yaml` being the one the tree was built from, with no install of its own, and otherwise refuses before writing anything: exit 2 (no `pnpm-lock.yaml` in `$PWD`), exit 3 (a different lockfile), exit 4 (a real pnpm install is present). It never falls back to an install. The check links into a scratch tree holding only the lockfile and fails unless every `dependencies`/`devDependencies` entry of the root and of each workspace package resolves.
  - Discovers workspace packages from `pnpm-workspace.yaml` (supports `dir/*` glob patterns; `**` recursive globs not supported).
  - **Required**: Set `jackpkgs.nodejs.pnpmDepsHash` to the FOD hash of your pnpm dependencies. Run once without it to get the expected hash from the error, then add it.
  - When `inputs.jackpkgs.flakeModules.just` is also imported, the generated `justfile` includes `just update-pnpm-hash` plus `just update-pnpm-deps` as an alias.
  - Options under `jackpkgs.nodejs`:
    - `enable` (bool, default `false`) -- top-level option
    - `pnpmDepsHash` (string, required when enabled) - FOD hash for `fetchPnpmDeps` -- top-level option
    - `projectRoot` (path, default `config.jackpkgs.projectRoot or inputs.self.outPath`) -- top-level option
    - `pnpmInstallExtraFileset` (`types.raw`, a `lib.fileset` value; default `null`, which adds nothing) - extra files merged into the narrowed install source. Set it when pnpm reads other repository files during install, such as lifecycle scripts or a pnpmfile that imports local modules -- top-level option
    - `package` (package, default `config.jackpkgs.pkgs.nodejs_24`) - Node.js derivation -- per-system option
    - `pnpmPackage` (package, default `config.jackpkgs.pkgs.pnpm_11`) - pnpm derivation -- per-system option
  - pnpm 12 is opt-in, not the default (switching changes every consumer's `pnpmDepsHash`, and the hash differs per pnpm major). Recipe: `perSystem = { pkgs, ... }: { jackpkgs.nodejs.pnpmPackage = pkgs.pnpm_12; };`, then refresh `pnpmDepsHash` and set `packageManager` to `pnpm@${pkgs.pnpm_12.version}`. `checks.fixture-tests-pnpm12` runs the pnpm fixture suite against `pkgs.pnpm_12`, and `packages.<system>.fixture-tests-pnpm12-pinned` (deliberately not a check: 40-60 min cold per system) runs it against `pnpm_12_pinned` (a newer 12.x, for consumers whose `packageManager` pin is ahead of nixpkgs); run `nix build .#fixture-tests-pnpm12-pinned` when bumping `pkgs/pnpm/12.json`.
  - pnpm 11 narrows `.npmrc` support to auth and registry settings and uses the newer `allowBuilds` flow for dependency scripts.
  - Outputs:
    - `jackpkgs.outputs.nodeModules` - derivation containing `node_modules/`
    - `jackpkgs.outputs.ciNodeModulesLink` - the `ci-node-modules-link` command, or `null` unless `jackpkgs.nodejs.ciNodeModulesLink` is set
    - `jackpkgs.outputs.pnpmDeps` - derivation containing fetched pnpm deps (for debugging/caching)
  - Example:
    ```nix
    {
      # Top-level options
      jackpkgs.nodejs = {
        enable = true;
        pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
      };

      # Per-system options
      perSystem = { pkgs, ... }: {
        jackpkgs.nodejs = {
          package = pkgs.nodejs_24;
          pnpmPackage = pkgs.pnpm_11;
        };
      };
    }
    ```

- container (`flakeModules.container`, `modules/flake-parts/container.nix`; options live under `jackpkgs.images`)

  - Builds Linux OCI images under `config.flake.images` using `nix2container`.
  - Provides generated `just` recipes for image workflows: `image-build`, `image-digest`, `image-push`, and `image-push-all`.
  - Global options under `jackpkgs.images`:
    - `enable` (bool, default `false`)
    - `linuxSystem` (string, default `"x86_64-linux"`) - system used to evaluate and build images
    - `registry` (null or string, default `null`) - default registry/repository prefix. Per-image `registry` overrides it and falls back to it; at least one of the two must be set when an image is built.
    - `authMode` (string, default `"gcp"`) - push credential mode used by generated recipes (`"gcp"`: `gcloud auth print-access-token`; `"ghcr"`: `GITHUB_ACTOR` + `GITHUB_TOKEN`). Not a closed enum in the module type.
    - `labels` (attrset of string, default `{}`) - OCI labels merged into every image
    - `addRevisionLabel` (bool, default `true`) - injects `org.opencontainers.image.revision` from the consumer flake metadata, preferring `self.dirtyRev` over `self.rev`
  - Per-system options under `perSystem.jackpkgs.images`:
    - `commonPackages` (list of packages) - shared packages layered into images unless opted out per image
    - `images.<name>` - image definitions
  - Per-image options under `perSystem.jackpkgs.images.images.<name>`:
    - `packages` (list of packages)
    - `entrypoint` (list of strings)
    - `cmd` (null or list of strings)
    - `env` (list of strings)
    - `workingDir` (null or string)
    - `tag` (string)
    - `extraLayers` (list)
    - `labels` (attrset of string, default `{}`) - per-image OCI labels; overrides global labels on key collisions
    - `registry` (null or string) - override the global registry/repository prefix
    - `addRevisionLabel` (null or bool, default `null`) - override the global `addRevisionLabel` for this image; `null` inherits it. Set `false` on an image that an IaC program builds and deploys by digest: the revision label changes the image on every consumer commit, so such a stack redeploys it after any merge and its code-vs-state drift check never clears.
    - `fromImage` (null or derivation) - layer onto a base image instead of building from scratch
    - `skipCommonLayer` (bool) - skip the shared `commonPackages` layer for this image
  - Label precedence is `auto revision < jackpkgs.images.labels < image.labels`.
  - When the merged label set is empty, `Labels` is omitted entirely so `fromImage` bases keep their own labels.
  - Example:
    ```nix
    {
      imports = [ inputs.jackpkgs.flakeModules.default ];

      jackpkgs.images = {
        enable = true;
        registry = "ghcr.io/example/project";
        labels."org.opencontainers.image.source" = "https://github.com/example/project";
      };

      perSystem = { pkgs, ... }: {
        jackpkgs.images = {
          commonPackages = [ pkgs.bash pkgs.coreutils ];
          images.app = {
            packages = [ pkgs.hello ];
            labels."com.example.role" = "app";
          };
        };
      };
    }
    ```

- kubeconfig (`flakeModules.kubeconfig`, `modules/flake-parts/kubeconfig.nix`)

  - `jackpkgs.kubeconfig.enable` (bool, default `false`). When enabled, `jackpkgs.pulumi.enable` is `mkDefault true`.
  - `jackpkgs.kubeconfig.pulumiStackOutput.path` (string, required) — Pulumi project directory relative to the repo root that exports a `kubeconfig` stack output.
  - `jackpkgs.kubeconfig.pulumiStackOutput.stack` (string, default `"prod"`).
  - Outputs: `jackpkgs.outputs.kubeconfigJustfile` (`just kubeconfig`) and `jackpkgs.outputs.kubeconfigDevShell` (exports `KUBECONFIG` to `$FLAKE_ROOT/kubeconfig.yaml`).
  - Example:
    ```nix
    {
      imports = [ inputs.jackpkgs.flakeModules.default ]; # needs shell + just + pulumi
      jackpkgs.kubeconfig = {
        enable = true;
        pulumiStackOutput = {
          path = "deploy/cluster";
          stack = "prod";
        };
      };
    }
    ```

- lsp (`flakeModules.lsp`, `modules/flake-parts/lsp.nix`)

  - `jackpkgs.lsp.enable` (bool, default `false`). Puts LSP binaries on the composed `jackpkgs.shell` PATH.
  - `jackpkgs.lsp.typescript.backend` (`"tsgo"` | `"typescript-language-server"` | `"none"`, default `"typescript-language-server"`). TypeScript packages are added when `jackpkgs.nodejs.enable` or `jackpkgs.pulumi.enable`.
  - `jackpkgs.lsp.python.backend` (`"ty"` | `"pyright"` | `"none"`, default `"ty"`); `jackpkgs.lsp.python.lintBackend` (`"ruff"` | `"none"`, default `"ruff"`). Python LSPs are added when `jackpkgs.python.enable`.
  - `jackpkgs.lsp.nix.backend` (enum `"nil"` | `"nixd"` | `"none"`, default `"nil"`). `"nil"` installs `nil`; `"nixd"` installs `nixd`; `"none"` installs neither.
  - `jackpkgs.lsp.rust.enable` (bool, default `false`) — `rust-analyzer`.
  - Always (when the module is enabled): `yaml-language-server`, `bash-language-server`.
  - Per-system `jackpkgs.lsp.extraPackages` (list of packages, default `[]`).
  - Example:
    ```nix
    {
      imports = [ inputs.jackpkgs.flakeModules.default ]; # writes jackpkgs.shell.packages
      jackpkgs.lsp = {
        enable = true;
        typescript.backend = "typescript-language-server";
        python.backend = "ty";
        nix.backend = "nil";
      };
    }
    ```

- rust (`flakeModules.rust`, `modules/flake-parts/rust.nix`; also in `flakeModules.default`)

  - Builds members of a cargo workspace as `packages.<name>`, all from one source set and one vendored dependency tree (`packages.cargo-vendor-dir`). See [Rust workspaces](#rust-workspaces) and ADR-053.
  - Top-level options under `jackpkgs.rust`: `enable` (bool, default `false`), `workspaceRoot` (path, default `jackpkgs.projectRoot`), `extraSourceDirs` (list of strings), `crates.<name>.{subdir, pname, version, doCheck, extraArgs}`, `cargoLock.outputHashes`, `devshell.vendoredSources` (`"git"` | `"all"` | `"off"`, default `"git"`).
  - Check options under `jackpkgs.checks.rust`: `enable` (default `jackpkgs.rust.enable`), `noiseNames`, `clippy.{enable, denyWarnings, extraArgs}`, `test.{enable, extraArgs}`; see [Rust checks](#rust-checks). The old `jackpkgs.rust.clippy.{enable, denyWarnings, noiseNames}` paths remain as aliases.
  - Per-system options: `jackpkgs.rust.toolchain.{cargo, rustc, clippy, rustfmt, rust-analyzer, rust-src, rustcVersion}` (defaults: fenix stable), `jackpkgs.checks.rust.{buildInputs, nativeBuildInputs, env}`.
  - Outputs: `packages.<crate>`, `packages.cargo-vendor-dir`, `checks.rust-clippy` (and `checks.rust-test` when enabled), `jackpkgs.outputs.{rustPlatform, rustWorkspaceSrc, rustCargoDeps, rustDevShell}`.

- openspec (`flakeModules.openspec`, `modules/flake-parts/openspec.nix`; also in `flakeModules.default`)

  - `checks.openspec-validate` for a repo's `openspec/` directory, and the OpenSpec CLI in the devshell. See [OpenSpec validation](#openspec-validation) and ADR-054.
  - Top-level options under `jackpkgs.openspec`: `enable` (bool, default `false`), `root` (path, default `jackpkgs.projectRoot`; the directory that holds `openspec/`), `presets.<repo-url>.{src, rev}`.
  - Per-system option: `jackpkgs.openspec.package` (default: jackpkgs' OpenSpec).
  - Outputs: `checks.openspec-validate`, `jackpkgs.outputs.openspecDevShell`.

- lean (`flakeModules.lean`, `modules/flake-parts/lean.nix`)

  - Imports `lean-recipes.nix` (see [internal companion modules](#flake-parts-modules)) for `just lean-toolchain-fetch <version>`.
  - Vendored Lean binary-toolchain manifests live in `pkgs/lean4-toolchains/` (e.g. `v4.34.0.nix`, `v4.34.0-rc2.nix`). `lib/lean.nix` `resolveManifestPath` (via `modules/flake-parts/lean.nix`) prefers these over upstream lean4-nix. Not a `packages.<system>` output or an overlay attribute.
  - `jackpkgs.lean.enable` (bool, default `true`). With an empty `projects` attrset this is a no-op (no extra nixpkgs instance).
  - Per-system `jackpkgs.lean.projects.<name>.src` (path) — checkout with `lean-toolchain` and committed `lake-manifest.json`.
  - Per-system `jackpkgs.lean.projects.<name>.artifactHash` (nullable string, default `null`) — Mathlib artifact FOD hash for this system. Leave `null` for a toolchain-only `devShells.<name>` that can mint the hash; then set `lib.fakeHash` and build `.#<name>-lean-deps`.
  - Publishes `packages.<name>-lean-deps` and `devShells.<name>`.
  - Example:
    ```nix
    {
      imports = [ inputs.jackpkgs.flakeModules.lean ];
      perSystem = { ... }: {
        jackpkgs.lean.projects.tauceti = {
          src = ./lean;
          artifactHash = null;
        };
      };
    }
    ```

#### Common Pattern: Pulumi + Node 24 + TypeScript-first repos

This is the shared pattern used by repos like `garden` and `zeus` for Pulumi stacks:

- `jackpkgs.nodejs` provides Node 24, pnpm, and a reproducible `node_modules` derivation.
- `jackpkgs.pulumi` provides the Pulumi CLI, shared Pulumi environment variables, and generated `preview` / `deploy` recipes.
- `jackpkgs.checks.typescript.tsc` runs `tsc --noEmit` as a quality gate. TypeScript is for type-checking, not for building runtime artifacts.
- Pulumi projects execute `.ts` source via Node 24 native type stripping (`--experimental-strip-types`), not via Pulumi's built-in TypeScript runner, `ts-node`, or `tsx`.

Minimal repo shape:

```nix
{
  imports = [ inputs.jackpkgs.flakeModules.default ];

  jackpkgs.nodejs = {
    enable = true;
    pnpmDepsHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  };
}
```

```yaml
# deploy/<stack>/Pulumi.yaml
runtime:
  name: nodejs
  options:
    typescript: false
```

```json
// deploy/<stack>/package.json
{
  "type": "module",
  "main": "index.ts",
  "engines": {
    "node": ">=24.0.0"
  },
  "devDependencies": {
    "typescript": "^6.0.0",
    "@types/node": "^24.0.0"
  }
}
```

```json
// deploy/<stack>/tsconfig.json
{
  "compilerOptions": {
    "module": "NodeNext",
    "moduleResolution": "NodeNext",
    "target": "ES2022",
    "strict": true,
    "noEmit": true,
    "allowImportingTsExtensions": true,
    "erasableSyntaxOnly": true,
    "verbatimModuleSyntax": true,
    "types": ["node"]
  }
}
```

Why native type stripping instead of `tsx`:

- `typescript: false` disables Pulumi's built-in TypeScript execution.
- Node 24 strips type annotations from `.ts` files at runtime (`erasableSyntaxOnly` mode) — no transpiler needed for code that avoids `enum`, constructor parameter properties, `namespace`, and `import X = require()`.
- This is simpler, faster, and avoids tsx bugs like its CJS extension resolution hook breaking `source-map-support` (a transitive dep of `@pulumi/pulumi`).

When `tsx` is still needed:

- If a stack imports a workspace package that ships `.ts` source inside `node_modules/`, Node refuses to strip types there. In that case, add `"tsx": "^4.0.0"` to `devDependencies` and `nodeargs: "--import tsx/esm"` to `Pulumi.yaml`.
- If the stack uses non-erasable TypeScript syntax (`enum`, parameter properties, etc.), it needs a transpiler — but prefer refactoring to erasable-only syntax instead.

What to remove from older setups:

- `outDir`, `rootDir`, and other emit-only `tsconfig` settings unless a package truly still emits JS.
- `build`, `prepare`, or `prepublish` scripts that exist only to run `tsc` for runtime artifacts.
- `dist/`-based `main`, `types`, or `exports` entries for internal Node 24 TypeScript-first packages.
- `ts-node` as a Pulumi runtime dependency.
- `tsx` as a Pulumi runtime dependency (unless the stack hits the `node_modules/.ts` edge case above).

What still uses `tsc`:

- CI checks via `jackpkgs.checks.typescript.tsc`
- Pre-commit / pre-push hooks when `jackpkgs.pre-commit` is enabled
- Local type-check commands such as `pnpm exec tsc --noEmit`

The runtime path is `pulumi` -> `node` -> `.ts` source (native type stripping). `tsc` is validation only.

See `docs/internal/investigations/2026-04-03-typescript-first-esm-node24.md` for the design rationale and migration constraints.

- quarto (`modules/flake-parts/quarto.nix`)

  - Provides Quarto tooling in a devShell fragment: `config.jackpkgs.outputs.quartoDevShell`.
  - Options under `jackpkgs.quarto`:
    - `enable` (bool, default `true`)
    - `quartoPackage` (package, default `config.jackpkgs.pkgs.quarto`)
    - `pythonEnv` (package, default `config.jackpkgs.pkgs.python3Packages.python`)

- python (`modules/flake-parts/python.nix`)

  - Opinionated Python envs using uv2nix; publishes env packages and exposes workspace helpers.
  - Supports both standard projects (with `[project]`) and workspace-only repos (with `[tool.uv.workspace]` only).
  - **Environment Types:**
    - **Development (editable)**: `editable = true` - Used in devshells for local development. Source code changes are immediately reflected. Automatically includes dependency groups by default (`includeGroups` defaults to `true`). Only one editable environment is allowed per flake.
    - **CI (non-editable with groups)**: `editable = false`, `includeGroups = true` - Used for hermetic CI checks (pytest, ruff, and ty's `--python` target). Non-editable ensures reproducible builds. Includes all dependency groups (dev tools, type stubs, etc.). The `checks` module automatically selects or creates a CI environment.
    - **Production (non-editable without groups)**: `editable = false`, `includeGroups = false` (or `null`) - Minimal environment with only production dependencies. Suitable for deployment. Published as `packages.<env.name>`.
  - **Dependency Groups (PEP 735):**
    - This module supports **PEP 735 dependency groups only** (not PEP 621 optional-dependencies).
    - Dependency groups are **aggregated across all workspace members**: `workspace.deps.groups` includes all `[dependency-groups]` and `[tool.uv.dev-dependencies]` from the workspace root and all local member projects.
    - Define shared dev dependencies (pytest, ruff, type stubs) at the workspace root for all members to use. (ty is provided as a nixpkgs binary, not a Python dependency; it analyses whichever env is its `--python` target.)
    - Example `pyproject.toml` structure:
      ```toml
      [tool.uv.workspace]
      members = ["packages/*", "tools/*"]

      [dependency-groups]
      dev = ["pytest>=8.0", "ruff>=0.1.0"]
      test = ["pytest-cov", "types-requests"]
      ```
  - Options under `jackpkgs.python` (selected):
    - `enable` (bool, default `false`)
    - `pyprojectPath` (str, default `./pyproject.toml`)
    - `uvLockPath` (str, default `./uv.lock`)
    - `workspaceRoot` (str, default `.`)
    - `pythonPackage` (package, default `config.jackpkgs.pkgs.python314`)
    - `sourcePreference` ("wheel" | "sdist", default "wheel")
    - `setuptools.packages` (list of str; compatibility shim for adding `setuptools` to `nativeBuildInputs`)
    - `buildFixes` (attrset keyed by locked package name; each entry supports `pythonNativeBuildInputs = [ "meson-python" "meson" "ninja" ]` and `nativeBuildInputs = [ pkgs.bison pkgs.flex ]`)
    - `environments` (attrset of env defs: `{ name, spec, editable, editableRoot, members, passthru, includeGroups }`)
      - **`spec`**: optional - explicit dependency specification for customization (overrides all other spec options)
      - **`includeGroups`**: nullable bool (default `null`) - include all `[dependency-groups]` (PEP 735) and `[tool.uv.dev-dependencies]` from workspace members.
        - When `null` (default): follows environment intent - `true` for editable envs, `false` for non-editable envs
        - When `true`: explicitly include all dependency groups (dev tools, type stubs, etc.)
        - When `false`: explicitly exclude dependency groups (production-only)
      - **`editable`**: bool (default `false`) - create editable install with workspace members. At most one environment may have `editable = true`; automatically included in devshell.
    - `extraWorkspaces` (attrset of secondary uv workspaces, ADR 048): each entry has `workspaceRoot` (path; must contain its own `pyproject.toml` + `uv.lock`), `sourcePreference` (defaults to the primary's), `extraOverlays` (list, default `[]`), and `environments` (`{ name, spec, includeGroups, groups, ignoreCollisions }` — same semantics as primary envs, always non-editable). Secondary envs are published via `jackpkgs.outputs.pythonEnvironments` and `packages.<env.name>`; env attribute keys and names share one collision-checked namespace with primary envs. Editable installs, checks/dev-tools participation, and devshell wiring stay primary-only.
  - Outputs:
    - Packages: non-editable envs appear under `packages.<env.name>` (including all `extraWorkspaces` envs)
    - Module args: `_module.args.pythonWorkspace` (always exposed)
    - DevShell: editable environment automatically included when defined
    - `jackpkgs.outputs.pythonEnvironments`: attrset of built env derivations keyed by `jackpkgs.python.environments` and `jackpkgs.python.extraWorkspaces.<name>.environments` entries (flat, collision-checked)
    - `jackpkgs.outputs.pythonDefaultEnv`: derivation for `jackpkgs.python.environments.default` when present
  - Examples:
    ```nix
    # Minimal - production dependencies only
    jackpkgs.python = {
      enable = true;
      workspaceRoot = ./.;
      environments.default = {
        name = "python-prod";
        # editable = false (default)
        # includeGroups = null -> defaults to false for non-editable
      };
    };

    # Development environment (editable, includes dev dependencies by default)
    jackpkgs.python = {
      enable = true;
      workspaceRoot = ./.;
      environments = {
        default.name = "python-prod";
        dev = {
          name = "python-dev";
          editable = true;  # Automatically in devshell
          # includeGroups = null -> defaults to true for editable
          # Includes all [dependency-groups] from workspace members
        };
      };
    };

    # CI environment for checks (non-editable, explicitly includes dev tools)
    jackpkgs.python = {
      enable = true;
      workspaceRoot = ./.;
      environments = {
        default.name = "python-prod";
        ci = {
          name = "python-ci";
          editable = false;  # Non-editable for reproducible CI
          includeGroups = true;  # Explicitly include dev tools (pytest, ruff)
        };
      };
    };

    # Custom: editable without dev dependencies (rare use case)
    jackpkgs.python = {
      enable = true;
      workspaceRoot = ./.;
      environments = {
        dev = {
          name = "python-dev-minimal";
          editable = true;
          includeGroups = false;  # Override default: no dev dependencies
        };
      };
    };
    ```

#### Common Patterns: Dev Tools with Pre-commit

When using the pre-commit module with Python projects, Python tooling hooks require the corresponding dev tools in the selected Python environment (`ruff`, `pytest`, and optionally `numpydoc`). The `ty` type check runs against this environment via `--python` but ships as a nixpkgs binary, so it need not be a Python dependency.

**Step 1: Add dev tools to your `pyproject.toml`**

Define development dependencies using PEP 735 dependency groups:

```toml
[dependency-groups]
dev = [
    "pytest>=8.0",
    "ruff>=0.1.0",
    "types-requests",  # type stubs for better ty coverage
    "numpydoc>=1.7",   # optional: only needed if enabling numpydoc checks/hooks
]
```

**Step 2: Configure your environment with `includeGroups = true`**

The easiest setup is a non-editable environment with dependency groups enabled:

```nix
# Simple setup: single environment with dev tools
jackpkgs.python = {
  enable = true;
  workspaceRoot = ./.;
  environments.default = {
    name = "python-default";
    includeGroups = true;  # Include dev dependencies for pre-commit hooks
  };
};
```

Or with separate environments for dev and production:

```nix
# Separate environments: editable dev + production default
jackpkgs.python = {
  enable = true;
  workspaceRoot = ./.;
  environments = {
    default = {
      name = "python-prod";
      # Production-only (includeGroups defaults to false)
    };
    dev = {
      name = "python-dev";
      includeGroups = true;
      # Non-editable + includeGroups = true is preferred for CI and pre-commit tool checks
    };
  };
};
```

**Step 3 (optional): Opt in to numpydoc in checks + pre-commit**

`numpydoc` is disabled by default. Enable it explicitly when you want docstring validation:

```nix
jackpkgs.checks.python.numpydoc = {
  enable = true;
  extraArgs = ["--checks" "all"];
};
```

**Why is this necessary?**

- Python pre-commit tooling hooks and Python CI checks share the same env selection priority
- Preferred env is non-editable with `includeGroups = true`
- Non-editable environments default to `includeGroups = false` (production-only), so set it explicitly for tooling checks
- If no matching env exists, jackpkgs auto-creates a temporary CI/check env with dependency groups

**Environment Pattern Summary:**

| Pattern                    | `editable` | `includeGroups`   | Checks + pre-commit Python hooks |
| -------------------------- | ---------- | ----------------- | -------------------------------- |
| Production-only default    | `false`    | `false` (default) | No (no ruff/pytest tooling)      |
| CI/pre-commit-ready        | `false`    | `true`            | Yes                              |
| Separate prod + dev envs   | mixed      | dev env: `true`   | Yes (dev env is selected)        |
| No matching configured env | -          | -                 | Yes (auto-created fallback env)  |

#### Path resolution (project root)

- Core module `modules/flake-parts/project-root.nix` exposes `jackpkgs.projectRoot` (type: `path`, default `inputs.self.outPath`).
- Modules resolve relative file options (e.g., `pyprojectPath`, `uvLockPath`, `workspaceRoot`) against this path during Nix evaluation.
- To avoid Nix type errors when joining paths at eval-time, ensure:
  - `jackpkgs.projectRoot` is a Nix path (e.g., `inputs.self.outPath` or `./.`), or an absolute path converted via `builtins.toPath`.
  - Keep option values as relative strings; modules will resolve them.
- See ADR-004 for details and troubleshooting: `docs/internal/designs/004-project-root-resolution.md`.

### Rust workspaces

`jackpkgs.rust` builds a cargo workspace with Nix and develops it from the same sources (ADR-053). The root `Cargo.toml` must be a virtual workspace (`[workspace]`, no `[package]`) with a committed `Cargo.lock`; `members` are derived from it (literal paths or a trailing `/*`), so adding a crate to the manifest needs no Nix edit.

```nix
{
  imports = [ inputs.jackpkgs.flakeModules.default ];  # flakeModules.rust alone also needs pkgs, project-root and devshell
  jackpkgs.rust = {
    enable = true;
    crates.broker.subdir = "crates/broker";
    # git dependencies need their hashes, as for importCargoLock:
    # cargoLock.outputHashes."some-crate-0.1.0" = "sha256-...";
  };
}
```

- `packages.broker` is a `buildRustPackage` of that member (`buildAndTestSubdir`, `cargo test` on by default). A `subdir` that is not a workspace member fails evaluation.
- `packages.cargo-vendor-dir` is the one vendored dependency tree every crate, `checks.rust-clippy` and the devshell use.
- `jackpkgs.outputs.rustPlatform` is the toolchain platform (`makeRustPlatform` over `jackpkgs.rust.toolchain`, with nixpkgs' `cargoUseSystemLibs` opted out so `aws-lc-sys`/rustls builds keep working). Use it with `jackpkgs.outputs.rustCargoDeps` and `rustWorkspaceSrc` for builds the module does not describe.
- The devshell carries cargo, rustc, clippy, rustfmt and rust-analyzer. With `devshell.vendoredSources = "git"` (default) it also writes a generated, marker-guarded `<workspace>/.cargo/config.toml` replacing the `Cargo.lock` git sources with the vendor tree, so bare `cargo` and Nix compile the same git dependencies; `"all"` replaces crates.io too (offline, `cargo add` stops resolving). Add `.cargo/` to `.gitignore`; a hand-written `.cargo/config.toml` is never overwritten. If `jackpkgs.lsp.rust.enable` is also set, set `toolchain.rust-analyzer = null` or one of them is redundant.
- Images: use `container` (`jackpkgs.images.images.<name>.packages = [ config.packages.broker ]`); this module adds no image abstraction.

#### Rust checks

With `jackpkgs.rust.enable = true`, `nix flake check` runs `checks.<system>.rust-clippy` (ADR-058). The test gate is opt-in:

```nix
{
  jackpkgs.rust.enable = true;
  jackpkgs.checks.rust = {
    test.enable = true;                       # adds checks.<system>.rust-test (`cargo test --workspace`)
    test.extraArgs = [ "--" "--skip" "net_" ]; # appended last, so harness arguments need `--`
    clippy.extraArgs = [ "--exclude" "noisy-crate" ];  # before the `-- -D warnings` tail
    # clippy.enable = false; clippy.denyWarnings = false; noiseNames = [ "CHANGELOG.md" "LICENSE" "NOTICE" ];
  };
  # build scripts needing protoc, system libraries or environment variables (per system):
  perSystem = { pkgs, ... }: {
    jackpkgs.checks.rust.nativeBuildInputs = [ pkgs.protobuf ];
    jackpkgs.checks.rust.env.SQLX_OFFLINE = "true";
  };
}
```

- Each check is its own derivation over one shared source cut, the vendored tree and `jackpkgs.rust.toolchain`; `jackpkgs.checks.rust.enable` defaults to `jackpkgs.rust.enable`, is independent of `jackpkgs.checks.enable`, and is refused when set without `jackpkgs.rust.enable`.
- Cost: clippy and test each compile the dependency tree (check mode, then codegen), so enabling both roughly doubles it; `test.enable` is off by default for that reason. Cargo runs `--offline` against the vendored tree and never fetches, but the module does not isolate the network: on Linux the Nix sandbox does, so tests that need the network or a service fail there; skip them with `test.extraArgs` and run them in your own CI. On darwin the sandbox is off by default.
- Editing a `CHANGELOG.md`, `LICENSE` or `NOTICE` inside a member does not re-key either check (`noiseNames`).
- A member whose `rust-version` (own or `rust-version.workspace = true`) is newer than the toolchain's rustc fails evaluation of `checks`, naming the member. The compiler version is read from fenix's release metadata; with a custom `toolchain.rustc` set `jackpkgs.rust.toolchain.rustcVersion` too, or leave it null and let cargo refuse at build time. The checks never pass `--ignore-rust-version`.
- No `rust-fmt` check: formatting stays with `checks.treefmt`. treefmt passes one global `--edition` (default `"2024"`) and never reads a manifest, so in a mixed-edition workspace set `treefmt.programs.rustfmt.edition` to the workspace edition, or exclude the mixed subtrees with treefmt excludes.
- Migrating: `jackpkgs.rust.clippy.{enable,denyWarnings,noiseNames}` still work as silent aliases of `jackpkgs.checks.rust.clippy.{enable,denyWarnings}` and `jackpkgs.checks.rust.noiseNames`; move to the new paths.

### OpenSpec validation

`jackpkgs.openspec` replaces the `openspec-check.sh` each repo used to copy (ADR-054). Opt-in; only `openspec/` is the check's source, so other edits do not rebuild it.

```nix
{
  inputs.openspec-presets = {
    url = "github:room-of-requirement/openspec-presets";  # private: see below
    flake = false;
  };

  # in the flake-parts module
  jackpkgs.openspec = {
    enable = true;
    # root = ./.;  # the directory that holds openspec/ (default: jackpkgs.projectRoot)
    presets."https://github.com/room-of-requirement/openspec-presets" = {
      src = inputs.openspec-presets;
      rev = inputs.openspec-presets.rev;
    };
  };
}
```

- `checks.openspec-validate` refuses, with a message naming the cause: a missing `schema: spec-driven`; a `presets:` link in `openspec/config.yaml` with no `presets` entry here (the URL must be spelled exactly as in config.yaml); a config.yaml `sha` that differs from `rev`; a CLI older than 2.4.0 when presets are linked (2.2.0 and 2.3.0 ignore `presets:` silently); anything `openspec validate --all --strict` or `--archived` rejects. Negative controls (a requirement without SHALL/MUST, an archived change with an unchecked task, a sha mismatch) prove the validator is looking at something.
- Presets are validated offline: the check puts `src` where the CLI looks for the collection. The CLI trusts that directory's name, which is why `rev` must equal config.yaml's `sha`. After `openspec preset update`, bump the flake input to the same commit (`nix flake update openspec-presets`).
- A flake input for a private repository needs git credentials wherever the flake is evaluated: CI must carry a token that can read it (for example `access-tokens = github.com=<token>` in `NIX_CONFIG`), which the runner image or the workflow has to provide.
- A `path:` preset link in config.yaml is refused; link by `repo` and `sha`.
- The module needs `flakeModules.pkgs`, `project-root` and `shell` (all in `flakeModules.default`) when imported a la carte.

### Lean projects

`jackpkgs.lean.projects.<name>` builds a Lean 4 checkout (needs `lean-toolchain` and a committed `lake-manifest.json`) with its dependencies supplied by Nix (ADR-052):

```nix
perSystem = {
  jackpkgs.lean.projects.mylib = {
    src = ./lean/mylib;
    artifactHash = "sha256-..."; # Mathlib projects only, per system
    coverageExclude = [ "scripts/*" ]; # optional shell globs
  };
};
```

- `packages.<name>-lean-deps` — the dependency closure (fixed-output; mint `artifactHash` by building it with `lib.fakeHash`).
- `packages.<name>-lean` — sandboxed `lake build --wfail` against that closure without rebuilding dependencies. Fails on `sorry` and on any `.lean` file the lakefile's default targets do not compile (list intentional exceptions in `coverageExclude`). The coverage check assumes the default `srcDir` layout.
- devShell — `lake` is wrapped to use the Nix-provided dependencies; plain `lake build` works with no setup step.

### DevShell usage pattern

Include the shared shell in your own dev shell via `inputsFrom`:

```nix
perSystem = { pkgs, config, ... }: {
  devShells.default = pkgs.mkShell {
    inputsFrom = [
      config.jackpkgs.outputs.devShell
    ];
    packages = [ ]; # add your project-specific tools
  };
};
```

### Editable Python dev shells

When `jackpkgs.python` defines an editable environment, the intended runtime model has two parts:

1. the interpreter and CLI shims (for example `host-scaffold`) still live in `/nix/store`
2. workspace package imports resolve from your live checkout under `$REPO_ROOT`

That means this is **expected** in a dev shell:

```bash
which host-scaffold
# /nix/store/...-python-myproj-editable/bin/host-scaffold
```

The important check is where Python imports resolve:

```bash
python - <<'PY'
import importlib.util
spec = importlib.util.find_spec("my_workspace_package")
print(spec.origin)
PY
# /path/to/your/repo/packages/my-workspace-package/src/...
```

If the executable is in `/nix/store` **and** imports also resolve to `/nix/store/.../site-packages/...`, the shell is not behaving as a live editable shell.

**Recommended consumer pattern**

- Set `jackpkgs.python.workspaceRoot = ./.;`
- Define non-editable envs for CI/production as needed
- Define exactly one editable env for the interactive developer shell
- Compose `config.jackpkgs.outputs.devShell` into your repo shell
- If your repo defines its own top-level shell, it is fine to include `config.jackpkgs.outputs.pythonEditableHook` explicitly in `inputsFrom` for clarity
- Watch `pyproject.toml` and `uv.lock` in `.envrc` so direnv reloads when Python env inputs change

Example repo shell:

```nix
perSystem = { pkgs, config, ... }: {
  devShells.default = pkgs.mkShell {
    inputsFrom = [
      config.jackpkgs.outputs.devShell
      config.jackpkgs.outputs.pythonEditableHook
    ];
    packages = [ ];
  };
};
```

What the editable hook is responsible for:

- exporting `REPO_ROOT`
- unsetting `PYTHONPATH`
- setting `UV_NO_SYNC`
- pointing `UV_PYTHON` at the editable interpreter
- disabling Python downloads via `UV_PYTHON_DOWNLOADS`
- prepending the editable env's `bin` directory to `PATH`

**Recommended env declaration for uv workspaces**

For uv workspaces, prefer an explicit package-name `spec` attrset for the editable env instead of relying on broad path-pattern `members` selection.

A reliable pattern is to compute a shared `workspaceSpec` from the uv workspace members and reuse it for both the default and editable envs:

```nix
let
  rootPyproject = builtins.fromTOML (builtins.readFile ./pyproject.toml);
  workspaceMembers = rootPyproject.tool.uv.workspace.members;
  getPkgName = path:
    (builtins.fromTOML (builtins.readFile (./. + "/${path}/pyproject.toml"))).project.name;
  workspaceSpec = builtins.listToAttrs (map (name: {
    name = name;
    value = [ ];
  }) (map getPkgName workspaceMembers));
in {
  jackpkgs.python = {
    enable = true;
    workspaceRoot = ./.;
    environments = {
      default = {
        name = "python-myproj";
        spec = workspaceSpec;
      };
      editable = {
        name = "python-myproj-editable";
        editable = true;
        spec = workspaceSpec;
      };
    };
  };
}
```

This is the pattern used successfully in downstream repos where the editable shell needs to provide store-backed launchers but live-source imports from the working tree.

#### Common Pattern: Isolated tool env under `warehouse/` (dbt)

`jackpkgs.python` is designed around one uv workspace root and one lockfile. When a tool-specific ecosystem cannot coexist with the repo's main Python workspace lock, keep it on uv2nix but isolate it into its own subproject instead of forcing it into the root `uv.lock`.

The standard helper lives at `jackpkgs.lib.python.mkIsolatedUvEnvFactory`.

Use this pattern when the tool ecosystem would materially downgrade or constrain the main workspace lock, or when it needs a different Python minor than the main repo.

```nix
perSystem = {
  pkgs,
  config,
  inputs,
  ...
}: let
  mkIsolatedUvEnv = config.jackpkgs.lib.python.mkIsolatedUvEnvFactory {
    inherit (inputs) uv2nix pyproject-nix pyproject-build-systems;
  };

  dbtEnv = mkIsolatedUvEnv {
    name = "python-dbt";
    workspaceRoot = ../warehouse;
    python = pkgs.python313;
    mainProgram = "dbt";
    ignoreCollisions = ["*/site-packages/dbt/__init__.py"];
  };
in {
  packages.python-dbt = dbtEnv;

  devShells.default = pkgs.mkShell {
    inputsFrom = [config.jackpkgs.outputs.devShell];
    buildInputs = [
      (pkgs.writeShellScriptBin "dbt" ''
        exec env -u PYTHONPATH -u PYTHONHOME ${dbtEnv}/bin/dbt "$@"
      '')
    ];
  };
};
```

Notes:

- The helper builds a dedicated uv2nix env from a separate `pyproject.toml` + `uv.lock` root such as `warehouse/`.
- It handles the Darwin SDK override internally, so downstream repos do not need to copy that boilerplate.
- It supports `mainProgram` and `ignoreCollisions` for namespace-package cases like dbt.
- `uv2nix` gives you reproducibility, not compatibility. If upstream packages are not ready for Python 3.14, pin the isolated tool env to the newest supported interpreter.
- Keep the main repo Python env on `jackpkgs.python`; isolate only the incompatible tool boundary.

**Validation checklist**

After `direnv reload` or `nix develop`, the healthy state is:

- `which my-cli` points at `/nix/store/...-python-...-editable/bin/my-cli`
- `REPO_ROOT` is set in the shell
- `UV_PYTHON` points at the editable interpreter
- `python -c 'import ...; print(__file__)'` resolves workspace packages from your checkout, not `/nix/store`

If the shell still imports workspace packages from `/nix/store`, first confirm the editable env declaration shape and then confirm the shell is actually composing the editable hook.

______________________________________________________________________

## Packages available

`packages.<system>` is the `allPackages` set in `flake.nix`, filtered by `meta.platforms` (`lib.filterByPlatforms`) and then dropping `meta.broken`. Overlay consumers see a different set (see [Overlays](#overlays)).

> **Not flake `packages`:** `pkgs/lean4-toolchains/` — vendored Lean toolchain manifest Nix files used by `flakeModules.lean` / `lib/lean.nix` `resolveManifestPath`; not exported via `packages.<system>` or `overlays.default`.

> **Removed packages:** `openchamber` (removed in e09c5ba, PR #247).
>
> **Parked packages:** `nautilus-trader` (2026-10-14; see [#427](https://github.com/jmmaloney4/jackpkgs/issues/427)). Flake `packages` output unwired; nvfetcher and `_sources` kept. Neither `overlays.default` nor `packages.<system>` export it.

- `adr-conflict-check` — ADR numbering/filename checks (`pkgs/adr-conflict-check`; flake `packages` only, not `overlays.default`)
- `author-gate` — fail if commits since `origin/<default>` are authored or committed as `cursoragent@cursor.com` (`nix run github:jmmaloney4/jackpkgs#author-gate`)
- `biome` — Biome 2.5.4 (`pkgs/biome`)
- `codex-proxy` — OpenAI-compatible proxy for ChatGPT Codex (`pkgs/codex-proxy`)
- `codex-proxy-rs` — Rust port of `codex-proxy` (`pkgs/codex-proxy-rs`)
- `csharpier` — C# formatter (`pkgs/csharpier`; `meta.broken = true`, so it is **not** in `packages.<system>`; still an overlay attribute)
- `dbn-cli` — Databento Binary Encoding CLI (`pkgs/dbn-cli`)
- `docfx` — .NET docs generator (`pkgs/docfx`)
- `epub2tts` — EPUB to TTS (`pkgs/epub2tts`; linux; `meta.broken = true`, so it is **not** in `packages.<system>`; still an overlay attribute)
- `gawkbot` — WhatsApp-first CRM (prebuilt upstream binary; Sustainable Use License, unfree). Flake `packages` evaluates it with a narrow `allowUnfreePredicate`; overlay consumers must allow unfree themselves.
- `gemini-proxy` — OpenAI-compatible HTTP proxy to Google Gemini via Cloud Code Assist (`pkgs/gemini-proxy`)
- `git-bot-identity` — print shell exports for required `GROKBOT_GIT_*` and matching `GIT_AUTHOR_*`/`GIT_COMMITTER_*` (never touches git config; no trailer fallback)
- `imessage-bridge` — HTTP bridge for macOS iMessage (`pkgs/imessage-bridge`; darwin only)
- `mcp-ynab` — FastMCP server for the YNAB API (`pkgs/mcp-ynab`)
- `openspec` — OpenSpec CLI at the latest upstream release (`pkgs/openspec`; an override of nixpkgs' `openspec` via nvfetcher, so overlay consumers get it as `pkgs.openspec`)
- `pnpm_12_pinned` — pnpm 12.x newer than nixpkgs' `pnpm_12`, built from upstream at the version in `pkgs/pnpm/12.json` (currently 12.30.1). Opt-in: `jackpkgs.nodejs.pnpmPackage = jackpkgs.packages.${system}.pnpm_12_pinned` (or `pkgs.pnpm_12_pinned` via the overlay), with `packageManager` pinned to its `.version`. Bump with `pkgs/pnpm/update.sh <version>`.
- `seedtool-cli` — Gordian seed tool CLI (`pkgs/seedtool-cli`)
- `skopeo-nix2container` — skopeo with the `nix:` transport, re-exported from the `nix2container` flake input (flake `packages` only, not `overlays.default`)
- `tauceti` — autonomous worker for the Tau Ceti Lean library (`pkgs/tauceti`)
- `tauceti-progress` — per-roadmap progress reports (`pkgs/tauceti-progress`)
- `tauceti-review` — Tau Ceti AI PR review (`pkgs/tauceti-review`)
- `tauceti-tools` — shared Tau Ceti configuration library (`pkgs/tauceti-tools`)
- `tod` — Todoist CLI (`pkgs/tod`)

Build from CLI (examples):

```bash
# build a package from this flake
nix build github:jmmaloney4/jackpkgs#tod

# or from within your project if exposed via packages
nix build .#tod
```

## Overlays

- `overlays.default` (`overlay.nix`) — NUR-style package overlay. It does **not** platform-filter attribute names. Packages: `biome`, `codex-proxy`, `codex-proxy-rs`, `csharpier`, `dbn-cli`, `docfx`, `epub2tts`, `gawkbot`, `gemini-proxy`, `imessage-bridge`, `mcp-ynab`, `openspec`, `pnpm_12_pinned`, `seedtool-cli`, `tauceti`, `tauceti-progress`, `tauceti-review`, `tauceti-tools`, `tod`. Reserved names `lib` / `overlays` / `modules` are not merged onto `pkgs`. It does **not** export `skopeo-nix2container` or `adr-conflict-check`.

```nix
{
  outputs = { self, nixpkgs, jackpkgs, ... }:
  let
    system = "aarch64-darwin";
    pkgs = import nixpkgs {
      inherit system;
      overlays = [
        jackpkgs.overlays.default
      ];
    };
  in {
    packages.${system}.hello = pkgs.hello;
  };
}
```

______________________________________________________________________

## Templates

A `just-flake` template is available (`templates.just` → `templates/default`):

```bash
nix flake init -t github:jmmaloney4/jackpkgs#just
# or
nix flake new myproj -t github:jmmaloney4/jackpkgs#just
```

______________________________________________________________________

## License

See `LICENSE`.
