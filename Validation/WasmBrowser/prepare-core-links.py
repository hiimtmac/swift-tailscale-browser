#!/usr/bin/env python3
"""Link the swift-tailscale sources this harness compiles from a core checkout.

WasmBrowser is a white-box Wasm graph: its checks import core targets that are
not products and use their package-level declarations, so it compiles those
sources itself. The links are generated, never tracked. By default they point at
the sibling ../swift-tailscale package; pass --core for any other checkout, such
as a pinned clone once the packages live in separate repositories.
"""
import argparse
import os
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
TABLE = HERE / 'core-links.tsv'


def links():
    for line in TABLE.read_text().splitlines():
        if line and not line.startswith('#'):
            link, target = line.split('\t')
            yield link, target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--core', type=Path, default=HERE.parents[2] / 'swift-tailscale',
                        help='swift-tailscale package checkout (default: the sibling package)')
    parser.add_argument('--check', action='store_true', help='Verify the links without changing them')
    args = parser.parse_args()
    core = args.core.resolve()
    if not (core / 'Package.swift').is_file() or not (core / 'Sources/Tailscale').is_dir():
        parser.error(f'{core} is not a swift-tailscale package checkout')
    problems = []
    for link, target in links():
        path = HERE / link
        source = core / target
        if not source.exists():
            problems.append(f'missing core source {target}')
            continue
        relative = os.path.relpath(source, path.parent)
        if path.is_symlink() and os.readlink(path) == relative:
            continue
        if args.check:
            problems.append(f'{link} is not linked to {target}')
        elif path.exists() and not path.is_symlink():
            problems.append(f'{link} exists and is not a link')
        else:
            if path.is_symlink():
                path.unlink()
            path.parent.mkdir(parents=True, exist_ok=True)
            path.symlink_to(relative)
    for problem in problems:
        print(problem, file=sys.stderr)
    if not problems:
        print(f'{sum(1 for _ in links())} core source links point at {core}')
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
