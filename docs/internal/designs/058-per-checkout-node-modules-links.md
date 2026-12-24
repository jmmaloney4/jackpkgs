# ADR-058: Per-checkout node_modules is a read-only link farm with checked postconditions

## Status

Proposed

## Context

A fresh git worktree of a `jackpkgs.nodejs` consumer has no `node_modules`.
The devshell puts the pinned tree's `.bin` on `PATH` but links nothing into the
checkout (jackpkgs#467), so `tsc`, `vitest` and `pulumi preview` fail until
something provides a tree. Agents provide one by hand, by symlinking
`node_modules` (and each workspace package's `node_modules`) to the main
checkout's. Four failures follow (seven#1263, garden#3645, zeus 2026-12-18,
jackpkgs#379):

1. **Write-through.** `pnpm install` (also `jackpkgs-node-install`, whose
   cleanup only fires when `node_modules/.modules.yaml` or `.pnpm` is a link,
   and so never sees a `node_modules` that is itself a link) follows the links
   and writes into the main checkout (zeus measured ~6 packages).
2. **Wrong versions, silently.** The main checkout's lockfile may differ from
   the worktree's; the link gives the main checkout's versions.
3. **Wrong code, silently.** Worktrees nest under the main checkout
   (`<repo>/.claude/worktrees/<slug>`), so Node's walk-up finds the main
   checkout's `node_modules/<workspace-package>` whenever the worktree lacks
   its own. A `pulumi preview` then evaluates the main checkout's
   `deploy/lib`: it passes the preview-exact gate and says nothing (seven#1263).
   seven's operator recipe carries a `realpath` guard for this; the guard is a
   per-script copy, not a property of the provisioning.
4. **Stale and dangling farms.** A link farm left by an older pinned tree dangles
   after GC (jackpkgs#450) or resolves old versions (#379), and the recovery text
   in `jackpkgs_link` ("re-run `pnpm install`"), in `warnDanglingNodeModules`
   and in the devshell hook are three different instructions, one of which
   sends people into an EACCES loop.

What already exists: `mkWorkspaceRuntime` links the pinned store tree (ADR-028
layout) and re-links workspace packages to the live checkout (ADR-040, ADR-047);
`mkHookRuntime` and `mkCiNodeModulesLink` add refusals for a moved lockfile;
`jackpkgs-node-install` makes a real offline install from the pinned deps.
They are not applied to a fresh checkout automatically, they do not verify
what they produced, and none of them can see a foreign link.

## Decision

The chosen design is the **read-only link farm, ensured automatically, with its
postconditions checked by the single function that builds it**. Writing into
another checkout becomes unexpressible on every path jackpkgs controls, and
refused mechanically (tier 2) on the paths it only guards.

1. **One ensure step.** `mkWorkspaceRuntime` (the shared builder behind hooks,
   checks and `ci-node-modules-link`) first removes every `node_modules` link
   in the checkout that points into the Nix store (dangling or not) or outside
   the checkout, then links the pinned tree. Removal is `rm -f` of the link
   itself; nothing is ever deleted or written through a link. Real directories
   keep today's `jackpkgs_link` behaviour. A farm left by an older tree is
   therefore replaced, not patched, and entries the new tree dropped do not
   survive as dangling links.
2. **Checked postconditions.** After linking, the same script asserts, per
   workspace package and per declared `workspace:` dependency, that Node's
   lookup (nearest ancestor `node_modules/<name>`, symlinks followed) lands
   **inside the checkout**; it exits non-zero naming the package otherwise. This
   is seven's `realpath` guard moved into the thing that creates the state, so
   every consumer (hook, check, CI link, devshell) gets it with no recipe to
   copy.
3. **Automatic in the devshell.** A new command `jackpkgs-node-link` is the
   ensure step as a CLI (refusals: no lockfile `2`, lockfile moved `3`, own real
   install present `4`, as `ci-node-modules-link` today; it generalises it, and
   `ci-node-modules-link` stays as an alias so the sector7 contract is
   unchanged). The devshell shellHook runs it when the checkout has no
   `node_modules` or has foreign/dangling `node_modules` links. A lockfile that
   moved since the devshell evaluated is **refused with the working recovery**,
   never linked.
4. **`jackpkgs-node-install` is hardened to the same rule.** Before `pnpm
   install` it removes every `node_modules` link that resolves outside the
   checkout, not only `/nix/store` links, and asserts none survive. It also sets
   `CI=true` so pnpm replaces an existing layout without a TTY.
5. **One recovery text.** `jackpkgs_link`, `warnDanglingNodeModules`, the
   devshell hint and the hook refusals all name `jackpkgs-node-install` (a
   writable install; offline while the lockfile matches) or, for a dangling or
   foreign farm whose lockfile still matches, `jackpkgs-node-link`.

Out of scope: the `capture-node-modules` CLI seam (#369), publishing Pulumi
provider plugins (#526), `nodeModulesBin` (#202).

## Alternatives Considered

### B. Automatic per-checkout install in the shellHook

Run `jackpkgs-node-install` when `node_modules` is absent. Real, writable,
pnpm-native, workspace links relative inside the checkout. Rejected as the
default: it costs seconds on a shellHook that otherwise returns instantly, a
first unpack of the pinned store (GBs) per host, and it needs the network the
moment the lockfile moved. It is also not write-safe by construction: pnpm
hardlinks from a content-addressed store shared by every checkout on the host,
so an in-place edit of a file under `node_modules` edits every checkout's copy.
Kept as the explicit route when a developer needs to change dependencies.

### C. Out-of-tree tree plus `NODE_PATH` / tsconfig paths

Materialise the tree outside the checkout (the #379 proposal) and point tools at
it. Rejected: Node's ESM resolver, tsc, vitest and Pulumi's loader resolve from
the importing file's location and ignore `NODE_PATH`; each tool would need its
own redirect, which is more interface than a link farm, and Pulumi has none.

### D. Wrap `pnpm` to refuse mutating commands when a foreign link exists

A mechanical chokepoint for hand-run `pnpm install`. Not taken now: it shadows the
most-used tool in the devshell and makes every pnpm call depend on a wrapper to
protect against a state (a foreign link) that ensure + install already remove
before pnpm runs. Reserved: if hand-made foreign links keep appearing after a
shell has entered, add it; the shellHook warning names it.

## Consequences

### Benefits

- A fresh worktree works after `nix develop` with no manual step, for tsc,
  vitest and Pulumi; workspace packages resolve to the worktree, checked.
- No jackpkgs path writes through a link; the store is read-only, so an
  accidental `pnpm install` against the farm fails rather than reaching another
  checkout.
- One recovery instruction.

### Trade-offs

- The farm is not pnpm-writable: a developer changing dependencies runs
  `jackpkgs-node-install` (one command, named in every message).
- `jackpkgs-node-link` removes a hand-made link to another checkout without
  asking. That is the point (the link is the hazard), and removal of the link
  never touches its target.
- Undeclared imports still walk up past a worktree nested under the main
  checkout (Node has no boundary). The postcondition covers declared workspace
  dependencies only; the residual is documented, not hidden.

### Risks & Mitigations

- The shellHook now mutates the checkout in two states. It only acts when
  `node_modules` is absent or holds foreign/dangling links, never on a real
  install, and a refusal prints the exact command.
- Postcondition false positives (a `workspace:` dependency whose package is
  outside the configured package list): the assertion is generated from the same
  package list the links use, so the two cannot disagree.

## Related

ADR-028, ADR-040, ADR-047; jackpkgs#379, #450, #467, #502, #526, #369;
room-of-requirement/seven#1263, #1068; jmmaloney4/garden#3645.
