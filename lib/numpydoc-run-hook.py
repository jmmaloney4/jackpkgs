"""Invoke numpydoc.hooks.validate_docstrings.run_hook for jackpkgs checks and pre-commit."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

# Aligned with jackpkgs `defaultExcludeDirs` (lib/default.nix) plus common Python caches.
_SKIP_DIR_NAMES = frozenset(
    {
        ".git",
        ".direnv",
        ".jj",
        ".venv",
        "venv",
        "node_modules",
        "dist",
        "build",
        ".tox",
        "__pycache__",
        ".mypy_cache",
        ".pytest_cache",
        ".ruff_cache",
        ".eggs",
    }
)


def _skip_dir(name: str) -> bool:
    if name in _SKIP_DIR_NAMES:
        return True
    return name.endswith(".egg-info")


def discover_py_files(root: Path) -> list[str]:
    files: list[str] = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if not _skip_dir(d))
        for name in sorted(filenames):
            if name.endswith(".py"):
                files.append(os.path.normpath(os.path.join(dirpath, name)))
    return sorted(files)


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)

    ignore_raw = os.environ.get("JACKPKGS_NUMPYDOC_IGNORE", "[]")
    ignore = json.loads(ignore_raw)
    if ignore is not None and not isinstance(ignore, list):
        print(
            "jackpkgs-numpydoc-run-hook: JACKPKGS_NUMPYDOC_IGNORE must be a JSON list",
            file=sys.stderr,
        )
        return 2

    if argv == ["--walk"]:
        files = discover_py_files(Path.cwd())
    elif argv:
        files = [f for f in argv if f.endswith(".py")]
    else:
        files = []

    if not files:
        return 0

    from numpydoc.hooks.validate_docstrings import run_hook  # ty: ignore[import-not-found]

    return run_hook(files, ignore=ignore or None)


if __name__ == "__main__":
    sys.exit(main())
