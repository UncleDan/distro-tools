#!/usr/bin/env bash
# pkg-snapshot-smoke-test.sh by Daniele Lolli (UncleDan) feat. Claude AI - Release 26.11 - 2026-11-29 09-51-07
#
# Quick non destructive checks: syntax, shellcheck (if installed), save into a
# temporary directory, show, restore --dry-run --yes.
#   ./tests/pkg-snapshot-smoke-test.sh          (as a user)
#   sudo ./tests/pkg-snapshot-smoke-test.sh     (also tests the root code paths)
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -euo pipefail
cd "$(dirname "$0")/.."
PS=./pkg-snapshot.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "== syntax";      bash -n "$PS"
if command -v shellcheck >/dev/null; then
    echo "== shellcheck"; shellcheck -S warning "$PS" tests/pkg-snapshot-smoke-test.sh
fi
echo "== version";     "$PS" version
echo "== save";        "$PS" save -o "$tmp" -n test >/dev/null
test -s "$tmp/test.tgz"
echo "== manifest";    tar -xzf "$tmp/test.tgz" -C "$tmp" && jq -e '.format == "pkg-snapshot"' "$tmp/test/manifest.json" >/dev/null
echo "== show";        "$PS" show "$tmp/test.tgz" >/dev/null
echo "== show dir";    "$PS" show "$tmp/test" --packages >/dev/null
echo "== restore dry"; "$PS" restore "$tmp/test.tgz" --dry-run --yes --skip repos,apt >/dev/null
echo "== diff";        "$PS" diff "$tmp/test.tgz" "$tmp/test" -f json | jq -e '.changes | length == 0' >/dev/null
echo "OK"
