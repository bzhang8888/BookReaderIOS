"""Pick the bundled 官方书源 out of a SourceSurvey run.

Usage: python -I select.py <surveyOutDir[,surveyOutDir...]> <output.json> [maxCount]

Several survey runs (e.g. the Windows run on the home network and the macOS run with JS) are
merged: a source counts as working if any run passed it, with its fastest time. The first
directory is the latest run (current engine): a source it checked and failed for a reason other
than the network (timeouts, lost connections, DNS) is dropped even if an older run passed it.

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

raw_by_url = {}
passed = {}
for directory in out_dir.split(","):
    with open(f"{directory}/unique.json", encoding="utf-8") as f:
        for s in json.load(f):
            raw_by_url.setdefault(s["bookSourceUrl"].strip(), s)
    with open(f"{directory}/results.jsonl", encoding="utf-8") as f:
        for line in f:
            row = json.loads(line)
            row["url"] = row["url"].strip()
            if row.get("ok") and (row["url"] not in passed or row["ms"] < passed[row["url"]]["ms"]):
                passed[row["url"]] = row
NETWORK_HINTS = ("timed out", "Timeout", "connection was lost", "could not be found", "Could not connect",
                 "offline", "NSURLErrorDomain Code=-1001", "Code=-1004", "Code=-1005", "Code=-1200", "SSL")
latest = {}
with open(f"{out_dir.split(',')[0]}/results.jsonl", encoding="utf-8") as f:
    for line in f:
        row = json.loads(line)
        latest[row["url"].strip()] = row


def latest_real_failure(url):
    row = latest.get(url)
    if not row or row.get("ok") or not row.get("compatible", True):
        return False
    if row.get("timeout"):
        return False
    failed = [s for s in row.get("stages", []) if not s["success"] and s["stage"] != "发现页"]
    if not failed:
        return False
    return not any(hint in failed[0]["detail"] for hint in NETWORK_HINTS)


dropped = [url for url in passed if latest_real_failure(url)]
for url in dropped:
    del passed[url]
rows = list(passed.values())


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
print(f"dropped {len(dropped)} that fail in the latest run")
print(f"passed {len(rows)}, distinct sites {len(best)}, written {len(result)}, by type {types}")
