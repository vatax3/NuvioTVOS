#!/bin/bash
#
# Fails when a localisation key has no entry, or when any shipped language table drifts from `en`.
#
# Checks every `Resources/*.lproj/Localizable.strings`:
#   * every key the source asks for exists in `en`
#   * every table carries the exact same set of keys as `en` (no missing, no extra)
#   * no table defines a key twice
#
# Usage: Scripts/check-localisation-keys.sh
set -uo pipefail
cd "$(dirname "$0")/.."

EN="Resources/en.lproj/Localizable.strings"

if [ ! -f "$EN" ]; then
  echo "error: $EN is missing" >&2
  exit 1
fi

keys_in() {
  grep -oE '^"[^"]+"' "$1" | tr -d '"' | sort -u
}

# `L10n.text("key"` and `L10n.format("key"` — the only two entry points.
used_keys() {
  find Sources -name '*.swift' -exec cat {} + | tr '\n' ' ' \
    | grep -oE 'L10n\.(text|format)\(\s*"[^"]+"' \
    | sed -E 's/.*\([[:space:]]*"//; s/"$//' \
    | sort -u
}

en_keys=$(keys_in "$EN")
used=$(used_keys)

status=0

missing_en=$(comm -23 <(echo "$used") <(echo "$en_keys"))
if [ -n "$missing_en" ]; then
  echo "error: keys used in Sources with no entry in $EN:" >&2
  echo "$missing_en" | sed 's/^/  /' >&2
  status=1
fi

table_count=0
for table in Resources/*.lproj/Localizable.strings; do
  [ -f "$table" ] || continue
  table_count=$((table_count + 1))

  duplicates=$(grep -oE '^"[^"]+"' "$table" | sort | uniq -d)
  if [ -n "$duplicates" ]; then
    echo "error: keys defined more than once in $table:" >&2
    echo "$duplicates" | sed 's/^/  /' >&2
    status=1
  fi

  [ "$table" = "$EN" ] && continue

  lang_keys=$(keys_in "$table")

  missing_lang=$(comm -23 <(echo "$en_keys") <(echo "$lang_keys"))
  if [ -n "$missing_lang" ]; then
    echo "error: keys in $EN missing from $table:" >&2
    echo "$missing_lang" | head -n 20 | sed 's/^/  /' >&2
    status=1
  fi

  extra_lang=$(comm -13 <(echo "$en_keys") <(echo "$lang_keys"))
  if [ -n "$extra_lang" ]; then
    echo "error: keys in $table that no longer exist in $EN:" >&2
    echo "$extra_lang" | head -n 20 | sed 's/^/  /' >&2
    status=1
  fi
done

orphans=$(comm -13 <(echo "$used") <(echo "$en_keys"))
if [ -n "$orphans" ]; then
  echo "note: defined but never asked for:"
  echo "$orphans" | sed 's/^/  /'
fi

if [ $status -eq 0 ]; then
  echo "Localisation: $(echo "$used" | wc -l | tr -d ' ') keys used, $(echo "$en_keys" | wc -l | tr -d ' ') defined across $table_count tables"
fi
exit $status
