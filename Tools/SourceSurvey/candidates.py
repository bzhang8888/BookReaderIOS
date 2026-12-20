"""Build the on-phone check's candidate list out of a SourceSurvey run.

Usage: python -I candidates.py <surveyOutDir> <OfficialBookSources.json> <output.json> [extra.json ...]

The CI survey runs on a US machine with plain URLSession, so it fails sites that block it -- 人机验证,
anti-bot block pages, or Chinese hosts that just time out from abroad. Those are worth a second look
from a phone (its own network, plus the in-app browser for challenges). Candidates are survey sources
whose check failed at the domain/search step or timed out (not ones that clearly broke later in the
rules, and not dead DNS), plus any text sources from the extra files; one per site, skipping sites
already in the official list. Anti-bot-looking failures come first, timeouts after.
"""
import json
import sys
from urllib.parse import urlsplit

sys.stdout.reconfigure(encoding="utf-8")

survey_dir, official_path, output = sys.argv[1], sys.argv[2], sys.argv[3]
extras = sys.argv[4:]


def host(url):
    return urlsplit(url.strip()).netloc.lower().removeprefix("www.").removeprefix("m.")


official_hosts = {host(s["bookSourceUrl"]) for s in json.load(open(official_path, encoding="utf-8"))}
raw = {s["bookSourceUrl"].strip(): s for s in json.load(open(f"{survey_dir}/unique.json", encoding="utf-8"))}

DEAD = ("could not be found", "Code=-1003")
TIMEOUT = ("timed out", "Timeout", "connection was lost", "Code=-1001", "Code=-1005", "Could not connect", "Code=-1004")


def rank(row):
    """0 = looks blocked (best candidates), 1 = timed out, None = not a candidate."""
    if row.get("ok") or not row.get("compatible", True):
        return None
    if row.get("timeout"):
        return 1
    failed = [s for s in row.get("stages", []) if not s["success"] and s["stage"] != "发现页"]
    if not failed:
        return None
    stage, detail = failed[0]["stage"], failed[0]["detail"]
    if any(h in detail for h in DEAD):
        return None
    if any(h in detail for h in TIMEOUT):
        return 1
    if stage in ("域名可达性", "搜索"):
        return 0
    return None


picked = {}
for line in open(f"{survey_dir}/results.jsonl", encoding="utf-8"):
    row = json.loads(line)
    url = row["url"].strip()
    r = rank(row)
    if r is None or url not in raw:
        continue
    h = host(url)
    if not h or h in official_hosts:
        continue
    if h not in picked or r < picked[h][0]:
        picked[h] = (r, raw[url])

for path in extras:
    data = json.load(open(path, encoding="utf-8"))
    for s in data if isinstance(data, list) else [data]:
        if s.get("bookSourceType", 0) != 0 or not s.get("searchUrl"):
            continue
        h = host(s.get("bookSourceUrl", ""))
        if not h or h in official_hosts:
            continue
        picked.setdefault(h, (0, s))

ordered = [s for _, s in sorted(picked.values(), key=lambda x: x[0])]
for i, s in enumerate(ordered):
    s["customOrder"] = i
with open(output, "w", encoding="utf-8") as f:
    json.dump(ordered, f, ensure_ascii=False)
print(f"{len(ordered)} candidates ({sum(1 for r, _ in picked.values() if r == 0)} blocked-looking) -> {output}")
