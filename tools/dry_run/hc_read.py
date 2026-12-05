"""One read-only GraphQL request for tools/dry_run: request JSON file in, response JSON on stdout.

Usage: python3 -I hc_read.py <helper_dir> <request.json>
helper_dir holds hc.py with q(query, variables) doing the authenticated POST; the token never passes through here.
A request whose text contains a mutation is refused before it reaches the helper.
"""
import json
import re
import sys

helper_dir, request_path = sys.argv[1], sys.argv[2]
with open(request_path, encoding="utf-8") as f:
    request = json.load(f)
query = request["query"]
if re.search(r"\bmutation\b", query):
    sys.exit("hc_read.py: refused, the request is a mutation")
sys.path.insert(0, helper_dir)
import hc  # noqa: E402

print(json.dumps(hc.q(query, request.get("variables") or {}), ensure_ascii=False))
