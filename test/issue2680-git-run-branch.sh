#!/usr/bin/env bash

. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
mkdir -p "$work_dir/repository/source" "$work_dir/project"
git init -q "$work_dir/repository"
git -C "$work_dir/repository" config user.name 'DUB Test'
git -C "$work_dir/repository" config user.email 'dub-test@example.invalid'

cat > "$work_dir/repository/dub.json" <<'EOF'
{
    "name": "git-run-branch",
    "targetType": "executable"
}
EOF
echo 'import std.stdio; void main() { writeln("main branch"); }' > "$work_dir/repository/source/app.d"
git -C "$work_dir/repository" add .
git -C "$work_dir/repository" commit -qm 'initial package'
git -C "$work_dir/repository" branch -M main
git -C "$work_dir/repository" checkout -qb feature
echo 'import std.stdio; void main() { writeln("feature branch"); }' > "$work_dir/repository/source/app.d"
git -C "$work_dir/repository" commit -qam 'feature implementation'
git -C "$work_dir/repository" checkout -q main

export DUB_HOME="$work_dir/dub-home"
mkdir -p "$DUB_HOME"

# Running a Git URL with a branch selector should check out and execute that branch.
"$DUB" run "git+$work_dir/repository@~feature" \
    --root="$work_dir/project" --compiler="${DC:-dmd}" --skip-registry=all --force \
    | grep -q '^feature branch$'

# A different remote with the same package name and branch must not reuse the
# first repository's cache entry.
mkdir -p "$work_dir/repository-two/source" "$work_dir/project-two"
git init -q "$work_dir/repository-two"
git -C "$work_dir/repository-two" config user.name 'DUB Test'
git -C "$work_dir/repository-two" config user.email 'dub-test@example.invalid'
cat > "$work_dir/repository-two/dub.json" <<'EOF'
{
    "name": "git-run-branch",
    "targetType": "executable"
}
EOF
echo 'import std.stdio; void main() { writeln("second repository"); }' > "$work_dir/repository-two/source/app.d"
git -C "$work_dir/repository-two" add .
git -C "$work_dir/repository-two" commit -qm 'second repository feature'
git -C "$work_dir/repository-two" branch -M feature

"$DUB" run "git+$work_dir/repository-two@~feature" \
    --root="$work_dir/project-two" --compiler="${DC:-dmd}" --skip-registry=all --force \
    | grep -q '^second repository$'

# Re-run the first remote to ensure the second remote did not overwrite its cache.
"$DUB" run "git+$work_dir/repository@~feature" \
    --root="$work_dir/project" --compiler="${DC:-dmd}" --skip-registry=all --force \
    | grep -q '^feature branch$'
