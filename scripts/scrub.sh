#!/usr/bin/env bash
# Scrub a raw n8n export and prove the result is clean.
#
#   scripts/scrub.sh <raw-export.json> <clean-output.json>
#
# Keep raw exports OUTSIDE this repo (e.g. ~/Downloads). The clean file is
# written only if both leak checks pass; otherwise it prints LEAK and exits 1.
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "usage: $0 <raw-export.json> <clean-output.json>" >&2
  exit 2
fi
raw=$1
out=$2
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

jq -f "$here/scrub.jq" "$raw" > "$tmp"

# Check 1: the exact private values, read from the RAW export at run time,
# so they never have to be written down anywhere in the repo.
private=$(jq -r '
  (if type == "array" then .[0] else . end)
  | [ .nodes[].parameters
    | (.documentId.value?, .documentId.cachedResultUrl?,
       .sheetName.cachedResultUrl?, .fromEmail?, .toEmail?) ]
  | map(select(type == "string" and . != ""
               and . != "YOUR_SHEET_ID" and . != "you@example.com"))
  | unique[]' "$raw")
exact=""
if [ -n "$private" ]; then
  exact=$(grep -n -F "$private" "$tmp" || true)
fi

# Check 2: anything that LOOKS private (an email address or a Google Sheets
# link), so a value the scrub doesn't know about is still caught.
pattern=$(grep -n -i -E '[a-z0-9._-]+@[a-z0-9.-]+\.[a-z]+|docs\.google\.com' "$tmp" \
  | grep -v -i 'you@example\.com' || true)

if [ -n "$exact" ] || [ -n "$pattern" ]; then
  echo "LEAK in scrubbed $(basename "$raw"); nothing written." >&2
  [ -n "$exact" ] && echo "  exact private values found: $(echo "$exact" | wc -l | tr -d ' ') line(s)" >&2
  [ -n "$pattern" ] && echo "  look-alike values found on lines: $(echo "$pattern" | cut -d: -f1 | tr '\n' ' ')" >&2
  exit 1
fi

mkdir -p "$(dirname "$out")"
mv "$tmp" "$out"
trap - EXIT
echo "CLEAN: $out"
