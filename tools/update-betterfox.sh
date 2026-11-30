#!/usr/bin/env bash
# Update the pinned Betterfox (browser/betterfox/user.js) on purpose: fetch
# the latest commit, show what changed, and replace it only when asked.
# ./setup then applies it to LibreWolf and Firefox.
set -euo pipefail

repo=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
pinned=$repo/browser/betterfox
api=https://api.github.com/repos/yokoffing/Betterfox/commits/main
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

commit=$(curl -fsS --max-time 20 "$api" | python3 -c 'import json, sys; c = json.load(sys.stdin); print(c["sha"], c["commit"]["committer"]["date"][:10])')
read -r sha date <<<"$commit"
if grep -q "$sha" "$pinned/SOURCE"; then
    printf 'Betterfox is current: commit %s (%s).\n' "${sha:0:7}" "$date"
    exit 0
fi
# Upstream uses Windows line endings; the pinned copy keeps plain ones.
curl -fsS --max-time 20 "https://raw.githubusercontent.com/yokoffing/Betterfox/$sha/user.js" | tr -d '\r' >"$scratch/user.js"
version=$(sed -n 's/^ \* version: \([0-9]*\).*/\1/p' "$scratch/user.js" | head -n 1)

printf 'Betterfox %s, commit %s (%s). Changes against the pinned copy:\n\n' "${version:-?}" "${sha:0:7}" "$date"
diff -u "$pinned/user.js" "$scratch/user.js" || true
printf '\nReplace the pinned Betterfox with this? [y/N] '
read -r answer
[[ $answer == [yY]* ]] || { printf '%s\n' 'Nothing was changed.'; exit 0; }

install -m 644 "$scratch/user.js" "$pinned/user.js"
sed -i "s/^version .*/version ${version:-?}, commit $sha ($date)/" "$pinned/SOURCE"
printf '%s\n' "Updated. Review it with git diff, then run ./setup to apply it."
