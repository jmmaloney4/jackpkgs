# Behavioural tests for jackpkgsLib.nodejs.mkWorkspaceRuntime.
#
# The string-level assertions in tests/checks.nix freeze the *shape* of the
# generated script; these run it against a synthetic workspace so the linking
# semantics are checked directly.  Issue #358 (a `ln -sfn` that nested into an
# existing real `node_modules` instead of replacing it) was invisible to the
# string tests because the emitted script looked exactly right.
{
  lib,
  pkgs,
}: let
  helpers = import ../lib/nodejs-helpers.nix {inherit lib;};

  workspaceRoot = ./fixtures/nodejs-runtime/workspace;
  # "packages/needs quoting" is load-bearing, not decoration: lib.escapeShellArg
  # returns a path unquoted when it matches [[:alnum:],._+:@%/-] and
  # single-quoted otherwise, so only a package path outside that class exercises
  # the quoting of the emitted link target.  With "packages/app" alone, a target
  # built as "$(pwd)/<esc>" and one built as "$(pwd)"/<esc> are byte-identical.
  packages = ["packages/app" "packages/lib" "packages/needs quoting"];

  # Stands in for the derivation built by jackpkgs.nodejs: root dependencies
  # under $out/node_modules plus a package-local tree under
  # $out/<pkg>/node_modules (the output contract from ADR-028).
  nodeModules = pkgs.runCommand "test-fake-node-modules" {} ''
    mkdir -p "$out/node_modules/left-pad" "$out/node_modules/@scope/util" "$out/node_modules/.bin"
    echo root-dep > "$out/node_modules/left-pad/marker"
    echo scoped-dep > "$out/node_modules/@scope/util/marker"

    mkdir -p "$out/packages/app/node_modules/@pulumi/kubernetes"
    echo pkg-local-dep > "$out/packages/app/node_modules/@pulumi/kubernetes/marker"
  '';

  runtime = helpers.nodejs.mkWorkspaceRuntime {
    inherit nodeModules workspaceRoot packages;
  };

  # The hook runtime (jackpkgs#502) pinned to the lockfile "lock-v1\n".
  pinnedLock = "lock-v1\n";
  hookRuntime = helpers.nodejs.mkHookRuntime {
    inherit nodeModules workspaceRoot packages;
    lockfileHash = builtins.hashString "sha256" pinnedLock;
    sha256sum = "${pkgs.coreutils}/bin/sha256sum";
    hookName = "tsc";
  };

  # The CI linker (room-of-requirement/seven#1068), pinned to the same lockfile.
  # Each script runs in a subshell so a refusal's exit is observable.
  ciLink = helpers.nodejs.mkCiNodeModulesLink {
    inherit nodeModules workspaceRoot packages;
    lockfileHash = builtins.hashString "sha256" pinnedLock;
    sha256sum = "${pkgs.coreutils}/bin/sha256sum";
  };
  ciLinkRefuses = code: ''
    rc=0
    (set -euo pipefail; ${ciLink}) 2> stderr || rc=$?
    if [ "$rc" -ne ${toString code} ]; then
      echo "FAIL: ci-node-modules-link exited $rc, expected refusal ${toString code}" >&2
      cat stderr >&2
      exit 1
    fi
    grep -q '^ci-node-modules-link: ' stderr
  '';

  # Every case runs the same runtime script over a writable copy of the
  # workspace fixture; only the pre-existing on-disk state differs.
  mkRuntimeTest = {
    name,
    setup ? "",
    runtimeInvocations ? 1,
    assertions,
    script ? runtime,
  }:
    pkgs.runCommand "test-node-workspace-runtime-${name}" {} ''
      mkdir -p work
      cp -R ${workspaceRoot}/. work/
      chmod -R u+w work
      cd work

      ${setup}

      ${lib.concatStringsSep "\n" (lib.genList (_: script) runtimeInvocations)}

      ${assertions}

      echo "✅ mkWorkspaceRuntime: ${name}"
      touch "$out"
    '';

  # Assertions that must hold after any successful run, whatever the starting
  # state was.
  commonAssertions = ''
    # Package-local dependencies come from the pinned tree, not from a nested
    # node_modules/node_modules.
    test -L packages/app/node_modules
    test ! -e packages/app/node_modules/node_modules
    grep -qx pkg-local-dep packages/app/node_modules/@pulumi/kubernetes/marker

    # Root dependencies, scoped and unscoped.
    test -L node_modules/left-pad
    grep -qx root-dep node_modules/left-pad/marker
    test -L node_modules/@scope/util
    grep -qx scoped-dep node_modules/@scope/util/marker

    # Workspace packages resolve to the checkout, by package.json name.
    test -L node_modules/@test/app
    test -f node_modules/@test/app/package.json
    test -L node_modules/lib
    test -f node_modules/lib/package.json

    # Assert the *target itself*, not merely that it resolves.  A target that
    # picked up literal quote characters from interpolating lib.escapeShellArg
    # inside a double-quoted string would be a dangling symlink, which the
    # `test -f` above catches only because these paths happen to need no
    # escaping.  Pinning the exact target keeps the guard honest.
    test "$(readlink node_modules/@test/app)" = "$PWD/packages/app"
    test "$(readlink node_modules/lib)" = "$PWD/packages/lib"

    # The case that actually distinguishes the two quoting forms.  Against the
    # old form, which interpolated the escaped path inside the double quotes,
    # this target was the literal $PWD/'packages/needs quoting' (quotes and
    # all) and the link dangled.
    test -L "node_modules/@test/needs-quoting"
    test -f "node_modules/@test/needs-quoting/package.json"
    test "$(readlink "node_modules/@test/needs-quoting")" = "$PWD/packages/needs quoting"
  '';
in {
  # The issue #358 regression: `pnpm install` leaves real per-package
  # node_modules directories behind, and `ln -sfn` linked *into* them.
  testReplacesRealNodeModulesDirectories = mkRuntimeTest {
    name = "replaces-real-directories";
    setup = ''
      # What pnpm leaves in a working copy, including a stale link into a
      # deleted worktree — the shape that produced the confusing
      # "Cannot find module '@pulumi/kubernetes'" failure.
      mkdir -p packages/app/node_modules
      ln -s /nonexistent/deleted-worktree/pulumi packages/app/node_modules/@pulumi
      mkdir -p node_modules/left-pad
      echo stale > node_modules/left-pad/marker
    '';
    assertions = ''
      ${commonAssertions}

      # The pre-existing directory was replaced, not linked into: the stale
      # @pulumi link is gone and the destination points at the pinned tree.
      test "$(readlink packages/app/node_modules)" = "${nodeModules}/packages/app/node_modules"
      test "$(readlink node_modules/left-pad)" = "${nodeModules}/node_modules/left-pad"
    '';
  };

  # A second run must be a no-op rather than re-nesting under the symlink it
  # created on the first pass.
  testIdempotentAcrossRuns = mkRuntimeTest {
    name = "idempotent";
    setup = ''
      mkdir -p packages/app/node_modules
    '';
    runtimeInvocations = 2;
    assertions = commonAssertions;
  };

  # A scope directory left over as a symlink into the read-only store would
  # make every link inside it fail with EACCES.
  testReplacesSymlinkedScopeDirectory = mkRuntimeTest {
    name = "symlinked-scope-dir";
    setup = ''
      mkdir -p node_modules
      ln -s ${nodeModules}/node_modules/@scope node_modules/@scope
    '';
    assertions = ''
      ${commonAssertions}

      test ! -L node_modules/@scope
      test -d node_modules/@scope
    '';
  };

  # The clean-checkout path stays green.
  testFreshCheckout = mkRuntimeTest {
    name = "fresh-checkout";
    assertions = commonAssertions;
  };

  # jackpkgs#430: an npm dependency shipping a bin named like a nix-provisioned
  # tool (the `pulumi` shim) must not shadow it, while every unlisted bin keeps
  # project-first resolution.
  testNixOwnedBinsBeatNodeModulesBin = let
    fakeBin = name: marker:
      pkgs.runCommand "fake-${name}-${marker}" {} ''
        mkdir -p "$out/bin"
        printf '#!/bin/sh\necho ${marker}\n' > "$out/bin/${name}"
        chmod +x "$out/bin/${name}"
      '';
    nixPulumi = fakeBin "pulumi" "nix";
    npmBin = pkgs.runCommand "fake-node-modules-bin" {} ''
      mkdir -p "$out"
      for n in pulumi tsc; do
        printf '#!/bin/sh\necho npm\n' > "$out/$n"
        chmod +x "$out/$n"
      done
    '';
  in
    pkgs.runCommand "test-node-nix-owned-bins" {} ''
      export PATH="${nixPulumi}/bin:$PATH"
      # What the nodejs shellHook does first: project bins go to the front.
      export PATH="${npmBin}:$PATH"
      test "$(command -v pulumi)" = "${npmBin}/pulumi"   # the bug, reproduced

      ${helpers.nodejs.prependNixOwnedBins [nixPulumi]}

      test "$(command -v pulumi)" = "${nixPulumi}/bin/pulumi"
      test "$(pulumi)" = nix
      # Not listed => still project-first.
      test "$(command -v tsc)" = "${npmBin}/tsc"

      # No owned bins => the hook contributes nothing at all.
      test -z "${helpers.nodejs.prependNixOwnedBins []}"

      echo "✅ nixOwnedBins precedence"
      touch "$out"
    '';

  # pre-commit.nix embeds the runtime in writeShellApplication wrappers, so the
  # emitted shell has to survive `set -euo pipefail` plus shellcheck.
  testShellcheckClean = pkgs.writeShellApplication {
    name = "test-node-workspace-runtime-shellcheck";
    text = runtime;
  };

  # jackpkgs#450: dangling node_modules links (an older pinned tree, since
  # garbage-collected) are reported once, with a count and an example; a
  # healthy or link-free checkout prints nothing.
  testWarnDanglingNodeModules = pkgs.runCommand "test-node-warn-dangling" {} ''
    gone=/nix/store/00000000000000000000000000000000-node_modules
    mkdir -p work/node_modules/@scope work/packages/app work/deploy/services/svc work/packages/ok
    cd work
    ln -s "$gone/node_modules/left-pad" node_modules/left-pad
    ln -s "$gone/node_modules/@scope/util" node_modules/@scope/util
    ln -s "$gone/packages/app/node_modules" packages/app/node_modules
    ln -s "$gone/deploy/services/svc/node_modules" deploy/services/svc/node_modules
    # A live link and a real directory are not reported.
    ln -s "$PWD/packages/ok" node_modules/ok
    mkdir -p packages/ok/node_modules

    # The stdenv builder may already set some glob options; the snippet must
    # leave whatever it found unchanged.
    globs_before="$(shopt -p nullglob dotglob || true)"
    # Grouped: the snippet ends in a newline, so a bare trailing `2>` would be
    # a standalone redirection and capture nothing.
    {
      ${helpers.nodejs.warnDanglingNodeModules}
    } 2> stderr
    grep -q '^jackpkgs: 4 node_modules link(s) point at a Nix store path that no longer exists' stderr
    grep -q 'pnpm install --frozen-lockfile' stderr
    # The subshell kept the glob options to itself.
    if [ "$(shopt -p nullglob dotglob || true)" != "$globs_before" ]; then
      echo "FAIL: glob options leaked" >&2; exit 1
    fi

    rm node_modules/left-pad node_modules/@scope/util packages/app/node_modules deploy/services/svc/node_modules
    {
      ${helpers.nodejs.warnDanglingNodeModules}
    } 2> stderr
    test ! -s stderr

    # A root node_modules that is itself a dangling link is reported too.
    rm -rf node_modules
    ln -s "$gone/node_modules" node_modules
    {
      ${helpers.nodejs.warnDanglingNodeModules}
    } 2> stderr
    grep -q '^jackpkgs: 1 node_modules link(s) point at a Nix store path that no longer exists' stderr

    if [ -n "''${jackpkgs_dangling+x}" ]; then
      echo "FAIL: jackpkgs_dangling leaked into the shell" >&2; exit 1
    fi

    echo "✅ warnDanglingNodeModules"
    touch "$out"
  '';

  testWarnDanglingShellcheckClean = pkgs.writeShellApplication {
    name = "test-node-warn-dangling-shellcheck";
    text = helpers.nodejs.warnDanglingNodeModules;
  };

  # --- mkHookRuntime (jackpkgs#502) -----------------------------------------

  # State 2: the lockfile matches the pinned tree, so the hook links it exactly
  # as mkWorkspaceRuntime does.
  testHookLinksPinnedTreeWhenLockfileMatches = mkRuntimeTest {
    name = "hook-lockfile-matches";
    script = hookRuntime;
    setup = ''
      printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
    '';
    # Second pass: node_modules/.modules.yaml is now absent or a store link,
    # never mistaken for an own install.
    runtimeInvocations = 2;
    assertions = commonAssertions;
  };

  # State 3: the checkout's lockfile moved on (a PR added a dependency). The
  # hook must refuse with the remedy before touching node_modules, rather than
  # run tsc/vitest against a tree that lacks the new package.
  testHookRefusesStaleLockfile = mkRuntimeTest {
    name = "hook-lockfile-stale";
    script = "";
    setup = ''
      printf 'lock-v2\n' > pnpm-lock.yaml
      if (${hookRuntime}) 2> stderr; then
        echo "FAIL: hook runtime accepted a lockfile it was not built from" >&2
        exit 1
      fi
      grep -q 'pnpm-lock.yaml changed' stderr
      grep -q 'pnpm install' stderr
      grep -q '^jackpkgs: tsc:' stderr
    '';
    assertions = ''
      test ! -e node_modules
      test ! -e packages/app/node_modules
    '';
  };

  # A node_modules that is itself a symlink (to a store tree or another
  # checkout) is not this checkout's install, even though .modules.yaml
  # resolves to a regular file through it: the lockfile check still applies.
  testHookIgnoresSymlinkedNodeModules = mkRuntimeTest {
    name = "hook-symlinked-node-modules";
    script = "";
    setup = ''
      printf 'lock-v2\n' > pnpm-lock.yaml
      mkdir -p elsewhere
      : > elsewhere/.modules.yaml
      ln -s elsewhere node_modules
      if (${hookRuntime}) 2> stderr; then
        echo "FAIL: hook runtime treated a symlinked node_modules as an own install" >&2
        exit 1
      fi
      grep -q 'pnpm-lock.yaml changed' stderr
    '';
    assertions = ''
      test -L node_modules
      test -f elsewhere/.modules.yaml
    '';
  };

  # State 1: a real `pnpm install` is used as-is, even when the lockfile no
  # longer matches the pinned tree, and nothing in it is replaced by a store
  # link (the replacement is what broke the developer's next `pnpm install`).
  testHookPrefersOwnInstall = mkRuntimeTest {
    name = "hook-own-install";
    script = hookRuntime;
    setup = ''
      printf 'lock-v2\n' > pnpm-lock.yaml
      mkdir -p node_modules/left-pad node_modules/.bin packages/app/node_modules
      echo own-install > node_modules/left-pad/marker
      : > node_modules/.modules.yaml
    '';
    assertions = ''
      test ! -L node_modules/.modules.yaml
      test ! -L node_modules/left-pad
      grep -qx own-install node_modules/left-pad/marker
      test ! -L packages/app/node_modules
      test ! -e node_modules/@scope
      case ":$PATH:" in
        *":$PWD/node_modules/.bin:"*) ;;
        *) echo "FAIL: own install's .bin not on PATH" >&2; exit 1 ;;
      esac
    '';
  };

  # --- mkCiNodeModulesLink (room-of-requirement/seven#1068) ------------------

  # The one accepted state: the lockfile is the pinned one and there is no
  # install. The tree is linked exactly as mkWorkspaceRuntime links it; a
  # second run over its own links is accepted too.
  testCiLinkLinksPinnedTree = mkRuntimeTest {
    name = "ci-link-links";
    script = "(set -euo pipefail; ${ciLink})";
    setup = ''
      printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
    '';
    runtimeInvocations = 2;
    assertions = commonAssertions;
  };

  # Not at the workspace root: refuse, write nothing.
  testCiLinkRefusesOutsideRoot = mkRuntimeTest {
    name = "ci-link-no-lockfile";
    script = "";
    setup = ciLinkRefuses 2;
    assertions = ''
      test ! -e node_modules
    '';
  };

  # The checkout's lockfile is not the one the tree was built from: refuse
  # before linking anything; never fall back to an install.
  testCiLinkRefusesStaleLockfile = mkRuntimeTest {
    name = "ci-link-stale-lockfile";
    script = "";
    setup = ''
      printf 'lock-v2\n' > pnpm-lock.yaml
      ${ciLinkRefuses 3}
    '';
    assertions = ''
      test ! -e node_modules
      test ! -e packages/app/node_modules
    '';
  };

  # A real install is never replaced, even when the lockfile matches.
  testCiLinkRefusesOwnInstall = mkRuntimeTest {
    name = "ci-link-own-install";
    script = "";
    setup = ''
      printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
      mkdir -p node_modules/left-pad
      echo own-install > node_modules/left-pad/marker
      : > node_modules/.modules.yaml
      ${ciLinkRefuses 4}
    '';
    assertions = ''
      test ! -L node_modules/left-pad
      grep -qx own-install node_modules/left-pad/marker
      test ! -e packages/app/node_modules
    '';
  };

  testCiLinkShellcheckClean = pkgs.writeShellApplication {
    name = "test-ci-node-modules-link-shellcheck";
    text = ciLink;
  };

  testHookShellcheckClean = pkgs.writeShellApplication {
    name = "test-node-hook-runtime-shellcheck";
    text = hookRuntime;
  };
}
