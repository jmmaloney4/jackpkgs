# git-env-scrub CMD [ARGS...]: run CMD with the repository-local git variables
# cleared (the set `git rev-parse --local-env-vars` names). Used to wrap the
# test-runner pre-commit hooks; see gitEnvScrub in pre-commit.nix.
while IFS= read -r var; do
  unset "$var"
done < <("${git_bin:-git}" rev-parse --local-env-vars)
exec "$@"
