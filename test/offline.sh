#!/usr/bin/env bash

. $(dirname "${BASH_SOURCE[0]}")/common.sh

temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/offline-test.XXXXXX")
temp_file="$temp_dir/output"
trap 'rm -rf "$temp_dir"' EXIT

$DUB build --offline --root="$CURR_DIR/1-exec-simple" --compiler=$DC > "$temp_file" 2>&1 \
    || die $LINENO "Offline build of a local project failed: $(cat "$temp_file")"

if $DUB fetch dub-offline-test-does-not-exist --offline \
    --registry=http://127.0.0.1:1/ > "$temp_file" 2>&1; then
    die $LINENO "Expected --offline to refuse fetching a package."
fi
grep -q "offline mode is enabled" "$temp_file" \
    || die $LINENO "Expected an offline error, got: $(cat "$temp_file")"

for env_value in 1 true TRUE; do
    if DUB_OFFLINE=$env_value $DUB search vibe-d \
        --registry=http://127.0.0.1:1/ > "$temp_file" 2>&1; then
        die $LINENO "Expected DUB_OFFLINE=$env_value to refuse searching registries."
    fi
    grep -q "offline mode is enabled" "$temp_file" \
        || die $LINENO "Expected an offline error for DUB_OFFLINE=$env_value, got: $(cat "$temp_file")"
done

mkdir -p "$temp_dir/git-dep/source"
cat > "$temp_dir/git-dep/dub.json" <<EOF
{
    "name": "git-dep",
    "dependencies": {
        "offline-git-dep": {
            "repository": "git+https://127.0.0.1:1/offline-git-dep.git",
            "version": "0000000000000000000000000000000000000000"
        }
    }
}
EOF
echo 'void main() {}' > "$temp_dir/git-dep/source/app.d"

if $DUB build --offline --root="$temp_dir/git-dep" --compiler=$DC > "$temp_file" 2>&1; then
    die $LINENO "Expected --offline to refuse cloning a git dependency."
fi
grep -q "offline mode is enabled" "$temp_file" \
    || die $LINENO "Expected an offline error, got: $(cat "$temp_file")"

mkdir -p "$temp_dir/uncached-dep/source"
cat > "$temp_dir/uncached-dep/dub.json" <<EOF
{
    "name": "uncached-dep",
    "dependencies": { "offline-nonexistent-dep": "~>1.0" }
}
EOF
cat > "$temp_dir/uncached-dep/dub.selections.json" <<EOF
{"fileVersion":1,"versions":{"offline-nonexistent-dep":"1.0.0"}}
EOF
echo 'void main() {}' > "$temp_dir/uncached-dep/source/app.d"

if $DUB build --offline --root="$temp_dir/uncached-dep" --compiler=$DC > "$temp_file" 2>&1; then
    die $LINENO "Expected --offline to refuse resolving an uncached selection."
fi
grep -q "offline mode is enabled" "$temp_file" \
    || die $LINENO "Expected an offline error, got: $(cat "$temp_file")"
if grep -q "Using latest matching version instead" "$temp_file"; then
    die $LINENO "Unexpected fallback to latest version in offline mode: $(cat "$temp_file")"
fi

mkdir -p "$temp_dir/add-dep/source"
echo '{"name":"add-dep"}' > "$temp_dir/add-dep/dub.json"
echo 'void main() {}' > "$temp_dir/add-dep/source/app.d"

if $DUB add diet-ng --offline --root="$temp_dir/add-dep" > "$temp_file" 2>&1; then
    die $LINENO "Expected --offline to refuse adding a dependency."
fi
grep -q "offline mode is enabled" "$temp_file" \
    || die $LINENO "Expected an offline error, got: $(cat "$temp_file")"

# Keep the cache isolated so a previous test cannot satisfy these requests.
export DUB_HOME="$temp_dir/home"
mkdir -p "$DUB_HOME" "$temp_dir/cached/source"
registry="file://$CURR_DIR/issue1556-fetch-and-build-pkgs"
echo '{"name":"cached","dependencies":{"dependency-package":"~>1.0"}}' > "$temp_dir/cached/dub.json"
echo 'void main() {}' > "$temp_dir/cached/source/app.d"

# A blocked remote registry must not prevent use of a later file registry.
$DUB fetch dependency-package@1.0.0 --offline --skip-registry=all \
    --registry=http://127.0.0.1:1/ --registry="$registry" > "$temp_file" 2>&1 \
    || die $LINENO "Local fetch failed: $(cat "$temp_file")"

# No selections file and no file registry. Only the cached version is available.
$DUB build --offline --root="$temp_dir/cached" --compiler=$DC > "$temp_file" 2>&1 \
    || die $LINENO "Cached build without selections failed: $(cat "$temp_file")"
grep -q '1\.0\.0' "$temp_dir/cached/dub.selections.json" \
    || die $LINENO 'Expected the cached version to be selected.'
DUB_OFFLINE=true $DUB fetch 'dependency-package@~>1.0' > "$temp_file" 2>&1 \
    || die $LINENO "Cached fetch by version range failed: $(cat "$temp_file")"
if $DUB fetch 'dependency-package@~>2.0' --offline > "$temp_file" 2>&1; then
    die $LINENO 'A cached version outside the requested range must not satisfy fetch.'
fi
grep -q "offline mode is enabled" "$temp_file" \
    || die $LINENO "Expected an offline error for the unavailable range: $(cat "$temp_file")"

# A blocked default registry must not discard a version found on disk.
$DUB add dependency-package --offline --registry="$registry" --root="$temp_dir/add-dep" > "$temp_file" 2>&1 \
    || die $LINENO "Adding from a file registry failed: $(cat "$temp_file")"
grep -q 'dependency-package' "$temp_dir/add-dep/dub.json" \
    || die $LINENO 'Missing dependency from the file registry.'
