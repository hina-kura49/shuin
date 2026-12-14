#!/usr/bin/env python3
"""Regenerate THIRD_PARTY_NOTICES.md from the crates linked into the release binary.

Usage: python3 scripts/third-party-notices.py
"""
import json
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
PREFERRED = ["LICENSE-MIT", "LICENSE-MIT.md", "LICENSE", "LICENSE.md", "COPYING", "UNLICENSE"]


def main() -> None:
    meta = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--format-version", "1", "--filter-platform", "aarch64-apple-darwin"],
        cwd=ROOT,
    ))
    root_id = meta["resolve"]["root"]
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    pkgs = {p["id"]: p for p in meta["packages"]}

    # Walk normal (non-build, non-dev) dependencies: these end up in the binary.
    seen, stack = set(), [root_id]
    while stack:
        for dep in nodes[stack.pop()]["deps"]:
            if any(k["kind"] is None for k in dep["dep_kinds"]) and dep["pkg"] not in seen:
                seen.add(dep["pkg"])
                stack.append(dep["pkg"])

    out = [
        "# Third-party notices",
        "",
        "Shuin includes the following crates. Regenerate with `python3 scripts/third-party-notices.py`.",
        "",
    ]
    for p in sorted((pkgs[i] for i in seen), key=lambda p: p["name"]):
        out += [f"## {p['name']} {p['version']}", "", f"License: {p['license']}  "]
        if p.get("repository"):
            out.append(f"Source: {p['repository']}")
        out.append("")
        src = pathlib.Path(p["manifest_path"]).parent
        text = next(((src / n).read_text() for n in PREFERRED if (src / n).is_file()), None)
        if text:
            out += ["```text", text.strip(), "```", ""]
    (ROOT / "THIRD_PARTY_NOTICES.md").write_text("\n".join(out))


if __name__ == "__main__":
    main()
