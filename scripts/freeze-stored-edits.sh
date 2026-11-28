#!/bin/zsh
# Freezes what a released version stores in people's photos, so every later version is
# tested against it (StoredEditsTests).
#
#   scripts/freeze-stored-edits.sh v1.0.7     after tagging a release
#
# Checks the tag out into a temporary worktree, builds that version's own EditorCore with
# scripts/stored-edits/StoredEditGenerator.swift (or, if it doesn't compile there, the
# newest StoredEditGenerator-<tag>.swift variant that does), and writes one edit holding
# every parameter, mask, retouch and output setting that version knows, as recipe JSON and
# as the compressed adjustment data saved into Photos, plus its parameter catalog and defaults, to
# Packages/EditorCore/Tests/EditorCoreTests/Fixtures/StoredEdits/<version>/.
# The folder is append-only: an existing version is never rewritten, and the files'
# hashes go into StoredEdits/SHA256SUMS, which the tests check. A release whose recipe
# code didn't change since the last frozen one writes identical files; it's skipped.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD

tag=${1:?usage: scripts/freeze-stored-edits.sh <tag>}
git rev-parse -q --verify "refs/tags/$tag" >/dev/null || { echo "No tag $tag" >&2; exit 1; }
version=${tag#v}
store=$root/Packages/EditorCore/Tests/EditorCoreTests/Fixtures/StoredEdits
[[ -e $store/$version ]] && { echo "$version is already frozen; frozen edits are never rewritten." >&2; exit 1; }

work=$(mktemp -d /private/tmp/freeze-stored-edits.XXXXXX)
cleanup() { git worktree remove --force $work/src >/dev/null 2>&1 || true; rm -rf $work; }
trap cleanup EXIT
git worktree add -q --detach $work/src $tag
tests=$work/src/Packages/EditorCore/Tests/EditorCoreTests
mkdir -p $work/out

# The current generator first, then older variants, newest first.
generators=(scripts/stored-edits/StoredEditGenerator.swift ${(On)$(ls scripts/stored-edits/StoredEditGenerator-v*.swift)})
for generator in $generators; do
    cp $generator $tests/StoredEditGenerator.swift
    echo "Building $tag's EditorCore with ${generator:t}…"
    if STORED_EDIT_OUT=$work/out swift test --package-path $work/src/Packages/EditorCore \
        --filter writeStoredEdit > $work/build.log 2>&1 && [[ -s $work/out/everything.json ]]; then
        break
    fi
    grep -E "error:" $work/build.log | head -3 || true
done
[[ -s $work/out/everything.json ]] || { echo "No generator built against $tag ($work/build.log)" >&2; exit 1; }

# Skip a release whose recipe code wrote the same thing as an already frozen one.
for frozen in $store/*(N/); do
    if cmp -s $frozen/everything.json $work/out/everything.json && cmp -s $frozen/catalog.json $work/out/catalog.json; then
        echo "$tag writes the same edit and defaults as ${frozen:t}; nothing to freeze."
        exit 0
    fi
done

mkdir -p $store/$version
cp $work/out/* $store/$version/
( cd $store && shasum -a 256 $version/* >> SHA256SUMS && sort -k2 -o SHA256SUMS SHA256SUMS )
echo "Froze $tag into ${store#$root/}/$version/: $(ls $store/$version | tr '\n' ' ')"
