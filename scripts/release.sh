#!/bin/zsh
# Usage: scripts/release.sh X.Y.Z
# Runs the tests, tags vX.Y.Z, pushes, and publishes a GitHub release with docs/releases/X.Y.Z.md as its notes.
# Theseus pins the engine by this tag in its project.yml.
set -euo pipefail

version=${1:?usage: scripts/release.sh X.Y.Z}
root="${0:A:h:h}"
notes="docs/releases/$version.md"

fail() { echo "$1" >&2; exit 1; }

cd "$root"
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail "version must be X.Y.Z"
[[ $(git branch --show-current) == main ]] || fail "release from main"
git diff --quiet HEAD || fail "commit or stash tracked changes first"
git rev-parse -q --verify "refs/tags/v$version" >/dev/null && fail "tag v$version already exists"
git cat-file -e "HEAD:$notes" 2>/dev/null || fail "commit release notes at $notes first"

swift test -q || fail "tests failed"

git tag -a "v$version" -m "ClaudeEngine $version"
git push -q origin main "v$version"
gh release create "v$version" --title "ClaudeEngine $version" --notes-file "$notes" --verify-tag
