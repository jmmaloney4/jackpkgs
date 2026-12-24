# Behavioral tests for jackpkgsLib.nodejs.mkWorkspaceRuntime.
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
  # The developer-facing linker (`jackpkgs-node-link`), as the shellHook runs it.
  devLink = helpers.nodejs.mkCiNodeModulesLink {
    inherit nodeModules workspaceRoot packages;
    name = "jackpkgs-node-link";
    lockfileHash = builtins.hashString "sha256" pinnedLock;
    sha256sum = "${pkgs.coreutils}/bin/sha256sum";
  };
  pkgsLib = import ../lib {inherit pkgs;};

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
  # A sibling stands in for the main checkout: it holds a populated
  # node_modules and a stale copy of the workspace package `lib`, and the
  # checkout under test is nested inside it exactly as
  # <repo>/.claude/worktrees/<slug> is, so Node's walk-up reaches it.
  mkNestedTest = {
    name,
    ws ? workspaceRoot,
    setup ? "",
    script ? runtime,
    # Shell run after the script (or in place of it when `expectFail` is set).
    assertions,
    expectFail ? false,
  }:
    pkgs.runCommand "test-node-workspace-runtime-${name}" {nativeBuildInputs = [pkgs.nodejs];} ''
      mkdir -p main/node_modules/lib main/node_modules/tools main/node_modules/left-pad main/node_modules/only-in-main main/packages/app/node_modules/sentinel
      echo '{"name":"lib","main":"index.js"}' > main/node_modules/lib/package.json
      echo MAIN > main/node_modules/left-pad/marker
      echo MAIN > main/packages/app/node_modules/sentinel/marker
      mkdir -p main/.claude/worktrees/wt
      cp -R ${ws}/. main/.claude/worktrees/wt/
      chmod -R u+w main
      top="$PWD"
      main="$top/main"
      # Everything under main outside the nested checkout, with link targets.
      snapshot() { (cd "$main" && find . -path ./.claude -prune -o -printf '%p %y %s %l\n' | sort); }
      unchanged() { snapshot > "$top/main.after"; cmp "$top/main.before" "$top/main.after"; }
      snapshot > "$top/main.before"
      cd main/.claude/worktrees/wt

      ${setup}

      ${
        if expectFail
        then ''
          rc=0
          (set -euo pipefail; ${script}) 2> stderr || rc=$?
          if [ "$rc" -eq 0 ]; then echo "FAIL: expected a refusal" >&2; exit 1; fi
        ''
        else "(set -euo pipefail; ${script})"
      }

      ${assertions}

      # Whatever happened above, the other checkout is exactly as it was.
      unchanged
      echo "✅ ADR-058: ${name}"
      touch "$out"
    '';
  # A checkout with an install of its own is left byte-for-byte as it is: no
  # farm, no pruning, no deletion, no message when quiet (the shellHook's mode),
  # and a refusal naming the directory when run by hand.
  mkOwnInstallTest = {
    name,
    ownDirs,
  }:
    pkgs.runCommand "test-node-link-own-install-${name}" {} ''
      mkdir -p work && cp -R ${workspaceRoot}/. work/ && chmod -R u+w work && cd work
      printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
      for d in ${lib.concatStringsSep " " (map lib.escapeShellArg ownDirs)}; do
        mkdir -p "$d/.pnpm" "$d/real-dep"
        echo own-install > "$d/real-dep/marker"
        echo own-lock > "$d/.modules.yaml"
        # a link next to the install, to another place: still not touched
        ln -s /nonexistent/elsewhere "$d/dangling-link"
      done
      snapshot() { find . -printf '%p %y %s %l\n' | sort | sha256sum; }
      before="$(snapshot)"
      (set -euo pipefail; JACKPKGS_NODE_LINK_QUIET=1; export JACKPKGS_NODE_LINK_QUIET; ${devLink}) > ../out.txt 2> ../err.txt
      test ! -s ../out.txt && test ! -s ../err.txt
      test "$before" = "$(snapshot)"
      rc=0
      (set -euo pipefail; ${devLink}) 2> ../err.txt || rc=$?
      test "$rc" -eq 4
      grep -q 'leaving it exactly as it is' ../err.txt
      test "$before" = "$(snapshot)"
      echo "✅ jackpkgs-node-link leaves an own install alone: ${name}"
      touch "$out"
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
    grep -q 'jackpkgs-node-link ' stderr
    grep -q 'jackpkgs-node-install ' stderr
    if grep -q 'pnpm install' stderr; then echo 'FAIL: dangling notice still names a bare pnpm install' >&2; exit 1; fi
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

  # --- ADR-058: nothing may reach another checkout; workspace packages -------
  # --- resolve to this one -----------------------------------------------------

  # The hand-made links agents create today: node_modules (and a package's
  # node_modules) pointing into the main checkout, plus an entry link inside a
  # real node_modules.  Every one is removed (the link only) and nothing under
  # main changes; the pinned tree and the worktree's own packages take over.
  testHandMadeLinksToAnotherCheckoutAreRemoved = mkNestedTest {
    name = "foreign-links-removed";
    setup = ''
      ln -s "$main/node_modules" node_modules
      ln -s "$main/packages/app/node_modules" packages/app/node_modules
      # lib has no per-package tree in the pinned store, so the runtime never
      # replaces this one; it must still not survive.
      ln -s "$main/packages/app/node_modules" packages/lib/node_modules
    '';
    assertions = ''
      test -d node_modules && test ! -L node_modules
      test ! -e node_modules/only-in-main
      test ! -e packages/app/node_modules/sentinel
      test ! -L packages/lib/node_modules
      test "$(readlink node_modules/left-pad)" = "${nodeModules}/node_modules/left-pad"
    '';
  };

  # An entry link left inside a real node_modules (a partial hand-made farm, or
  # an entry the new tree dropped) used to survive: the runtime only replaced
  # the entries it knew about, so Node silently resolved main's package.
  testStaleAndForeignEntriesDoNotSurvive = mkNestedTest {
    name = "stale-entries";
    setup = ''
      mkdir -p node_modules
      ln -s "$main/node_modules/only-in-main" node_modules/only-in-main
      ln -s /nix/store/00000000000000000000000000000000-node_modules/node_modules/gone node_modules/gone
    '';
    assertions = ''
      test ! -e node_modules/only-in-main && test ! -L node_modules/only-in-main
      test ! -L node_modules/gone
    '';
  };

  # The walk-up case itself (seven#1263).  The checkout sits inside main, whose
  # node_modules holds a stale `lib`.  With `lib` linked, Node resolves it to
  # THIS checkout's source.
  testWorkspacePackageResolvesToThisCheckout = mkNestedTest {
    name = "resolves-to-checkout";
    assertions = ''
      resolved="$(cd packages/app && node -p "require('fs').realpathSync(require.resolve('lib/package.json'))")"
      test "$resolved" = "$PWD/packages/lib/package.json" || { echo "FAIL: lib resolved to $resolved" >&2; exit 1; }
    '';
  };

  # A runtime whose package list omits a workspace package that a listed one
  # depends on leaves that dependency to the walk-up.  It used to pass and run
  # main's `lib`; it now refuses, naming both packages.
  testRefusesWhenAWorkspaceDependencyWouldResolveElsewhere = mkNestedTest {
    name = "refuses-walk-up";
    script = helpers.nodejs.mkWorkspaceRuntime {
      inherit nodeModules workspaceRoot;
      packages = ["packages/app"];
    };
    expectFail = true;
    assertions = ''
      grep -q 'workspace package lib (needed by packages/app) does not resolve to this checkout' stderr
      grep -q 'resolves to .*/main/node_modules/lib, outside this checkout' stderr
    '';
  };

  # jackpkgs_assert_resolves tells "resolves outside" (1) from "resolves
  # nowhere" (2), which the runtime treats differently for a package it links.
  testAssertResolvesReportsMissingAsUnresolved = pkgs.runCommand "test-node-assert-resolves-missing" {} ''
    mkdir -p work
    cp -R ${workspaceRoot}/. work/
    chmod -R u+w work
    cd work
    (set -euo pipefail; ${runtime})
    rm node_modules/lib
    rc=0
    (
      set -euo pipefail
      ${helpers.linkHelpers}
      jackpkgs_root="$(pwd -P)"
      jackpkgs_assert_resolves packages/app lib
    ) 2> stderr || rc=$?
    test "$rc" -eq 2
    echo "✅ ADR-058: missing link is reported as unresolved"
    touch "$out"
  '';

  # A farm left by an older pinned tree is replaced as a whole.
  testOlderFarmIsReplaced = mkRuntimeTest {
    name = "older-farm";
    setup = ''
      old=/nix/store/00000000000000000000000000000000-node_modules
      mkdir -p node_modules/@scope packages/app
      ln -s "$old/node_modules/left-pad" node_modules/left-pad
      ln -s "$old/node_modules/dropped-in-new-tree" node_modules/dropped-in-new-tree
      ln -s "$old/node_modules/@scope/util" node_modules/@scope/util
      ln -s "$old/packages/app/node_modules" packages/app/node_modules
    '';
    assertions = ''
      ${commonAssertions}
      test ! -L node_modules/dropped-in-new-tree
      test ! -e node_modules/dropped-in-new-tree
    '';
  };

  # --- jackpkgs-node-link: what the shellHook runs in every shell ----------------

  testNodeLinkLeavesRootInstallAlone = mkOwnInstallTest {
    name = "root";
    ownDirs = ["node_modules"];
  };
  testNodeLinkLeavesPackageInstallAlone = mkOwnInstallTest {
    name = "package";
    ownDirs = ["packages/app/node_modules"];
  };
  testNodeLinkLeavesRootAndPackageInstallAlone = mkOwnInstallTest {
    name = "root-and-package";
    ownDirs = ["node_modules" "packages/app/node_modules"];
  };

  # The removal rule touches links only, one at a time: a real directory with
  # a marker sitting next to the unwanted links is unchanged.
  testNodeLinkRemovesLinksOnlyNeverRealDirectories = pkgs.runCommand "test-node-link-links-only" {} ''
    mkdir -p work && cp -R ${workspaceRoot}/. work/ && chmod -R u+w work && cd work
    printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
    mkdir -p ../other/node_modules/dep && echo keep > ../other/node_modules/dep/marker
    mkdir -p packages/lib/node_modules/real-dep && echo mine > packages/lib/node_modules/real-dep/marker
    ln -s "$PWD/../other/node_modules" packages/app/node_modules
    # packages/lib holds real content, so the linker stops before linking.
    rc=0
    (set -euo pipefail; ${devLink}) 2> err || rc=$?
    test "$rc" -eq 4
    test -f packages/lib/node_modules/real-dep/marker
    test -f ../other/node_modules/dep/marker
    # Without it, the foreign link goes (the link only) and the farm is built.
    rm -rf packages/lib/node_modules
    (set -euo pipefail; ${devLink}) 2> err
    test ! -L packages/app/node_modules || test "$(readlink packages/app/node_modules)" = "${nodeModules}/packages/app/node_modules"
    test -f ../other/node_modules/dep/marker
    echo "✅ jackpkgs-node-link removes links only"
    touch "$out"
  '';

  # Tools write caches into the farm's own real directory (vite and vitest
  # default to node_modules/.vite).  That must not turn a farm into an
  # "install" that is never refreshed: the next entry still repairs it.
  testNodeLinkFarmWithToolCacheIsStillAFarm = pkgs.runCommand "test-node-link-farm-tool-cache" {} ''
    mkdir -p work && cp -R ${workspaceRoot}/. work/ && chmod -R u+w work && cd work
    printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
    (set -euo pipefail; ${devLink})
    mkdir -p node_modules/.vite/deps && echo cache > node_modules/.vite/deps/x
    ln -s /nix/store/00000000000000000000000000000000-node_modules/node_modules/gone node_modules/gone
    (set -euo pipefail; ${devLink}) 2> ../err.txt
    test ! -L node_modules/gone
    test -f node_modules/.vite/deps/x
    test "$(readlink node_modules/left-pad)" = "${nodeModules}/node_modules/left-pad"
    echo "✅ jackpkgs-node-link: a farm with a tool cache is still a farm"
    touch "$out"
  '';

  # A workspace package directory that is itself a link into another checkout:
  # nothing under it is removed or written (prune and link both refuse).
  testRefusesToPruneOrLinkThroughALinkedPackageDirectory = mkNestedTest {
    name = "linked-package-dir";
    setup = ''
      mkdir -p "$main/packages/app-real/node_modules"
      ln -s /nix/store/00000000000000000000000000000000-node_modules/x "$main/packages/app-real/node_modules/stale"
      rm -rf packages/app
      ln -s "$main/packages/app-real" packages/app
      # The setup above is part of "main as it was".
      snapshot > "$top/main.before"
    '';
    expectFail = true;
    assertions = ''
      grep -q 'refusing to write' stderr
    '';
  };

  # Two shells entering one worktree at the same time both finish with a
  # correct farm, and neither leaves a link inside a package's source tree
  # (an `ln -s` onto an existing link to a directory writes inside its target).
  testNodeLinkConcurrentEntry = pkgs.runCommand "test-node-link-concurrent" {} ''
    mkdir -p work && cp -R ${workspaceRoot}/. work/ && chmod -R u+w work && cd work
    printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
    for round in 1 2 3 4 5 6 7 8; do
      rm -rf node_modules packages/app/node_modules
      ( for i in 1 2 3 4 5; do (set -euo pipefail; JACKPKGS_NODE_LINK_QUIET=1; export JACKPKGS_NODE_LINK_QUIET; ${devLink}) 2>> err-a || echo "a failed" >> fails; done ) &
      ( for i in 1 2 3 4 5; do (set -euo pipefail; JACKPKGS_NODE_LINK_QUIET=1; export JACKPKGS_NODE_LINK_QUIET; ${devLink}) 2>> err-b || echo "b failed" >> fails; done ) &
      wait
      test "$(readlink node_modules/left-pad)" = "${nodeModules}/node_modules/left-pad"
      test "$(readlink node_modules/lib)" = "$PWD/packages/lib"
      test "$(readlink packages/app/node_modules)" = "${nodeModules}/packages/app/node_modules"
      test ! -e packages/lib/lib && test ! -e packages/lib/node_modules
      test -z "$(find packages -type l -not -name node_modules -print -quit)"
    done
    if [ -e fails ]; then echo "FAIL: a concurrent entry failed:" >&2; sort fails | uniq -c >&2; head -5 err-a err-b >&2; exit 1; fi
    echo "✅ jackpkgs-node-link concurrent entry"
    touch "$out"
  '';

  # --- findings of the independent review (jackpkgs#571) ----------------------

  # A farm that is already current is not torn down and rebuilt on every entry:
  # a running tsc/vite in another terminal would see entries vanish.
  testNodeLinkLeavesACurrentFarmAlone = pkgs.runCommand "test-node-link-current-farm" {} ''
    mkdir -p work && cp -R ${workspaceRoot}/. work/ && chmod -R u+w work && cd work
    printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
    (set -euo pipefail; JACKPKGS_NODE_LINK_QUIET=1; export JACKPKGS_NODE_LINK_QUIET; ${devLink})
    ids() { stat -c '%i %n' node_modules/left-pad node_modules/@scope/util node_modules/lib packages/app/node_modules; }
    before="$(ids)"
    (set -euo pipefail; JACKPKGS_NODE_LINK_QUIET=1; export JACKPKGS_NODE_LINK_QUIET; ${devLink})
    test "$before" = "$(ids)"
    echo "✅ jackpkgs-node-link: a current farm is not rebuilt"
    touch "$out"
  '';

  # A package directory that is itself a link into another checkout: the
  # lookup and the expected directory would follow the same link and agree.
  testRefusesAPackageDirectoryLinkedElsewhere = mkNestedTest {
    name = "package-dir-linked-elsewhere";
    setup = ''
      mkdir -p "$main/packages/lib"
      echo '{"name":"lib"}' > "$main/packages/lib/package.json"
      rm -rf packages/lib
      ln -s "$main/packages/lib" packages/lib
      snapshot > "$top/main.before"
    '';
    expectFail = true;
    assertions = ''
      grep -q 'outside this checkout' stderr
    '';
  };

  # Same, for the directory the runtime would create: mkdir -p must not create
  # anything through a linked parent.
  testMkdirThroughALinkedParentIsRefused = mkNestedTest {
    name = "mkdir-linked-parent";
    setup = ''
      mkdir -p "$main/pk-real"
      rm -rf packages
      ln -s "$main/pk-real" packages
      snapshot > "$top/main.before"
    '';
    expectFail = true;
    assertions = ''
      grep -q 'refusing to write' stderr
      test ! -e "$main/pk-real/app"
    '';
  };

  # A root-level workspace dependency that this runtime does not link is not its
  # business: a hook over a subset of packages must not start failing because
  # the main checkout above has that package.
  testRootDependencyOutsideThePackageListIsNotRefused = mkNestedTest {
    name = "root-dep-outside-list";
    assertions = ''
      test -L node_modules/lib
    '';
  };

  # peerDependencies are checked like the others.
  testPeerWorkspaceDependencyIsChecked = mkNestedTest {
    name = "peer-dependency";
    ws = ./fixtures/nodejs-runtime/peer-workspace;
    script = helpers.nodejs.mkWorkspaceRuntime {
      inherit nodeModules;
      workspaceRoot = ./fixtures/nodejs-runtime/peer-workspace;
      packages = ["packages/app"];
    };
    expectFail = true;
    assertions = ''
      grep -q 'workspace package lib (needed by packages/app)' stderr
    '';
  };

  # A checkout whose node_modules is a link to a directory INSIDE it (the
  # developer's own layout) is an install of its own, left as it is.
  testNodeLinkLeavesAnInCheckoutLinkedInstallAlone = pkgs.runCommand "test-node-link-in-checkout-link" {} ''
    mkdir -p work && cp -R ${workspaceRoot}/. work/ && chmod -R u+w work && cd work
    printf '%s' ${lib.escapeShellArg pinnedLock} > pnpm-lock.yaml
    mkdir -p .nm-real/.pnpm .nm-real/zod && : > .nm-real/.modules.yaml
    ln -s .nm-real node_modules
    before="$(find . -printf '%p %y %s %l\n' | sort | sha256sum)"
    (set -euo pipefail; JACKPKGS_NODE_LINK_QUIET=1; export JACKPKGS_NODE_LINK_QUIET; ${devLink}) > ../out.txt 2> ../err.txt
    test ! -s ../out.txt && test ! -s ../err.txt
    test "$before" = "$(find . -printf '%p %y %s %l\n' | sort | sha256sum)"
    echo "✅ jackpkgs-node-link: an in-checkout linked install is left alone"
    touch "$out"
  '';

  # An own install plus a lockfile that moved since the devshell was built (nix
  # direnv does not watch pnpm-lock.yaml): silent when quiet, as the shellHook runs it.
  testNodeLinkOwnInstallWithMovedLockfileIsSilent = pkgs.runCommand "test-node-link-own-install-moved-lock" {} ''
    mkdir -p work && cp -R ${workspaceRoot}/. work/ && chmod -R u+w work && cd work
    printf 'lock-v2\n' > pnpm-lock.yaml
    mkdir -p node_modules/.pnpm && : > node_modules/.modules.yaml
    (set -euo pipefail; JACKPKGS_NODE_LINK_QUIET=1; export JACKPKGS_NODE_LINK_QUIET; ${devLink}) > ../out.txt 2> ../err.txt
    test ! -s ../out.txt && test ! -s ../err.txt
    echo "✅ jackpkgs-node-link: own install + moved lock is silent when quiet"
    touch "$out"
  '';

  # Other checkouts nested in this one (git worktrees, submodules) are not
  # cleaned by a run in this one.
  testPruneTreeSkipsNestedCheckouts = pkgs.runCommand "test-prune-tree-nested" {} ''
    mkdir -p work && cd work
    gone=/nix/store/00000000000000000000000000000000-node_modules
    mkdir -p node_modules wt/feature/node_modules vendor/sub/.git vendor/sub/node_modules
    : > wt/feature/.git
    ln -s "$gone/a" node_modules/a
    ln -s "$gone/b" wt/feature/node_modules/b
    ln -s "$gone/c" vendor/sub/node_modules/c
    (
      set -euo pipefail
      ${helpers.linkHelpers}
      jackpkgs_root="$(pwd -P)"
      jackpkgs_prune_tree
    )
    test ! -L node_modules/a
    test -L wt/feature/node_modules/b
    test -L vendor/sub/node_modules/c
    echo "✅ prune_tree skips nested checkouts"
    touch "$out"
  '';

  # A dependency that is a link to a file does not "resolve inside the checkout".
  testAssertResolvesRefusesALinkToAFile = pkgs.runCommand "test-assert-resolves-file-link" {} ''
    mkdir -p work/pkg work/node_modules other && cd work
    echo module.exports=1 > ../other/x.js
    ln -s "$PWD/../other/x.js" node_modules/x
    rc=0
    (
      set -euo pipefail
      ${helpers.linkHelpers}
      jackpkgs_root="$(pwd -P)"
      jackpkgs_assert_resolves pkg x
    ) 2> ../err.txt || rc=$?
    test "$rc" -eq 1
    grep -q 'not a directory that resolves' ../err.txt
    echo "✅ assert_resolves refuses a link to a file"
    touch "$out"
  '';

  # --- the pnpm the devshell puts first --------------------------------------

  testPnpmGuard = let
    guard = pkgsLib.nodejs.mkPnpmGuardScript {
      pnpm = "$BIN/pnpm";
      nodeInstall = "$BIN/jackpkgs-node-install";
    };
  in
    pkgs.runCommand "test-pnpm-guard" {} ''
      mkdir -p bin ws
      cat > bin/pnpm <<'EOF'
      #!${pkgs.runtimeShell}
      echo "pnpm $*" >> "$LOGFILE"
      exit "''${PNPM_RC:-0}"
      EOF
      cat > bin/jackpkgs-node-install <<'EOF'
      #!${pkgs.runtimeShell}
      echo "node-install in $PWD" >> "$LOGFILE"
      EOF
      chmod +x bin/*
      export LOGFILE="$PWD/log" BIN="$PWD/bin"
      echo lock > ws/pnpm-lock.yaml
      cat > guard.sh <<'EOF'
      ${guard}
      EOF
      run() { (cd ws && bash ../guard.sh "$@"); }

      # No farm: a plain pass-through, same arguments, same exit code, no output of its own.
      rc=0; PNPM_RC=7 run install --frozen-lockfile --filter 'a b' > out 2> err || rc=$?
      test "$rc" -eq 7
      test ! -s out && test ! -s err
      test "$(cat log)" = "pnpm install --frozen-lockfile --filter a b"
      : > log

      # A farm and a command that does not change node_modules: still a pass-through.
      mkdir -p ws/node_modules && ln -s /nix/store/x ws/node_modules/.pnpm
      run run build > out 2> err
      test ! -s err
      test "$(cat log)" = "pnpm run build"
      : > log

      # A farm and a command that does: node-install first, announced, then the same pnpm call.
      rc=0; PNPM_RC=3 run add left-pad > out 2> err || rc=$?
      test "$rc" -eq 3
      grep -q 'read-only pinned link farm; running jackpkgs-node-install first' err
      test "$(tr '\n' '|' < log)" = "node-install in $PWD/ws|pnpm add left-pad|"
      : > log

      # Options before the command: still the same command.
      : > log
      run --filter app add zod 2> err
      grep -q 'running jackpkgs-node-install first' err
      : > log
      run -r install 2> err
      grep -q 'running jackpkgs-node-install first' err
      : > log
      run -C sub run build > out 2> err
      test ! -s err

      # No coreutils on PATH (a bare environment): still a pass-through.
      rm -rf ws/node_modules; : > log
      (cd ws && PATH= ${pkgs.bash}/bin/bash ../guard.sh --version) > out 2> err
      test ! -s err
      test "$(cat log)" = "pnpm --version"
      mkdir -p ws/node_modules && ln -s /nix/store/x ws/node_modules/.pnpm

      # A node_modules that is itself a link to another place: pnpm would write
      # through it, so it is routed to node-install too; a link to a directory
      # inside the checkout is the developer's own layout and passes straight through.
      rm -rf ws/node_modules; mkdir -p other/node_modules ws/.nm-real; : > log
      ln -s "$PWD/other/node_modules" ws/node_modules
      run install 2> err
      grep -q 'is a link to .*/other/node_modules, outside this checkout' err
      test "$(tr '\n' '|' < log)" = "node-install in $PWD/ws|pnpm install|"
      rm ws/node_modules; ln -s .nm-real ws/node_modules; : > log
      run install > out 2> err
      test ! -s err
      test "$(cat log)" = "pnpm install"
      rm ws/node_modules; mkdir -p ws/node_modules && ln -s /nix/store/x ws/node_modules/.pnpm; : > log

      # From a subdirectory the farm is found at the workspace root.
      mkdir -p ws/sub && (cd ws/sub && bash ../../guard.sh install) 2> err
      grep -q 'running jackpkgs-node-install first' err
      echo "✅ pnpm guard"
      touch "$out"
    '';

  testPnpmGuardShellcheckClean = pkgs.writeShellApplication {
    name = "test-pnpm-guard-shellcheck";
    text = pkgsLib.nodejs.mkPnpmGuardScript {
      pnpm = "/bin/pnpm";
      nodeInstall = "/bin/jackpkgs-node-install";
    };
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
      grep -q 'jackpkgs-node-install' stderr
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
