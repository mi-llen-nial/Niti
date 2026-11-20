#!/usr/bin/env python3
"""Package only the source files needed for a Render deployment; never include local secrets/data."""

import argparse
import hashlib
import json
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--output", type=Path, default=ROOT / ".runtime/niti-preview-source.tar.gz"
    )
    args = parser.parse_args()
    paths = [ROOT / "render.yaml"]
    paths += [
        ROOT / "backend" / name
        for name in (
            "Dockerfile",
            ".dockerignore",
            "pyproject.toml",
            "uv.lock",
            "alembic.ini",
        )
    ]
    for folder in ("app", "migrations"):
        paths += [
            path
            for path in (ROOT / "backend" / folder).rglob("*")
            if path.is_file()
            and path.suffix in {".py", ".html", ".mako"}
            and not path.is_symlink()
            and "__pycache__" not in path.parts
        ]
    paths = sorted(set(paths))
    for path in paths:
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"Missing or unsafe source path: {path.relative_to(ROOT)}")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    # Exclusive creation keeps a previously reviewed source bundle unchanged.
    with args.output.open("xb") as output, tarfile.open(fileobj=output, mode="w:gz") as archive:
        for path in paths:
            archive.add(path, arcname=path.relative_to(ROOT), recursive=False)
    manifest = {
        "archive_sha256": hashlib.sha256(args.output.read_bytes()).hexdigest(),
        "files": {
            str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in paths
        },
    }
    args.output.with_suffix(".manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n"
    )
    print(f"Packaged {len(paths)} source files: {args.output}")


if __name__ == "__main__":
    main()
