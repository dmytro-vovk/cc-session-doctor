#!/usr/bin/env bash
# Publishes site/ as the Cloudflare Worker "cc-session-doctor" (static assets, served at
# https://ccsessiondoctor.app). First points the download button at the latest *published*
# GitHub release, so run it after `gh release create`; a changed button is committed before
# the upload, so what's live is always a commit. Needs `npx wrangler login` once.
# Pass --dry-run to stop before uploading.
set -euo pipefail
cd "$(dirname "$0")/.."
# Account IDs aren't secret; this one owns the ccsessiondoctor.app zone.
export CLOUDFLARE_ACCOUNT_ID="${CLOUDFLARE_ACCOUNT_ID:-83517f6e6f8c8c1a4816e6fe9e4613e1}"
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1

# The download-button commit lands on the current branch, and what is live should be what main has.
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [ "$DRY" = 0 ] && [ "$BRANCH" != "main" ]; then
  echo "!! on '$BRANCH', not main; deploy from main (or pass --dry-run)." >&2
  exit 1
fi
if [ -n "$(git status --porcelain -- site wrangler.toml)" ]; then
  echo "!! site/ has uncommitted changes; commit them first so the deploy matches a commit." >&2
  git status --short -- site wrangler.toml >&2
  exit 1
fi
git fetch -q origin main
if [ "$DRY" = 0 ] && [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
  echo "!! main is not at origin/main; pull or push first, so what's live is a pushed commit." >&2
  exit 1
fi
TAG=$(gh release view --json tagName -q .tagName)
if ! [[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "!! latest release tag '$TAG' is not vX.Y.Z." >&2
  exit 1
fi
DMG="CCSessionDoctor-${TAG#v}.dmg"
# Read the list whole first: grep -q in a pipe can stop gh early (SIGPIPE), which pipefail reports as missing.
ASSETS="$(gh release view "$TAG" --json assets -q '.assets[].name')"
if ! grep -qxF "$DMG" <<< "$ASSETS"; then
  echo "!! release $TAG has no $DMG; the button would point at a missing file." >&2
  exit 1
fi
scripts/bump-site-version.sh "$TAG" >/dev/null
if ! git diff --quiet -- site/index.html; then
  if [ "$DRY" = 1 ]; then
    echo "==> would commit: site download points at $TAG"; git diff --stat -- site/index.html
    git checkout -- site/index.html
  else
    git commit -q -m "site: download points at $TAG" -- site/index.html
    git push -q origin main
    echo "==> committed and pushed: site download points at $TAG"
  fi
fi
echo "==> download button: $(grep -o 'releases/download/[^"]*' site/index.html)"
if [ "$DRY" = 1 ]; then echo "==> dry run: not uploading"; exit 0; fi
npx -y wrangler@4 deploy --message "$(git rev-parse --short HEAD) $(git log -1 --format=%s)"
