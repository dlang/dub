#!/usr/bin/env bash
set -euo pipefail

set +u
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
set -u
CURR_DIR="${CURR_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

BASE="${CURR_DIR}/issue2213-buildtype-options"
rm -rf "$BASE"
trap 'rm -rf "$BASE"' EXIT

# 1. Custom buildType without buildOptions preserves default debug options
mkdir -p "$BASE/t1/source"
cat << 'JSON' > "$BASE/t1/dub.json"
{
  "name": "t1",
  "buildTypes": {
    "debug": {
      "sourceFiles": ["source/app.d"]
    }
  }
}
JSON
printf 'void main() {}\n' > "$BASE/t1/source/app.d"
OUT1="$("$DUB" describe --root="$BASE/t1" --build=debug)"
echo "$OUT1" | grep -q "debugMode" || die $LINENO "Missing debugMode default"
echo "$OUT1" | grep -q "debugInfo" || die $LINENO "Missing debugInfo default"

# 2. Explicit buildOptions override does not inject extra default flags
mkdir -p "$BASE/t2/source"
cat << 'JSON' > "$BASE/t2/dub.json"
{
  "name": "t2",
  "buildTypes": {
    "custom": {
      "buildOptions": ["warningsAsErrors"]
    }
  }
}
JSON
printf 'void main() {}\n' > "$BASE/t2/source/app.d"
OUT2="$("$DUB" describe --root="$BASE/t2" --build=custom)"
echo "$OUT2" | grep -q "warningsAsErrors" || die $LINENO "Missing warningsAsErrors"
if echo "$OUT2" | grep -q "debugMode"; then
  die $LINENO "Unexpected debugMode injected"
fi

# 3. Unknown custom buildType name does not crash/reject
mkdir -p "$BASE/t3/source"
cat << 'JSON' > "$BASE/t3/dub.json"
{
  "name": "t3",
  "buildTypes": {
    "my-custom-type": {
      "sourceFiles": ["source/app.d"]
    }
  }
}
JSON
printf 'void main() {}\n' > "$BASE/t3/source/app.d"
"$DUB" describe --root="$BASE/t3" --build=my-custom-type >/dev/null || die $LINENO "Unknown buildType failed"
