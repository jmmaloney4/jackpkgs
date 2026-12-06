# git-env-scrub CMD [ARGS...]: run CMD with the repository-local git variables
# cleared (the set `git rev-parse --local-env-vars` names). Used to wrap the
# test-runner pre-commit hooks; see gitEnvScrub in pre-commit.nix.
#
# That set includes GIT_CONFIG_PARAMETERS/GIT_CONFIG_COUNT, so `git -c` and
# GIT_CONFIG_KEY_* overrides from the pusher are dropped too: intended, the
# tests get no config the hook's invocation carried.
#
# A plain assignment, not `< <(...)`: if rev-parse fails, `set -e` stops here
# instead of running the tests with the environment unscrubbed.
out=$("${git_bin:-git}" rev-parse --local-env-vars)
mapfile -t vars <<<"$out"
for var in "${vars[@]}"; do
  unset "$var"
done
exec "$@"
