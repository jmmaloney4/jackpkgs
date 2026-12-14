{
  lib,
  python3Packages,
  # From nvfetcher
  src,
  version,
}: let
  # v0.3.0 depends on resumablesha256 on CPython linux/darwin; not in nixpkgs.
  resumablesha256 = python3Packages.buildPythonPackage rec {
    pname = "resumablesha256";
    version = "1.0";
    pyproject = true;
    src = python3Packages.fetchPypi {
      inherit pname version;
      hash = "sha256-/kFVoEObl4zVpg3vi1ldg7XTPEPIf8CuE2WtCpNpllE=";
    };
    build-system = [python3Packages.setuptools];
    doCheck = false;
  };
in
  python3Packages.buildPythonApplication {
    pname = "pirateface";
    # nvfetcher tracks the git tag (v0.3.0); the Python version has no "v".
    version = lib.removePrefix "v" version;
    inherit src;
    pyproject = true;

    build-system = [python3Packages.hatchling];
    dependencies = with python3Packages; [
      huggingface-hub
      libtorrent-rasterbar
      tqdm
      resumablesha256
    ];

    # nixpkgs' libtorrent-rasterbar bindings install the `libtorrent` module
    # without dist-info, so the metadata-based runtime-deps check cannot see it.
    # The import check below still proves the module is present.
    pythonRemoveDeps = ["libtorrent"];
    pythonImportsCheck = ["pirateface" "libtorrent" "resumablesha256"];
    doCheck = false;

    meta = {
      description = "Download Hugging Face models over BitTorrent from Pirate Face seeders";
      homepage = "https://pirateface.co";
      license = lib.licenses.mit;
      platforms = lib.platforms.linux ++ lib.platforms.darwin;
      mainProgram = "pirateface";
    };
  }
