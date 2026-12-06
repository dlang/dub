#!/usr/bin/env bash

# Make sure the auto-generated 'dub_test_root' module is importable for
# non-all-at-once compilations too.

set -euo pipefail

TMPDIR=$(mktemp -d "$(basename "$0").XXXXXX")

pushd "$TMPDIR"
function cleanup {
    popd
    rm -rf "$TMPDIR"
}
trap cleanup EXIT


echo 'name "foo"' > dub.sdl

mkdir -p source
cat > source/foo.d <<'EOF'
import dub_test_root : allModules;
import std.meta : staticIndexOf;
static import target = allModules;

static assert(staticIndexOf!(target, allModules) >= 0);
EOF
echo 'module allModules;' > source/allModules.d

$DUB test --build-mode=singleFile
