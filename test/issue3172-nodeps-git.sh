#!/usr/bin/env bash

. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
mkdir -p "$work_dir/repository/source" "$work_dir/project/source" "$work_dir/tools"
export REAL_GIT=$(command -v git)
export GIT_DOWNLOAD_LOG="$work_dir/git-downloads.log"
cat > "$work_dir/tools/git" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    case "$arg" in
        clone|fetch) printf '%s\n' "$arg" >> "$GIT_DOWNLOAD_LOG" ;;
    esac
done
exec "$REAL_GIT" "$@"
EOF
chmod +x "$work_dir/tools/git"
export PATH="$work_dir/tools:$PATH"

git init -q "$work_dir/repository"
git -C "$work_dir/repository" config user.name 'DUB Test'
git -C "$work_dir/repository" config user.email 'dub-test@example.invalid'
echo '{"name":"nodeps-dependency","targetType":"library"}' > "$work_dir/repository/dub.json"
echo 'module dependency; enum answer = 42;' > "$work_dir/repository/source/dependency.d"
git -C "$work_dir/repository" add .
git -C "$work_dir/repository" commit -qm fixture
reference=$(git -C "$work_dir/repository" rev-parse HEAD)
echo 'import dependency; void main() { assert(answer == 42); } unittest { assert(answer == 42); }' > "$work_dir/project/source/app.d"

run_dub() {
    "$DUB" "$@" --root="$work_dir/project" --compiler="${DC:-dmd}" --skip-registry=all --force
}

for mode in recipe selections transitive; do
    log "Git dependency specified through $mode"
    export DUB_HOME="$work_dir/cache-$mode"
    mkdir -p "$DUB_HOME"
    rm -f "$work_dir/project/dub.selections.json"
    dependency="{\"repository\":\"git+$work_dir/repository\",\"version\":\"$reference\"}"
    case "$mode" in
        recipe)
            echo "{\"name\":\"nodeps-consumer\",\"dependencies\":{\"nodeps-dependency\":$dependency}}" > "$work_dir/project/dub.json"
            ;;
        selections)
            echo '{"name":"nodeps-consumer","dependencies":{"nodeps-dependency":"*"}}' > "$work_dir/project/dub.json"
            echo "{\"fileVersion\":1,\"versions\":{\"nodeps-dependency\":$dependency}}" > "$work_dir/project/dub.selections.json"
            ;;
        transitive)
            mkdir -p "$work_dir/intermediate"
            echo "{\"name\":\"nodeps-intermediate\",\"targetType\":\"sourceLibrary\",\"dependencies\":{\"nodeps-dependency\":$dependency}}" > "$work_dir/intermediate/dub.json"
            echo "{\"name\":\"nodeps-consumer\",\"dependencies\":{\"nodeps-intermediate\":{\"path\":\"$work_dir/intermediate\"}}}" > "$work_dir/project/dub.json"
            ;;
    esac

    for command in build run test; do
        : > "$GIT_DOWNLOAD_LOG"
        if run_dub "$command" --nodeps > "$work_dir/missing.log" 2>&1; then
            die $LINENO "--nodeps accepted a missing Git dependency" "$(cat "$work_dir/missing.log")"
        fi
        grep -q "Cannot clone missing Git dependency 'nodeps-dependency'" "$work_dir/missing.log"
        test ! -s "$GIT_DOWNLOAD_LOG"
        test -z "$(find "$DUB_HOME" -type d -name .git -print)"
    done

    # Normal resolution still clones and builds the dependency.
    : > "$GIT_DOWNLOAD_LOG"
    run_dub run
    grep -q '^clone$' "$GIT_DOWNLOAD_LOG"
    test -n "$(find "$DUB_HOME" -type d -name .git -print)"

    # A cached dependency must work even when its original repository is gone.
    mv "$work_dir/repository" "$work_dir/repository-unavailable"
    for command in build run test; do
        : > "$GIT_DOWNLOAD_LOG"
        run_dub "$command" --nodeps
        test ! -s "$GIT_DOWNLOAD_LOG"
    done
    mv "$work_dir/repository-unavailable" "$work_dir/repository"
done

# An unselected optional dependency does not need to be available locally.
export DUB_HOME="$work_dir/cache-optional"
mkdir -p "$DUB_HOME"
rm -f "$work_dir/project/dub.selections.json"
echo "{\"name\":\"nodeps-consumer\",\"dependencies\":{\"nodeps-dependency\":{\"repository\":\"git+$work_dir/repository\",\"version\":\"$reference\",\"optional\":true,\"default\":false}}}" > "$work_dir/project/dub.json"
echo 'void main() {} unittest { assert(2 + 2 == 4); }' > "$work_dir/project/source/app.d"
for command in build run test; do
    : > "$GIT_DOWNLOAD_LOG"
    run_dub "$command" --nodeps
    test ! -s "$GIT_DOWNLOAD_LOG"
    test -z "$(find "$DUB_HOME" -type d -name .git -print)"
done
