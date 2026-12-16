# Consumer-side checks.ci-node-modules-link fixture for jackpkgs#527 / seven#1068.
# pnpmDepsHash lives here (not in the root flake.nix) so renovate-nix-refresh's
# implicit `flake.nix pnpmDepsHash .#pnpm-deps` entry does not fire on jackpkgs,
# which has no root `.#pnpm-deps` (jackpkgs#530).
{
  inputs,
  system,
  fixtureNonhoistedDep,
}:
(inputs.flake-parts.lib.evalFlakeModule {inherit inputs;} {
  systems = [system];
  imports = map (m: import m {jackpkgsInputs = inputs;}) [
    ../modules/flake-parts/lib.nix
    ../modules/flake-parts/pkgs.nix
    ../modules/flake-parts/devshell.nix
    ../modules/flake-parts/nodejs.nix
  ];
  jackpkgs.nodejs = {
    enable = true;
    ciNodeModulesLink = true;
    pnpmDepsHash = "sha256-cnrJCL+ZkGR2kcjSzFdOwmUExhX2F/JDtLzG/NwAiH4=";
    projectRoot = fixtureNonhoistedDep;
  };
}).config.perSystem
system
