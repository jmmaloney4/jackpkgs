# ADR-054: `jackpkgs.openspec` — validate `openspec/` in the sandbox, presets included

## Status

Proposed (2026-12-23).

## Context

garden, zeus and seven each copy `nix/openspec-check.sh` (ergodicsystems/hq#434)
and wire it as a `checks.openspec-validate` `runCommand` over a fileset of
`openspec/` only. The script asserts `schema: spec-driven` (the CLI accepts an
unknown schema name), runs `openspec validate --all --strict` and `--archived`,
then proves the validator is looking at something with negative controls: a
requirement without SHALL/MUST and an archived change with an unchecked task
must each be refused, and a fixture that was not built must not count as a
refusal.

OpenSpec 2.4 adds presets: `openspec/config.yaml` may list
`presets: [{repo, sha, use}]`, a shared collection of rules, context and
lifecycle actions. A spike (ergodicsystems/hq#434, 2026-12-23) found:

- Offline, `validate` fails loudly ("can't reach its git host"). It works if
  the collection is already at
  `${XDG_DATA_HOME:-$HOME/.local/share}/openspec/presets/<name>-<hash>/<sha>/`.
  From the CLI source (2.4.2, `src/core/presets/download.ts`): `<name>` is the
  last path segment of the repo URL without `.git`, characters outside
  `[\w.-]` replaced by `-`, cut to 40; `<hash>` is the first 12 hex digits of
  sha256 of the URL **as written in config.yaml**. The CLI trusts the directory
  name, not its content.
- 2.2.0 and 2.3.0 silently ignore `presets:`, so a pass would mean the rules
  were never read.
- A lifecycle-action name collision between a preset and the repo makes
  `validate --all` fail (loud, nothing to add).

## Decision

Add `modules/flake-parts/openspec.nix` (`flakeModules.openspec`, also in
`default`, off unless `jackpkgs.openspec.enable`), backed by
`lib/openspec-check.{nix,sh}`.

Consumer interface:

- `jackpkgs.openspec.enable` (default `false`).
- `jackpkgs.openspec.root`: directory holding `openspec/` (default
  `jackpkgs.projectRoot`). Only `openspec/` enters the check's source.
- `jackpkgs.openspec.presets.<repo-url> = { src; rev; }`: the URL spelled
  exactly as config.yaml spells it, `src` a checkout of commit `rev` (a
  `flake = false` input), `rev` a full lowercase commit hash (40 or 64 hex,
  enforced by the option type).
- per system `jackpkgs.openspec.package`, default `jackpkgs` OpenSpec.

Outputs: `checks.openspec-validate`, `jackpkgs.outputs.openspecDevShell`
(the CLI, appended to `jackpkgs.shell.inputsFrom`).

What the check refuses, each with a one-line message naming the cause
(`lib/openspec-check.sh`, observed by `tests/openspec-check.nix`):

1. missing or wrong `schema:`;
2. a presets entry by `path`, or without `repo` and `sha`;
3. a presets entry whose URL has no `presets` entry in the module (the message
   names the URL and the line to add);
4. config.yaml's `sha` differs from the provided `rev`;
5. a presets link and a CLI older than 2.4.0;
6. `validate --all --strict` / `--archived` failures;
7. negative controls: the two existing ones, plus a sha mismatch (proved
   against a synthetic collection, so the control exists even for a consumer
   with no presets) and a link with no provided source.

The check seeds the CLI's cache in a private `XDG_DATA_HOME`; the machine's
own cache, config and telemetry never decide the outcome.

## Design it twice

**Design A (chosen): URL-keyed attrset of `{ src, rev }`.** The consumer states
what config.yaml says (the URL) and what the build has (a checkout and its
commit). Interface: three options. Hides the cache directory name, seeding, the
sha comparison, the version floor and the hermetic environment. The URL key is
the one fact the CLI keys its cache on, so there is nothing to guess; `rev` is
separate so a flake input (`inputs.x.rev`), `fetchgit` or any other source
works, and a dirty input without `rev` fails evaluation.

**Design B: a list of flake inputs, the URL read from the input itself.**
Shorter for the consumer (`presets = [inputs.openspec-presets]`). Rejected: a
flake input does not carry its URL (`sourceInfo` has `rev`, `narHash`,
`lastModified`, no owner/repo), and config.yaml may spell the same repo several
ways (`https://…`, `….git`, `ssh://…`) with different cache keys, so the module
would have to guess the spelling. A guess that is wrong reads as "collection
missing" at best. It also ties the module to the flake-input shape.

Also considered: no seed, and fetch the collection at check time (`fetchgit`
with a hash, or network in the sandbox). Rejected: a private repository cannot
be fetched in the sandbox, and a hash to maintain next to the input is a second
source of truth for the same commit.

Also considered: extracting the check script into every consumer from a shared
file. Rejected: this is what the three repos do today, and the preset seeding,
the version floor and the sha assertion are the parts they would each get
wrong.

## Consequences

### Benefits

- One maintained check; a consumer deletes its copy of `openspec-check.sh`.
- A preset bump is one PR in the collection, `openspec preset update` in the
  repo and a flake-input bump; the check refuses the three being out of step.
- Unrelated edits do not rebuild the check.

### Trade-offs

- The check mirrors the CLI's cache-directory naming for URL forms of
  `scheme://host/path` whose last segment is `[A-Za-z0-9_.-]+`; any other URL
  (scp-style, odd characters) is refused rather than approximated. If a future
  CLI changes `presetCollectionDir`, a mismatch surfaces as "isn't downloaded
  yet" from the CLI, which the pass-case test with the real CLI catches on a
  version bump.
- An entry in `presets` that config.yaml does not link is ignored, so an input
  can land before the link does.

### Not built (fog)

- Seeding the developer's own `~/.local/share/openspec/presets` from the
  devshell (an agent without network needs it, or one `openspec list`). It
  writes outside the checkout; left for a consumer-driven follow-up.
