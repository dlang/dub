#!/usr/bin/env bash
. $(dirname "${BASH_SOURCE[0]}")/common.sh

set -euo pipefail

CURR_DIR=$(pwd)
TEST_DIR=$(mktemp -d)
trap 'cd "$CURR_DIR"; rm -rf "$TEST_DIR"' EXIT

mkdir -p "$TEST_DIR/source"

cat << 'JSON' > "$TEST_DIR/dub.json"
{
	"name": "issue3205-test",
	"targetType": "executable"
}
JSON

# 1. Version A (older mtime)
cat << 'DLANG' > "$TEST_DIR/source/app.d"
import std.stdio;
void main() { writeln("built from A"); }
DLANG
touch -t 202001010000 "$TEST_DIR/source/app.d"

# 2. Version B (newer mtime) -> build and populate cache
cat << 'DLANG' > "$TEST_DIR/source/app.d"
import std.stdio;
void main() { writeln("built from B"); }
DLANG

cd "$TEST_DIR"
OUT_B=$("$DUB" run --quiet)
if [ "$OUT_B" != "built from B" ]; then
	die $LINENO "Expected 'built from B', got '$OUT_B'"
fi

# 3. Revert to A with an older mtime and remove target binary
cat << 'DLANG' > "$TEST_DIR/source/app.d"
import std.stdio;
void main() { writeln("built from A"); }
DLANG
touch -t 202001010000 "$TEST_DIR/source/app.d"
rm -f "$TEST_DIR/issue3205-test"

# 4. Run again -> must rebuild A instead of restoring stale B from cache
OUT_A=$("$DUB" run --quiet)
if [ "$OUT_A" != "built from A" ]; then
	die $LINENO "Stale cache used! Expected 'built from A', got '$OUT_A'"
fi
