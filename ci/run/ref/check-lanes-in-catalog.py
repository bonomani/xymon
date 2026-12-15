#!/usr/bin/env python3
"""Check that every lane names a platform the catalog has.

The lane files name their platforms explicitly, so a catalog refresh does not
reach them: a release the refresh drops stays named in its lane file, and that
family's matrix then stops on "references unknown platform_id" -- the next time
its lanes run, not when the catalog changed. Run before the refresh commits, so
the run that drops a release says which lane file names it.

Exit 1, with one ::error:: line per id, when a lane names a platform the
catalog does not have. A release the catalog selects and no lane runs is only
a ::warning::: nothing breaks, it just goes untested.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
from lane_utils import extract_lane_include  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]


def lane_ids(lane_file: Path) -> set[str]:
    doc = yaml.safe_load(lane_file.read_text(encoding="utf-8")) or {}
    return {
        str(entry["platform_id"])
        for entry in extract_lane_include(doc, lane_file)
        if isinstance(entry, dict) and entry.get("platform_id")
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--lanes-dir", type=Path, default=ROOT / "ci" / "run" / "ref" / "lanes")
    parser.add_argument(
        "--availability", type=Path, default=ROOT / ".github" / "data" / "platform-availability.yml"
    )
    args = parser.parse_args()

    catalog = (yaml.safe_load(args.availability.read_text(encoding="utf-8")) or {}).get("platforms") or {}
    unknown = 0
    for lane_file in sorted(args.lanes_dir.glob("*.yml")):
        ids = lane_ids(lane_file)
        for platform_id in sorted(ids - set(catalog)):
            print(
                f"::error file={lane_file}::{lane_file.name} names {platform_id}, which the catalog "
                f"does not have: the family's lanes would stop on it. List what the catalog selects "
                f"in {lane_file.name}, then regenerate preferred-platforms.yml."
            )
            unknown += 1
        # Releases of the same operating systems the catalog has and no lane runs.
        # A variant of a release a lane runs (debian-12-slim beside debian-12,
        # macos-15-intel beside macos-15) is that release, not an untested one.
        oses = {str(catalog[i].get("platform_os") or "") for i in ids if i in catalog} - {""}
        for platform_id in sorted(
            i for i, entry in catalog.items()
            if str(entry.get("platform_os") or "") in oses and i not in ids
            and not any(i.startswith(f"{run}-") for run in ids)
        ):
            print(f"::warning file={lane_file}::{lane_file.name} does not run {platform_id}, which the catalog selects")
    if unknown:
        print(f"{unknown} lane platform id(s) not in the catalog", file=sys.stderr)
        return 1
    print("every lane platform id is in the catalog")
    return 0


if __name__ == "__main__":
    sys.exit(main())
