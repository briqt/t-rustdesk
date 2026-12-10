#!/usr/bin/env bash
set -euo pipefail
version=$(gh api repos/rustdesk/rustdesk/releases/latest --jq 'select(.draft == false and .prerelease == false) | .tag_name')
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
revision=$(cat tools/t-rustdesk/version)
[[ $revision =~ ^[1-9][0-9]{0,2}$ ]]
tag="t-stable-$version-r$revision"
git fetch --no-tags https://github.com/rustdesk/rustdesk.git "refs/tags/$version"
upstream=$(git rev-parse 'FETCH_HEAD^{commit}')
if git show-ref --verify --quiet "refs/tags/$tag"; then
  git merge-base --is-ancestor "$upstream" "$tag" || { echo "Published upstream tag moved" >&2; exit 1; }
  if gh release view "$tag" --json isDraft --jq .isDraft | grep -qx false; then
    echo "build=false" >> "$GITHUB_OUTPUT"
    exit 0
  fi
fi
base=$(cat tools/t-rustdesk/upstream-base)
git config user.name 't-rustdesk release'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
if [[ $upstream != "$base" ]]; then
  git diff --binary "$base" HEAD > "$RUNNER_TEMP/enhancement.patch"
  git switch --detach "$upstream"
  git apply --index --3way "$RUNNER_TEMP/enhancement.patch"
  git commit -m "Apply t-rustdesk r$revision to RustDesk $version"
fi
source_sha=$(git rev-parse HEAD)
git push origin "HEAD:refs/heads/builds/$tag-$source_sha"
{
  echo "build=true"
  echo "source=$source_sha"
  echo "upstream=$upstream"
  echo "version=$version"
  echo "revision=$revision"
  echo "tag=$tag"
} >> "$GITHUB_OUTPUT"
