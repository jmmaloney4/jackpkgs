# Behavioural test for modules/flake-parts/git-env-scrub.sh, the wrapper the
# pytest and vitest pre-commit hooks run under (seven#1010). nix-unit
# (tests/pre-commit.nix) only sees the entry string.
#
# The hazard: git exports GIT_DIR & co. to hooks, and `git -C <dir>` does not
# override an inherited GIT_DIR, so a test configuring its own temp repo writes
# to the hook's repository. Control: without the wrapper the write demonstrably
# lands in the hook's repo, so the clean result under the wrapper is evidence.
# Plus: the wrapper fails closed when git cannot list the variables.
{pkgs}: let
  scrub = pkgs.writeShellApplication {
    name = "git-env-scrub";
    text = "git_bin=${pkgs.git}/bin/git\n" + builtins.readFile ../modules/flake-parts/git-env-scrub.sh;
  };
  # Same script whose `git rev-parse` cannot run: it must refuse, not run the
  # command with the environment unscrubbed.
  broken = pkgs.writeShellApplication {
    name = "git-env-scrub-broken";
    text = "git_bin=/nonexistent/git\n" + builtins.readFile ../modules/flake-parts/git-env-scrub.sh;
  };
in
  pkgs.runCommand "git-env-scrub-script" {nativeBuildInputs = [pkgs.git pkgs.coreutils pkgs.diffutils];} ''
    export HOME=$PWD GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    # What a test does: make its own repo, then configure it with `git -C`.
    cat > test-body.sh <<'SH'
    git init -q --bare "$1"
    git -C "$1" config gc.auto 0
    SH

    git init -q hook-repo
    cp hook-repo/.git/config before

    # Control: inherited GIT_DIR redirects the test's write into hook-repo.
    GIT_DIR=$PWD/hook-repo/.git GIT_WORK_TREE=$PWD/hook-repo bash test-body.sh "$PWD/a.git"
    if cmp -s before hook-repo/.git/config; then
      echo "FAIL: control: inherited GIT_DIR did not redirect the write; the test cannot show the hazard" >&2
      exit 1
    fi
    cp before hook-repo/.git/config

    # Under the wrapper the same body touches only its own repo.
    GIT_DIR=$PWD/hook-repo/.git GIT_WORK_TREE=$PWD/hook-repo GIT_INDEX_FILE=$PWD/hook-repo/.git/index \
      ${scrub}/bin/git-env-scrub bash test-body.sh "$PWD/b.git"
    diff -u before hook-repo/.git/config
    test "$(git -C b.git config gc.auto)" = 0

    # Non-git environment passes through untouched.
    test "$(KEEP=1 GIT_DIR=x ${scrub}/bin/git-env-scrub bash -c 'echo "''${KEEP:-}|''${GIT_DIR-unset}"')" = "1|unset"
    # Fails closed when the variable list cannot be read.
    if GIT_DIR=$PWD/hook-repo/.git ${broken}/bin/git-env-scrub-broken touch ran 2>/dev/null; then
      echo "FAIL: wrapper ran the command although git rev-parse failed" >&2
      exit 1
    fi
    test ! -e ran
    touch $out
  ''
