{
  stdenv,
  lib,
  gawk,
}:
stdenv.mkDerivation {
  pname = "adr-conflict-check";
  version = "0.1.0";

  src = ./.;

  dontBuild = true;

  installPhase = ''
    install -Dm755 adr-conflict-check.sh $out/bin/adr-conflict-check
    substituteInPlace $out/bin/adr-conflict-check --replace-fail "  awk '" "  ${gawk}/bin/awk '"
  '';

  meta = {
    description = "Check ADR directory for duplicate numbers, skipped numbers, malformed filenames, and (opt-in) status and supersession back-pointers";
    mainProgram = "adr-conflict-check";
    platforms = lib.platforms.all;
  };
}
