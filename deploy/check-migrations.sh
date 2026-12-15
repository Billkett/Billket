#!/usr/bin/env bash
# Checks migration SQL against deploy/migration-policy.txt.
#   check-migrations.sh scan DIR NAME...     fail if a listed migration has a risky
#                                            statement that is not in the policy
#   check-migrations.sh barriers NAME...     print the names that are rollback barriers
# Risky = anything that can break the server version still running during the
# deploy, or an older one after a rollback: DROP, RENAME, type changes,
# SET NOT NULL, NOT NULL columns without DEFAULT, TRUNCATE, DELETE, UPDATE.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
POLICY="$HERE/migration-policy.txt"

policy_kind() { awk -v n="$1" '$1==n {print $2}' "$POLICY" | head -1; }

risky_lines() {
  local body; body=$(sed -e 's/--.*$//' "$1")
  {
    echo "$body" | grep -inE \
      '^[[:space:]]*(DROP[[:space:]]|TRUNCATE|DELETE[[:space:]]+FROM|UPDATE[[:space:]])|DROP[[:space:]]+(COLUMN|TABLE|CONSTRAINT|INDEX|TYPE|SCHEMA|DEFAULT)|RENAME[[:space:]]|SET[[:space:]]+DATA[[:space:]]+TYPE|ALTER[[:space:]]+COLUMN[^;]*[[:space:]]TYPE[[:space:]]|SET[[:space:]]+NOT[[:space:]]+NULL' || true
    echo "$body" | grep -inE 'ADD[[:space:]]+COLUMN[^;]*NOT[[:space:]]+NULL' | grep -viE 'DEFAULT' || true
  } | sort -t: -k1,1n -u
}

cmd=${1:-}; shift || true
case "$cmd" in
  scan)
    dir=$1; shift
    bad=0
    for name in "$@"; do
      f="$dir/$name/migration.sql"
      [ -f "$f" ] || continue
      lines=$(risky_lines "$f")
      [ -z "$lines" ] && continue
      kind=$(policy_kind "$name")
      if [ -z "$kind" ]; then
        echo "Migration $name is not additive and is not in deploy/migration-policy.txt:" >&2
        echo "$lines" | sed 's/^/    /' >&2
        bad=1
      else
        echo "Migration $name: not additive, listed as '$kind' in the policy."
      fi
    done
    exit $bad ;;
  barriers)
    for name in "$@"; do [ "$(policy_kind "$name")" = "barrier" ] && echo "$name"; done
    exit 0 ;;
  *) echo "usage: $0 scan DIR NAME... | barriers NAME..." >&2; exit 2 ;;
esac
