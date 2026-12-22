# pulumiCli: the Pulumi CLI that jackpkgs puts on PATH.
#
# Interface: `import ./pulumi-cli.nix {inherit pkgs;}` returns a package whose
# bin/ holds `pulumi` (pinned to PULUMI_IGNORE_AMBIENT_PLUGINS=1 by a wrapper)
# and the pulumi-language-* hosts and helpers, and NO pulumi-resource-*
# provider. Callers need not know that pkgs.pulumi-bin ships ~40 bundled
# providers beside the CLI (jackpkgs#540, zeus#7650: a shell without the
# devshell env resolved the bundled gcp 10.1.0 over the pinned 9.37.7).
#
# Pulumi finds ambient resource plugins by searching $PATH (measured, pulumi
# 3.268: the real executable sits beside the providers inside pulumi-bin and
# still does not pick them up unless pulumi-bin/bin is on PATH), so removing
# them from the directory jackpkgs exposes removes the channel; the wrapper's
# PULUMI_IGNORE_AMBIENT_PLUGINS=1 is defense in depth for anything else that
# puts them on PATH. The build fails if any pulumi-resource-* ends up in bin/.
{pkgs}: let
  inherit (pkgs) lib;
  unwrapped = pkgs.pulumi-bin;
in
  pkgs.runCommand "pulumi-cli-${unwrapped.version}" {
    nativeBuildInputs = [pkgs.makeWrapper];
    inherit (unwrapped) version;
    meta = {
      description = "Pulumi CLI without bundled resource providers";
      mainProgram = "pulumi";
      inherit (unwrapped.meta) license platforms;
    };
    passthru = {inherit unwrapped;};
  } ''
    set -euo pipefail
    mkdir -p $out/bin
    for f in ${unwrapped}/bin/*; do
      name=$(basename "$f")
      case "$name" in
        pulumi-resource-*|pulumi) ;;
        *) ln -s "$f" "$out/bin/$name" ;;
      esac
    done
    makeWrapper ${unwrapped}/bin/pulumi $out/bin/pulumi \
      --set PULUMI_IGNORE_AMBIENT_PLUGINS 1

    # (stdenv's bash has no compgen; use find)
    if [ -n "$(find $out/bin -name 'pulumi-resource-*')" ]; then
      echo "FAIL: pulumi-resource-* present in $out/bin" >&2
      exit 1
    fi
    test -x $out/bin/pulumi
  ''
