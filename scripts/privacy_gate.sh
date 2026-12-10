#!/usr/bin/env bash
# privacy_gate.sh — fails if private infrastructure details leak into the repo.
# Checks: private keys, personal filesystem paths, private IP space, real
# tailnet hostnames, company/user strings, and tracked *.bak* files.
set -u
cd "$(dirname "$0")/.."
FAIL=0

note() { printf 'privacy_gate: %s\n' "$1"; }
bad()  { printf 'privacy_gate: FAIL: %s\n' "$1"; FAIL=1; }

# Scan tracked + untracked (non-ignored) text files.
FILES=$(git ls-files --cached --others --exclude-standard 2>/dev/null)

# Excluded from content scans per policy: CI workflows and this checker itself
# (it necessarily embeds the patterns it searches for).
content_excluded() {
  case "$1" in
    .github/workflows/*) return 0 ;;
    scripts/privacy_gate.sh) return 0 ;;
  esac
  return 1
}

# 1) Private keys.
for f in $FILES; do
  [ -f "$f" ] || continue
  content_excluded "$f" && continue
  if grep -qI -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' "$f" 2>/dev/null; then
    bad "private key material in $f"
  fi
done

# 2) Personal filesystem paths (/home/, /Users/, /mnt/).
for f in $FILES; do
  [ -f "$f" ] || continue
  content_excluded "$f" && continue
  if grep -qI -e '/home/' -e '/Users/' -e '/mnt/' "$f" 2>/dev/null; then
    bad "personal filesystem path in $f"
  fi
done

# 3) Private 10.10.x.x IPs.
for f in $FILES; do
  [ -f "$f" ] || continue
  content_excluded "$f" && continue
  if grep -qIE '\b10\.10\.[0-9]+\.[0-9]+\b' "$f" 2>/dev/null; then
    bad "private 10.10.x.x IP in $f"
  fi
done

# 4) Real tailnet hostnames (*.ts.net); synthetic example.ts.net / lane.ts.net in tests are OK.
for f in $FILES; do
  [ -f "$f" ] || continue
  content_excluded "$f" && continue
  hits=$(grep -oIE '[A-Za-z0-9._-]+\.ts\.net' "$f" 2>/dev/null) || true
  for h in $hits; do
    case "$h" in
      *example.ts.net|*lane.ts.net) continue ;;
      *) bad "tailnet hostname $h in $f" ;;
    esac
  done
done

# 5) Company/user strings.
for f in $FILES; do
  [ -f "$f" ] || continue
  content_excluded "$f" && continue
  if grep -qI -i -e 'ligandal' -e 'tail4035bc' "$f" 2>/dev/null; then
    bad "company/user string in $f"
  fi
done

# 6) Tracked backup files.
baks=$(git ls-files 2>/dev/null | grep -iE '\.bak' || true)
if [ -n "$baks" ]; then
  bad "tracked backup file(s): $baks"
fi

if [ "$FAIL" -eq 0 ]; then
  note "PASS — no private data detected"
else
  note "FAILED"
fi
exit "$FAIL"