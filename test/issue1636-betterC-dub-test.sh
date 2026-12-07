#!/bin/bash
set -eu

fixture="${CURR_DIR}/issue1636-betterC-dub-test"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

for encoding in UTF-8 UTF-16 UTF-32; do
	mkdir "$work/$encoding"
	cd "$work/$encoding"
	cp -R "$fixture/source" "$fixture/dub.json" .
	iconv -f UTF-8 -t "$encoding" "$fixture/source/checks/package.d" > source/checks/package.d
	output=$("$DUB" test --compiler="${DC:-dmd}")
	grep -q "^TEST_WAS_RUN" <<< "$output"
	grep -q "^PACKAGE_TEST_WAS_RUN" <<< "$output"
done
