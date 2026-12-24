# ADR-058: Per-checkout node_modules is a read-only link farm with a checked postcondition

## Status

Proposed

## Context

**A preview cannot tell two checkouts apart, so the check has to live where the
links are made.** Measured 2026-12-24 on itachi, in a throwaway worktree of
room-of-requirement/seven at a0d5af1b, stack `deploy/services/k8s-mcp`, fleet
identity, `gate-lock`, no `up` (evidence: jackpkgs#570):

| node_modules state                                      | `seven-deploy-lib` resolves to                | tsc           | vitest (29)                                              | `pulumi preview` | seven's `realpath` guard |
| ------------------------------------------------------- | --------------------------------------------- | ------------- | -------------------------------------------------------- | ---------------- | ------------------------ |
| (a) none                                                | unresolved                                    | fail (TS2307) | fail                                                     | fail             | refuses                  |
| (b) hand-made links to the main checkout                | **the main checkout**                         | **pass**      | **pass** (vitest's own stack frame is in the other tree) | **pass**         | refuses                  |
| (c) `jackpkgs-node-install`                             | the worktree                                  | pass          | pass                                                     | pass             | passes                   |
| (d1) naive links into the pinned store                  | unresolved (the store has no workspace links) | fail          | fail                                                     | fail             | refuses                  |
| (d2) `mkWorkspaceRuntime` layout (what the hooks build) | the worktree                                  | pass          | pass                                                     | pass             | passes                   |

In state (b) all three tools succeed while Node loads the other checkout's
`deploy/lib`. The preview text was identical across (b), (c) and (d2): the
library difference did not reach that stack, so a preview, a typecheck and a test
run say nothing about which code ran. The only instrument that can say is a
resolution check, and today it is a per-script copy in operator recipes
(`case "$r" in "$WT"/*)`), not a property of whatever creates the state.

Other measured facts that shape the decision:

1. **(d2) is already right** for all three tools, Pulumi included: provider and
   SDK realpaths are in the store and identical from the stack and from
   `deploy/lib`, and workspace packages resolve to the worktree. What is missing
   is that nothing builds it for a fresh worktree, nothing checks it, and a
   hand-made link beside it is not removed.
2. **Foreign links write, and an install through one does too.** vitest writes
   `.vitest-cache` and `<pkg>/node_modules/.vite` through the links into the other
   tree (51 files in a mirror of main). `pnpm install` over a root `node_modules`
   link into another tree **refused** (`ERR_PNPM_UNSAFE_MODULES_DIR`) when that
   tree's lockfile differed (the seven measurement), but **wrote through** when
   the linked tree already held a `.modules.yaml` (Kueue sandbox, pnpm 11.27.0, the
   pre-ADR `jackpkgs-node-install` over `node_modules -> ../other/node_modules`):
   pnpm printed `Virtual store is at: ../other/node_modules/.pnpm` and installed
   `is-odd` there. That is the zeus 2026-12-18 report, reproduced; the new
   `pnpm-node-install-offline` assertion is red on the old script and green on
   this one.
3. **`pnpm install` over the farm is loud**, `ERR_PNPM_EROFS` in about a second
   (and it registers the worktree in the global pnpm store), with a message that
   names nothing from jackpkgs. `jackpkgs-node-install` over (d1), where the
   root `node_modules` is itself a link into the store, fails the same way: its
   cleanup only looks at `node_modules/.modules.yaml` and `.pnpm`. It needed no
   `CI=true` in any state measured.
4. **Today's main root has no `seven-deploy-lib`** (pnpm links workspace
   packages into each dependent's own `node_modules`), so the seven#1263 walk-up
   through `.claude/worktrees` finds nothing at the root now; it bites through
   links into the main checkout's per-package trees, which is state (b).
5. The lockfile hazard stands: the main checkout was at another commit (lock
   `145fab46…`, the worktree's `cfff09da…`), so links to it give wrong versions.
6. Recovery text: `jackpkgs_link`, `warnDanglingNodeModules`, the devshell hint
   and the hook refusal gave three different instructions (#379).

What already exists: `mkWorkspaceRuntime` links the pinned store tree (ADR-028
layout) and re-links workspace packages to the live checkout (ADR-040, ADR-047);
`mkHookRuntime` and `mkCiNodeModulesLink` add refusals for a moved lockfile;
`jackpkgs-node-install` makes a real offline install from the pinned deps. The
same shape runs in CI today (#526: `ci-node-modules-link` with sector7's
`node_modules: nix`).

## Decision

The chosen design is the **read-only link farm, ensured automatically, with its
postcondition checked by the function that builds it**. Writing into another
checkout is unexpressible on every path jackpkgs controls and refused
mechanically on the paths it only guards.

1. **One removal rule, links only.** A `node_modules` link that is dangling,
   points into the Nix store, or resolves outside the checkout does not survive
   a jackpkgs linking step. Removal is `rm -f` of that link, one at a time;
   nothing recursive, nothing through a link, never a real directory. Nested
   checkouts (`.claude/worktrees/*`, `.worktrees/*`) are not scanned. A write
   (`rm`, `ln`, `mkdir`) is refused when its parent directory resolves outside
   the checkout.
2. **A real install is left exactly as it is.** A checkout whose root or a
   workspace package holds a real `node_modules` directory with real content
   gets no farm, no pruning and no message when entered; run by hand,
   `jackpkgs-node-link` says so and exits 4.
3. **The automatic part is opt-in.** `jackpkgs.nodejs.worktreeLinks.enable`
   (default `false`) gates the shellHook run and the `pnpm` wrapper (and the
   `jackpkgs-node-link` command and check); a routine jackpkgs bump therefore
   changes nothing in a consumer's shell. Off, the shellHook differs from before
   only in the wording of the recovery hints and in skipping nested checkouts when
   it scans for dangling links (verified by diffing the rendered hook and package
   list of origin/main and this change). Unconditional, because it hardens paths
   that already mutate: `jackpkgs-node-install` removing dangling, store and
   foreign links, the removal rule and the resolve-inside-checkout postcondition
   in `mkWorkspaceRuntime` (hooks, checks, `ci-node-modules-link`), and the
   recovery text. Enabling it without a lockfile is an evaluation error.
4. **`jackpkgs-node-link` is the ensure step as a command** (the CI linker,
   generalised: `ci-node-modules-link` keeps its name, messages and exit codes
   for sector7). Refusals: no lockfile `2`, lockfile moved `3` (with the repairs,
   never linked), real install present `4`. The devshell shellHook runs it from
   the nearest ancestor holding `pnpm-lock.yaml`, never past a `.git`, so a
   subdirectory entry or a worktree without a lockfile cannot link into the main
   checkout. Any failure prints the recovery command and the shell continues.
5. **Postcondition, in `mkWorkspaceRuntime` itself.** After linking, for every
   package and every declared `workspace:` dependency, Node's lookup (nearest
   ancestor `node_modules/<name>`, symlinks followed, compared with `pwd -P`)
   must land on that package's directory **in this checkout**; a dependency the
   runtime does not link must at least not resolve outside it. Otherwise the
   script exits 1 naming the package and the repair. Hooks, checks, CI link and
   the devshell command all inherit it, so a seven recipe needs no copy of the
   guard; a Pulumi wrapper that runs `jackpkgs-node-link` before `up` fails loudly
   exactly where wrong code would do damage.
6. **`jackpkgs-node-install` removes the same links before pnpm runs**, wherever
   they sit (a root `node_modules` that is itself a link included, which fixes
   state (d1)); a link that stays inside the checkout is the developer's own and
   is kept.
7. **A `pnpm` wrapper, only when a farm is present** (alternative D, adopted
   after review): `install`, `add`, `remove`, `update` and the like run
   `jackpkgs-node-install` first, say so on stderr, then the same pnpm call. In
   every other case it is `exec pnpm "$@"`: same arguments, same exit code, no
   output.
8. **Writes are race-safe:** a link is replaced with `ln -sfn`, which replaces an
   existing link instead of writing inside its target, so two shells entering one
   worktree both end with a correct farm.
9. **One recovery text** in every message: `jackpkgs-node-link` (relink the
   pinned tree) or `jackpkgs-node-install` (a writable install).

What a developer sees the first time they enter a checkout: with a real install,
nothing. With no `node_modules`, one line (`linked the pinned node_modules into <root> (read-only). To change dependencies run 'pnpm install' …`). With a foreign
link, one line naming the removed link. With a lockfile that moved since the
devshell was built, the refusal and its two repairs, on every entry until the lock
and the devshell agree.

## Alternatives Considered

### B. Automatic per-checkout install in the shellHook

Run `jackpkgs-node-install` when `node_modules` is absent. Real, writable,
pnpm-native, workspace links relative inside the checkout, and `file:` deps
native. Rejected as the default: it is seconds (1.1 to 3.7 s measured, after an
unpack) on a path that otherwise returns in milliseconds, an unpacked pinned
store of 0.8 to 2.0 GB per lockfile revision per host (7 of them, about 8 GB, on
itachi), and it needs the network the moment the lockfile moved. Hardlinking from
a store shared by every checkout also means an in-place edit under `node_modules`
edits every checkout's copy on filesystems that hardlink (ext4 here; APFS
clones). The shellHook is also not a reliable trigger (seven lanes load a gcroot
devshell profile built for main's lockfile), and only an idempotent farm is cheap
enough to ensure at every tool boundary. Kept as the explicit route when a
developer must change dependencies, and as the target of the pnpm wrapper.

### C. Out-of-tree tree plus `NODE_PATH` / tsconfig paths

Materialise the tree outside the checkout (the #379 proposal). Rejected: Node's
ESM resolver, tsc, vitest and Pulumi's loader resolve from the importing file's
location, and `NODE_PATH` does not apply to ESM (all three consumers are
`type: module`).

### D. Wrap `pnpm`

First reserved, then adopted (item 6) when review showed that auto-farming makes a
plain `pnpm install` fail in every fresh checkout by default, with a message that
names nothing from jackpkgs; the wrapper is the only chokepoint that turns that
into the working command.

## Consequences

### Benefits

- A fresh worktree works after entering the devshell with no manual step, for
  tsc, vitest and Pulumi; workspace packages resolve to the worktree, checked.
- No jackpkgs path writes through a link; the store is read-only.
- One recovery instruction.

### Trade-offs and known limits

- The farm is not pnpm-writable; `pnpm install` is routed to
  `jackpkgs-node-install` by the wrapper.
- **`file:` dependencies keep the pinned snapshot** (garden `@pulumi/b2`, seven
  `backup` and `cnpg` b2 SDKs): regenerating an SDK in the worktree does not
  change what resolves, and the lockfile hash does not move. Linking them to the
  worktree could break SDKs whose compiled output is not in the worktree, so it is
  left alone and listed per consumer. `link:` dependencies are stripped by the
  capture (ADR-047) and are missing in the farm; a follow-up.
- Per-package `node_modules` stays one link to a read-only store directory: vitest
  runs but skips its cache there, and a `vite dev` server that writes
  `node_modules/.vite` will fail. Follow-up: per-entry links in a real directory.
- The postcondition is generated from the same eval-time package list as the
  links, so it cannot catch a list that disagrees with the live checkout; the
  lockfile hash is the backstop for that.
- Undeclared imports still walk up past a worktree nested under the main checkout
  (Node has no boundary), and the per-hook `nodeModules` overrides in
  `pre-commit.nix` could in principle mix two trees (two `@pulumi/pulumi`
  instances). Neither is covered; recorded, not hidden.
- A farm is not GC-rooted, so links can dangle between shell entries; the next
  entry repairs them. An indirect gcroot per checkout is a follow-up.

### Risks and mitigations

- The shellHook now mutates a checkout, in one state (no own install). It runs
  quietly, refuses with the recovery, never fails the shell, and a checkout with a
  real install sees nothing.
- Two adversarial reviews found, and this version fixes: cleanup walking into
  nested worktrees and submodules, a link-parent write-through (including
  `mkdir -p` through a linked package parent), the `ln` race, a ci-link test that
  misread a linked `node_modules` as an install, a postcondition that tested a
  path prefix instead of equality and could be fooled by a package directory (or
  a dependency) that is itself a link elsewhere or to a file, peer dependencies
  left unchecked, a root-package check that could refuse a hook over a package
  subset, a farm torn down and rebuilt on every shell entry, an own install plus
  a moved lockfile printing on every entry, an in-checkout link to the
  developer's own install being replaced, the pnpm wrapper missing options before
  the command and needing `dirname`.

## Related

ADR-028, ADR-040, ADR-047; jackpkgs#379, #450, #467, #502, #526, #369, #570;
room-of-requirement/seven#1263, #1068; jmmaloney4/garden#3645. The same reroute applies when `node_modules` is itself a link to
somewhere outside the checkout (pnpm would write through it); a link to a
directory inside the checkout is the developer's own layout and is left alone.
