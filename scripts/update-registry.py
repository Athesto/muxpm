#!/usr/bin/env python3
"""Compile plugin registry (registry.json, registry.js, registry.tsv) into --out-dir.

Reads curated catalog from website/registry.json. Uses only Python stdlib.
Does NOT mutate website/registry.json unless --write-source is passed.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SRC = ROOT / "website" / "registry.json"
DEFAULT_OUT = ROOT / "_site"
SELF_REPO = "Athesto/muxpm"


def fetch_repo(repo: str, token: str | None) -> dict | None:
    url = f"https://api.github.com/repos/{repo}"
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "muxpm-registry-builder",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"

    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        print(f"warn: {repo} HTTP {exc.code}", file=sys.stderr)
        return None
    except urllib.error.URLError as exc:
        print(f"warn: {repo} network error: {exc.reason}", file=sys.stderr)
        return None


def main() -> int:
    parser = argparse.ArgumentParser(description="Build muxpm plugin registry artifacts.")
    parser.add_argument("--input", type=Path, default=DEFAULT_SRC)
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--write-source", action="store_true")
    args = parser.parse_args()

    data = json.loads(args.input.read_text(encoding="utf-8"))
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    updated_count = 0

    data.setdefault("self_repo", SELF_REPO)
    data.setdefault("self_stars", 0)

    if not args.offline:
        self_info = fetch_repo(data["self_repo"], token)
        if self_info:
            data["self_stars"] = int(
                self_info.get("stargazers_count", data.get("self_stars", 0))
            )
            print(f"  {data['self_repo']:<35} {data['self_stars']:>6} stars  (self)")

        for item in data["plugins"]:
            repo = item["repo"]
            info = fetch_repo(repo, token)
            if not info:
                continue
            item["stars"] = int(info.get("stargazers_count", item.get("stars", 0)))
            item["pushed_at"] = (info.get("pushed_at") or "")[:10]
            item["archived"] = bool(info.get("archived", False))
            updated_count += 1
            print(f"  {repo:<35} {item['stars']:>6} stars  ({item['pushed_at']})")
        data["updated_at"] = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    # Sort descending by GitHub stars, tie-break alphabetically by repo
    data["plugins"].sort(key=lambda x: (-int(x.get("stars", 0)), x["repo"].lower()))

    args.out_dir.mkdir(parents=True, exist_ok=True)
    json_text = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    (args.out_dir / "registry.json").write_text(json_text, encoding="utf-8")

    if args.write_source:
        args.input.write_text(json_text, encoding="utf-8")

    js_payload = (
        "// Auto-generated from website/registry.json by scripts/update-registry.py\n"
        f"window.MUXPM_REGISTRY = {json.dumps(data, ensure_ascii=False)};\n"
    )
    (args.out_dir / "registry.js").write_text(js_payload, encoding="utf-8")

    tsv_lines = ["repo\tref\tcategory\tmux\tstars\tpushed_at\tpick\tarchived"]
    for item in data["plugins"]:
        tsv_lines.append(
            "\t".join(
                [
                    item["repo"],
                    item.get("ref", ""),
                    item["category"],
                    ",".join(item.get("mux", ["tmux"])),
                    str(item.get("stars", 0)),
                    item.get("pushed_at", ""),
                    "1" if item.get("pick") else "0",
                    "1" if item.get("archived") else "0",
                ]
            )
        )
    (args.out_dir / "registry.tsv").write_text("\n".join(tsv_lines) + "\n", encoding="utf-8")

    print(
        f"Built registry ({updated_count}/{len(data['plugins'])} refreshed) -> {args.out_dir}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
