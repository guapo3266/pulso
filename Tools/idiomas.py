"""Checks that every text of the app is in every language.

    python idiomas.py build-folder

The compiler leaves the texts it finds in the code in .stringsdata files
(SWIFT_EMIT_LOC_STRINGS). Each one has to be in the catalog, and in the catalog
there is nothing else, except the sports, which the code looks up by name.
"""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "App/Resources"
SPORTS = ROOT / "Packages/BandKit/Sources/BandKit/History/Sport.swift"
PLACEHOLDER = re.compile(r"%(?:(\d+)\$)?(@|lld|%)")


def placeholders(text: str) -> list[str]:
    """What goes into the text, in the order the code gives it."""
    found = [(int(place or 0), kind) for place, kind in PLACEHOLDER.findall(text) if kind != "%"]
    if any(place for place, _ in found):
        return [kind for _, kind in sorted(set(found))]
    return [kind for _, kind in found]


def values(localization: dict) -> list[str]:
    if "variations" in localization:
        plural = localization["variations"]["plural"]
        return [form["stringUnit"]["value"] for form in plural.values()] if "other" in plural else []
    return [localization["stringUnit"]["value"]]


def problems_in(name: str) -> tuple[list[str], set[str], dict]:
    catalog = json.loads((RESOURCES / name).read_text(encoding="utf-8"))["strings"]
    languages = {language for entry in catalog.values() for language in entry.get("localizations", {})}
    problems = []
    for key, entry in catalog.items():
        if entry.get("shouldTranslate") is False:
            continue
        for language in sorted(languages):
            texts = values(entry["localizations"][language]) if language in entry.get("localizations", {}) else []
            if not texts or not all(text.strip() for text in texts):
                problems.append(f"{name}: {key!r} is not in {language}")
            # The keys of InfoPlist are not texts
            elif name.startswith("Localizable") and any(placeholders(text) != placeholders(key) for text in texts):
                problems.append(f"{name}: {key!r} in {language} does not take the same: {texts}")
    return problems, languages, catalog


def keys_in(value, table: str = "Localizable") -> set[str]:
    data = value.get("tables", {})
    return {entry["key"] for entry in data.get(table, []) if entry["key"]}


def main() -> None:
    problems, languages, catalog = problems_in("Localizable.xcstrings")
    more, others, _ = problems_in("InfoPlist.xcstrings")
    problems += more
    if languages != others:
        problems.append(f"The catalogs are not in the same languages: {sorted(languages ^ others)}")
    sports = set(re.findall(r'Sport\("([^"]+)"', SPORTS.read_text(encoding="utf-8")))
    code = set()
    if len(sys.argv) > 1:
        files = list(pathlib.Path(sys.argv[1]).rglob("*.stringsdata"))
        for file in files:
            code |= keys_in(json.loads(file.read_text(encoding="utf-8")))
        if not code:
            problems.append(f"No texts in the {len(files)} files of {sys.argv[1]}")
        # Numbers, dashes and the like
        code = {key for key in code if re.search(r"[^\W\d_]", PLACEHOLDER.sub("", key))}
        problems += [f"Only in the catalog: {key!r}" for key in sorted(set(catalog) - code - sports)]
    problems += [f"Not in the catalog: {key!r}" for key in sorted((code | sports) - set(catalog))]
    for problem in problems:
        print(f"::error::{problem}")
    print(f"{len(catalog)} texts, {len(code)} in the code, in {len(languages)} languages: {' '.join(sorted(languages))}")
    if problems:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
