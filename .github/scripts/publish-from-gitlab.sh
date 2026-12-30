#!/usr/bin/env bash
# Run by .github/workflows/publish-from-gitlab.yml. See the notes there.
set -euo pipefail

gitlab="${GITLAB_URL:-https://gitlab.com}"
project='shingokumon-group/sumi-guard'
api="$gitlab/api/v4/projects/${project//\//%2F}"
first='v0.11.0' # Older releases were handled by hand.
branch="${BRANCH:-master}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fetch() { curl -fsSL --retry 4 --retry-all-errors --max-time 120 "$1" -o "$2"; }

# GitLab being unreachable is not a failure: the next run tries again.
if ! fetch "$api/releases/permalink/latest" "$work/release.json"; then
  echo '::warning::GitLab could not be read. Trying again at the next run.'
  exit 0
fi
tag="$(jq -r .tag_name "$work/release.json")"
commit="$(jq -r .commit.id "$work/release.json")"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-preview)?$ && "$commit" =~ ^[0-9a-f]{40}$ ]] || { echo "Unexpected release: $tag $commit"; exit 1; }
if [[ "$(printf '%s\n' "$first" "$tag" | sort -V | head -n 1)" != "$first" ]]; then
  echo "$tag is older than $first. Nothing to do."
  exit 0
fi
here="$(gh release list --limit 100 --json tagName,isDraft --jq '.[] | select(.isDraft | not) | .tagName')"
if grep -Fxq "$tag" <<< "$here"; then
  echo "$tag is already here. Nothing to do."
  exit 0
fi

title="$tag を GitHub に載せられませんでした"
reported="$(gh issue list --state open --limit 100 --json title --jq '.[].title')"
if [[ "${EVENT:-}" == schedule ]] && grep -Fxq "$title" <<< "$reported"; then
  echo "An open issue already reports $tag. Run this workflow by hand after fixing it."
  exit 0
fi
stop() {
  echo "::error::$1"
  gh issue create --title "$title" --body "$1

GitLab の公開には影響ありません。直したあと、Actions の publish-from-gitlab を手で実行してください。
記録: ${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}"
  exit 1
}

# Code. The tag must be a commit that GitLab's own master contains.
git fetch -q --no-tags "$gitlab/$project.git" master "refs/tags/$tag"
source_commit="$(git ls-remote "$gitlab/$project.git" "refs/tags/$tag" "refs/tags/$tag^{}" | tail -n 1 | cut -f 1)"
[[ "$source_commit" == "$commit" ]] || stop "GitLab の Release とタグが別のコミットを指しています。"
gitlab_master="$(git ls-remote "$gitlab/$project.git" refs/heads/master | cut -f 1)"
git merge-base --is-ancestor "$commit" "$gitlab_master" || stop "タグが GitLab の master に含まれていません。"

# ZIP. It must match both the published sums and the install command in the
# tagged README.
zip="sumi-guard-$tag.zip"
page="$gitlab/$project/-/releases/$tag/downloads"
fetch "$page/$zip" "$work/$zip" && fetch "$page/SHA256SUMS.txt" "$work/SHA256SUMS.txt" ||
  stop "GitLab から ZIP を取得できませんでした。"
digest="$(sha256sum "$work/$zip" | cut -d ' ' -f 1 | tr a-f A-F)"
[[ "$(tr -d '\r\n' < "$work/SHA256SUMS.txt")" == "$digest  $zip" ]] || stop "ZIP と SHA256SUMS.txt が一致しません。"
grep -Fq "'$digest'" <<< "$(git show "$commit:README.md")" || stop "ZIP と README の導入行の SHA256 が一致しません。"

if ! git merge-base --is-ancestor "$commit" HEAD; then
  git config user.name 'github-actions[bot]'
  git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
  if ! git merge -q --no-ff -m "Merge GitLab $tag (${commit:0:7})" "$commit"; then
    files="$(git diff --name-only --diff-filter=U | tr '\n' ' ')"
    git merge --abort || true
    stop "GitLab $tag のコードを GitHub の $branch に合流できませんでした。食い違ったファイル: $files"
  fi
  git push -q origin "HEAD:refs/heads/$branch" ||
    stop "GitHub の $branch に送れませんでした。.github/workflows を変えた版は、この仕組みでは送れません。"
fi

# Release. The tag goes on the commit now on this branch, which contains the
# GitLab commit.
jq -r .description "$work/release.json" > "$work/notes.md"
flags=()
[[ "$tag" == *-preview ]] && flags+=(--prerelease)
gh release create "$tag" "$work/$zip" "$work/SHA256SUMS.txt" --target "$(git rev-parse HEAD)" \
  --title "$(jq -r .name "$work/release.json")" --notes-file "$work/notes.md" "${flags[@]}" ||
  stop "GitHub の Release を作れませんでした。コードは $branch に載っています。"
echo "Published $tag ($digest)"
