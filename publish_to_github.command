#!/bin/bash
# Publishes this folder as a public GitHub repository using the GitHub CLI (gh).
# One-time setup:  brew install gh && gh auth login
# Usage:           ./publish_to_github.command [repo-name]
set -euo pipefail
cd "$(dirname "$0")"
REPO="${1:-movie-version-checker}"
DESC="Lightweight macOS app that compares up to 10 versions of a movie (resolution, HDR/Dolby Vision, audio, codec, integrity, VMAF/SSIM) and keeps the best one. EN/AR."

if ! command -v gh >/dev/null 2>&1; then
  echo "GitHub CLI not found. Install it with: brew install gh   then run: gh auth login"; exit 1
fi
gh auth status >/dev/null 2>&1 || { echo "Not logged in. Run: gh auth login"; exit 1; }

NAME="$(git config user.name 2>/dev/null || id -F)"
if grep -q "YOUR NAME" LICENSE; then sed -i '' "s/YOUR NAME/${NAME}/" LICENSE; fi

[ -d .git ] || git init -b main >/dev/null
git add -A
git commit -m "Initial release: Movie Version Checker v1.0.0" >/dev/null 2>&1 || true

gh repo create "$REPO" --public --source=. --remote=origin --push --description "$DESC"
gh repo edit --add-topic macos --add-topic swift --add-topic swiftui --add-topic video \
  --add-topic movies --add-topic mediainfo --add-topic ffmpeg --add-topic dolby-vision --add-topic hdr --add-topic arabic

ASSET=()
if [ -d "dist/Movie Version Checker.app" ]; then
  ditto -c -k --keepParent "dist/Movie Version Checker.app" "dist/MovieVersionChecker-macOS.zip"
  ASSET=("dist/MovieVersionChecker-macOS.zip")
fi
gh release create v1.0.0 "${ASSET[@]}" --title "v1.0.0" --notes-file RELEASE_NOTES.md
gh repo view --web
