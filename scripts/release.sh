#!/usr/bin/env bash
# Prepare and tag an APK release (Section 12.2). Two steps, so the notes are written before the tag
# exists (D-172):
#
#   scripts/release.sh <driver|operator|manager> <major|minor|patch> [--beta] [--mandatory] [--min-supported <code>]
#       bumps release/versions.json (versionName, versionCode + 1, channel, mandatory,
#       minSupportedVersionCode) and writes release/notes/<flavor>-<ver>.md from the template.
#   (edit the notes)
#   scripts/release.sh <flavor> --tag
#       checks the notes, commits "release(<flavor>): v<ver> (<code>)" and tags <flavor>-v<ver>.
#   git push origin HEAD <flavor>-v<ver>     → .github/workflows/release-android.yml builds and publishes
#
# Commits as the repository's configured user, with no trailers (Section 19.4). Nothing is pushed.
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
cd "$root"
flavor="${1:-}"; action="${2:-}"
case "$flavor" in driver|operator|manager) ;; *) sed -n '2,14p' "$0" >&2; exit 2;; esac
shift 2 || { sed -n '2,14p' "$0" >&2; exit 2; }

py() { "${PYTHON:-python}" "$@" | tr -d '\r'; }  # Windows Python prints CRLF

if [[ "$action" == --tag ]]; then
  read -r vn vc ch < <(py scripts/release_meta.py current "$flavor")
  notes="release/notes/${flavor}-${vn}.md"
  tag="${flavor}-v${vn}"
  [[ -f "$notes" ]] || { echo "missing $notes - run: $0 $flavor <major|minor|patch> first" >&2; exit 1; }
  py scripts/release_meta.py check-notes "$notes"
  git rev-parse -q --verify "refs/tags/$tag" >/dev/null && { echo "tag $tag already exists" >&2; exit 1; }
  others="$(git status --porcelain -- . ':!release/versions.json' ":!$notes")"
  [[ -z "$others" ]] || { echo "commit or stash other changes first:" >&2; echo "$others" >&2; exit 1; }
  git add release/versions.json "$notes"
  git commit -q -m "release(${flavor}): v${vn} (${vc})" -m "Release channel ${ch}; notes in ${notes}."
  git tag -a "$tag" -m "${flavor} v${vn} (${vc}, ${ch})"
  echo "tagged $tag - publish with: git push origin HEAD $tag"
  exit 0
fi

case "$action" in major|minor|patch) ;; *) echo "bump must be major, minor or patch (or --tag)" >&2; exit 2;; esac
beta=0 mandatory=0 min=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --beta) beta=1 ;;
    --mandatory) mandatory=1 ;;
    --min-supported) min="${2:?--min-supported needs a versionCode}"; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
if [[ -n "$(git status --porcelain -- release/versions.json)" ]]; then
  echo "release/versions.json has uncommitted changes (a release already prepared?)" >&2; exit 1
fi

read -r vn vc ch < <(py scripts/release_meta.py bump "$flavor" "$action" "$beta" "$mandatory" "${min:-keep}")
notes="release/notes/${flavor}-${vn}.md"
mkdir -p release/notes
if [[ ! -f "$notes" ]]; then
  cat > "$notes" <<EOF
## ${flavor} v${vn} (${vc})

### New features
- …

### Improvements
- …

### Bug fixes
- …
EOF
fi
echo "prepared ${flavor} v${vn} (code ${vc}, ${ch}$([[ $mandatory == 1 ]] && echo ', mandatory'))"
echo "1. write the notes:  $notes   (one '- item' per line; leave '- …' for an empty section)"
echo "2. then:             $0 $flavor --tag"
