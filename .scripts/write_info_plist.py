#!/usr/bin/env python3
import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess


def main():
    parser = argparse.ArgumentParser(description="Resolve app metadata from Xcode build settings.")
    parser.add_argument("configuration", choices=("Debug", "Release"))
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    project_dir = Path(__file__).resolve().parent.parent
    result = subprocess.run(
        [
            "xcodebuild", "-project", str(project_dir / "TimeSweep.xcodeproj"),
            "-target", "TimeSweep", "-configuration", args.configuration,
            "-showBuildSettings", "-json",
        ],
        check=True, capture_output=True, text=True,
    )
    settings = next(
        entry["buildSettings"] for entry in json.loads(result.stdout)
        if entry["target"] == "TimeSweep"
    )
    pattern = re.compile(r"\$\(([^)]+)\)|\$\{([^}]+)\}")

    def resolve(value):
        if isinstance(value, dict):
            return {key: resolve(item) for key, item in value.items()}
        if isinstance(value, list):
            return [resolve(item) for item in value]
        if isinstance(value, str):
            expanded = pattern.sub(lambda match: settings[match[1] or match[2]], value)
            if pattern.search(expanded):
                raise ValueError(f"Unresolved build setting in {expanded!r}")
            return expanded
        return value

    with (project_dir / "TimeSweep/Info.plist").open("rb") as source:
        info = resolve(plistlib.load(source))
    if args.output.parent.name == "Contents":
        expected_name = settings["FULL_PRODUCT_NAME"]
        if args.output.parent.parent.name != expected_name:
            raise ValueError(f"App bundle must be named {expected_name!r}")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("wb") as output:
        plistlib.dump(info, output, sort_keys=False)
    print(f"{info['CFBundleName']} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})")


if __name__ == "__main__":
    main()
