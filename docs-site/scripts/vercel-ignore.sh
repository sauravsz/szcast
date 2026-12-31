#!/bin/sh
set -u

# Vercel ignoreCommand exit codes: 0 skips the build, 1 proceeds with the build.
if [ -n "${VERCEL_GIT_PREVIOUS_SHA:-}" ] && git cat-file -e "${VERCEL_GIT_PREVIOUS_SHA}^{commit}" 2>/dev/null; then
  git diff --quiet "$VERCEL_GIT_PREVIOUS_SHA" HEAD -- . && exit 0 || exit 1
elif git rev-parse -q --verify HEAD^ >/dev/null 2>&1; then
  git diff --quiet HEAD^ HEAD -- . && exit 0 || exit 1
fi

exit 1
