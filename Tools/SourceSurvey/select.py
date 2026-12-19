"""Pick the bundled 官方书源 out of a SourceSurvey run.

Usage: python -I select.py <surveyOutDir> <output.json> [maxCount]

Keeps only sources whose whole search -> detail -> toc -> content check passed, one per site
(the fastest variant when several sources point at the same host), favourite-group sources
first and the rest by measured speed. The original source JSON objects are written back
untouched apart from respondTime (the measured check time) and customOrder.
"""
import json
import sys
from urllib.parse import urlsplit

sys.stdout.reconfigure(encoding="utf-8")

out_dir, output = sys.argv[1], sys.argv[2]
max_count = int(sys.argv[3]) if len(sys.argv) > 3 else 1000

with open(f"{out_dir}/unique.json", encoding="utf-8") as f:
    raw_by_url = {s["bookSourceUrl"].strip(): s for s in json.load(f)}

rows = []
with open(f"{out_dir}/results.jsonl", encoding="utf-8") as f:
    for line in f:
        row = json.loads(line)
        if row.get("ok"):
            rows.append(row)


def site_key(url):
    base = url.split("#", 1)[0].strip()
    host = (urlsplit(base if "://" in base else "http://" + base).hostname or base).lower()
    for prefix in ("www.", "m.", "wap.", "mobile."):
        if host.startswith(prefix):
            host = host[len(prefix):]
    return host


best = {}
for row in rows:
    key = site_key(row["url"])
    if key not in best or row["ms"] < best[key]["ms"]:
        best[key] = row


def is_favourite(raw):
    return "常用" in (raw.get("bookSourceGroup") or "")


picked = sorted(best.values(), key=lambda r: (not is_favourite(raw_by_url[r["url"]]), r["ms"]))[:max_count]

result = []
for order, row in enumerate(picked):
    raw = dict(raw_by_url[row["url"]])
    raw["respondTime"] = row["ms"]
    raw["customOrder"] = order
    raw["enabled"] = True
    result.append(raw)

with open(output, "w", encoding="utf-8", newline="\n") as f:
    json.dump(result, f, ensure_ascii=False, indent=1)

types = {}
for raw in result:
    types[raw.get("bookSourceType", 0)] = types.get(raw.get("bookSourceType", 0), 0) + 1
print(f"passed {len(rows)}, distinct sites {len(best)}, written {len(result)}, by type {types}")
