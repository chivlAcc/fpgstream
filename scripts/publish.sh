#!/usr/bin/env bash
# Create the public repo, push, and tag. The tag triggers the build, verify and release workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
gh auth status || { echo "Run: gh auth login -s workflow" >&2; exit 1; }
VERSION=$(bash scripts/build.sh --print-versions | sed -n 's/^FFMPEG_VERSION=//p')
TAG=v1.0.0-ffmpeg-$VERSION
[ -d .git ] || git init -q -b main
git add -A
git update-index --chmod=+x scripts/*.sh
git diff --cached --quiet || git commit -qm "fpgstream: initial build system"
gh repo create fpgstream --public --source=. --remote=origin --push
git tag -a "$TAG" -m "$TAG"
git push origin "$TAG"
URL=$(gh repo view --json url -q .url)
echo "Repo:    $URL"
echo "Build:   $URL/actions"
echo "Release: $URL/releases/tag/$TAG (appears when the workflow passes)"
