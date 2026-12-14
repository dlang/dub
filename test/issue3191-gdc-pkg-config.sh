#!/usr/bin/env bash

. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

GDC=""
for compiler in "${DC}" gdc gdc-16 gdc-15 gdc-14 gdc-13; do
    if [[ "$(basename "$compiler")" == *gdc* ]] && command -v "$compiler" >/dev/null; then
        GDC="$compiler"
        break
    fi
done
if [ -z "$GDC" ] || ! command -v pkg-config >/dev/null; then
    echo "Skipping issue3191-gdc-pkg-config: GDC and pkg-config are required."
    exit 0
fi

ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT"' EXIT
mkdir "$ROOT/source" "$ROOT/include"
cat > "$ROOT/dub.sdl" <<'EOF'
name "issue3191-gdc-pkg-config"
libs "dub-issue3191"
EOF
cat > "$ROOT/source/app.d" <<'EOF'
void main() {}
EOF
cat > "$ROOT/dub-issue3191.pc" <<'EOF'
Name: dub-issue3191
Description: DUB GDC pkg-config regression fixture
Version: 1.0
Libs: -lm
Cflags: -I${pcfiledir}/include -DDUB_ISSUE3191=1
EOF

if ! DUB_HOME="$ROOT/dub-home" PKG_CONFIG_PATH="$ROOT" "$DUB" run --force --compiler="$GDC" --skip-registry=all --root="$ROOT" -v > "$ROOT/output" 2>&1; then
    cat "$ROOT/output"
    exit 1
fi
grep -F -- "-I$ROOT/include" "$ROOT/output"
grep -F -- "-DDUB_ISSUE3191=1" "$ROOT/output"
if grep -F -- "-P-I$ROOT/include" "$ROOT/output" || grep -F -- "-P-DDUB_ISSUE3191=1" "$ROOT/output"; then
    die $LINENO "GDC received DMD/LDC preprocessor forwarding flags."
fi
