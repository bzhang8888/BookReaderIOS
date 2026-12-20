"""Merge the sources that passed the on-phone candidate check into the official list.

Usage: python -I merge_phone.py <CandidateBookSources.json> <report.txt> <OfficialBookSources.json>

`report.txt` is the 「复制检测报告」 text from the app's 检测候选书源 screen
(`CandidateCheckReport`): PASS<TAB>ms<TAB>bookSourceUrl lines. Every passing candidate whose site
isn't in the official list yet is appended (respondTime = the phone's measured time, customOrder
after the existing ones); the official file is rewritten in place.
"""
import json
import sys
from urllib.parse import urlsplit

sys.stdout.reconfigure(encoding="utf-8")
candidates_path, report_path, official_path = sys.argv[1:4]


def host(url):
    return urlsplit(url.strip()).netloc.lower().removeprefix("www.").removeprefix("m.")


candidates = {s["bookSourceUrl"].strip(): s for s in json.load(open(candidates_path, encoding="utf-8"))}
official = json.load(open(official_path, encoding="utf-8"))
known_hosts = {host(s["bookSourceUrl"]) for s in official}
next_order = max((s.get("customOrder", 0) for s in official), default=0) + 1

added, skipped, unknown = [], [], []
for line in open(report_path, encoding="utf-8"):
    parts = line.rstrip("\n").split("\t")
    if len(parts) != 3 or parts[0] != "PASS":
        continue
    url, ms = parts[2].strip(), int(parts[1])
    source = candidates.get(url)
    if source is None:
        unknown.append(url)
        continue
    if host(url) in known_hosts:
        skipped.append(url)
        continue
    source = dict(source)
    source["respondTime"] = ms
    source["customOrder"] = next_order
    source["enabled"] = True
    next_order += 1
    known_hosts.add(host(url))
    official.append(source)
    added.append(source.get("bookSourceName", url))

with open(official_path, "w", encoding="utf-8") as f:
    json.dump(official, f, ensure_ascii=False, indent=1)
print(f"added {len(added)}, already had the site {len(skipped)}, not in candidates {len(unknown)}; official now {len(official)}")
for name in added:
    print("  +", name)
