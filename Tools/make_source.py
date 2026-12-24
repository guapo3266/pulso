"""Writes the source SideStore reads to install and update the app.

    python make_source.py Pulso.ipa --repo owner/name --tag v0.1.18 --notes "..." --out apps.json

Everything SideStore checks against the download (version, build, size, hash,
minimum iOS, privacy keys) is read from the IPA itself, so the source cannot
disagree with the file it points to.
"""

import argparse
import datetime
import hashlib
import json
import pathlib
import plistlib
import re
import zipfile

ICON = "App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"


def read_info(ipa: pathlib.Path) -> dict:
    with zipfile.ZipFile(ipa) as archive:
        names = [n for n in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(names) != 1:
            raise SystemExit(f"{ipa}: expected one app, found {len(names)}")
        return plistlib.loads(archive.read(names[0]))


def make_source(ipa: pathlib.Path, repo: str, tag: str, notes: str, date: str) -> dict:
    info = read_info(ipa)
    version = info["CFBundleShortVersionString"]
    # SideStore only offers an update when major.minor.patch goes up.
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise SystemExit(f"version {version!r} is not major.minor.patch")
    name = info["CFBundleDisplayName"]
    bundle = info["CFBundleIdentifier"]
    icon = f"https://raw.githubusercontent.com/{repo}/{tag}/{ICON}"
    return {
        "name": name,
        "identifier": bundle,
        "sourceURL": f"https://github.com/{repo}/releases/latest/download/apps.json",
        "iconURL": icon,
        "website": f"https://github.com/{repo}",
        "apps": [
            {
                "name": name,
                "bundleIdentifier": bundle,
                "developerName": repo.split("/")[0],
                "localizedDescription": "La HUAWEI Band 10 en el iPhone, sin nube ni anuncios.",
                "iconURL": icon,
                "category": "utilities",
                "versions": [
                    {
                        "version": version,
                        "buildVersion": info["CFBundleVersion"],
                        "date": date,
                        "localizedDescription": notes,
                        "downloadURL": f"https://github.com/{repo}/releases/download/{tag}/{ipa.name}",
                        "size": ipa.stat().st_size,
                        "sha256": hashlib.sha256(ipa.read_bytes()).hexdigest(),
                        "minOSVersion": info["MinimumOSVersion"],
                    }
                ],
                "appPermissions": {
                    "entitlements": [],
                    "privacy": {k: v for k, v in info.items() if k.endswith("UsageDescription")},
                },
            }
        ],
        "news": [],
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("ipa", type=pathlib.Path)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--notes", default="")
    parser.add_argument("--out", type=pathlib.Path, required=True)
    args = parser.parse_args()

    # Whole seconds with a zone: the only full timestamp SideStore parses.
    date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    source = make_source(args.ipa, args.repo, args.tag, args.notes.strip(), date)
    version = source["apps"][0]["versions"][0]["version"]
    if not args.tag.endswith(version):
        raise SystemExit(f"tag {args.tag} does not match the app's version {version}")
    args.out.write_text(json.dumps(source, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{args.out}: {version}, {args.ipa.stat().st_size} bytes")


if __name__ == "__main__":
    main()
