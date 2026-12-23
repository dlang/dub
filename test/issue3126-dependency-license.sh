#!/usr/bin/env bash

. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
mkdir -p "$work_dir"/{project,project/own,dependency,dependency/sub}/source

echo '{"name":"dependency","license":"MIT","targetType":"none","subPackages":["./sub"]}' > "$work_dir/dependency/dub.json"
echo '{"name":"sub","license":"BSL-1.0","targetType":"sourceLibrary"}' > "$work_dir/dependency/sub/dub.json"
echo 'module sub;' > "$work_dir/dependency/sub/source/sub.d"

echo '{"name":"own","license":"BSL-1.0","targetType":"sourceLibrary"}' > "$work_dir/project/own/dub.json"
echo 'module own;' > "$work_dir/project/own/source/own.d"
echo 'void main() {}' > "$work_dir/project/source/app.d"
cat > "$work_dir/project/dub.json" <<EOF
{
    "name": "project",
    "license": "MIT",
    "subPackages": ["./own"],
    "dependencies": {
        "project:own": "*",
        "dependency:sub": {"path": "../dependency"}
    }
}
EOF

output=$("$DUB" build --root="$work_dir/project" --compiler="${DC:-dmd}" --skip-registry=all --force 2>&1)

if ! grep -q 'License in sub-package project:own' <<< "$output"; then
    die $LINENO 'No license warning for a sub-package of the project' "$output"
fi
if grep -q 'License in sub-package dependency:sub' <<< "$output"; then
    die $LINENO 'License warning for a sub-package of a dependency' "$output"
fi
