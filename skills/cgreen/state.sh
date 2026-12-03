#!/bin/bash

set -uo pipefail

INTERVAL=90

QUERY='
query($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $number) {
      url state isDraft mergeable headRefName baseRefName headRefOid
      reviewThreads(first: 100) {
        pageInfo { hasNextPage }
        nodes {
          id isResolved isOutdated path line
          comments(first: 1) { nodes { author { login __typename } body url } }
        }
      }
      comments(last: 30) { nodes { author { login __typename } body url } }
      reviews(last: 30) { nodes { author { login __typename } body url } }
    }
  }
}'

REPORT='
def flat(n): gsub("(?s)<!--.*?-->"; "") | gsub("\\s+"; " ") | ltrimstr(" ") | .[0:n];
def bot: .author.__typename == "Bot";
def latest_per_bot: map(select(bot) | .text = (.body | flat(600)) | select(.text != "")) | group_by(.author.login)[] | last | "  \(.author.login): \(.text)\n    \(.url)";
.data.repository.pullRequest
| ([.reviewThreads.nodes[] | select(.isResolved | not)]) as $open
| ([$open[] | select(.comments.nodes[0] | bot)]) as $bots
| ([$open[] | select(.comments.nodes[0] | bot | not)]) as $humans
| "\(.url) \(.state)\(if .isDraft then " draft" else "" end) head=\(.headRefOid[0:9]) \(.headRefName) -> \(.baseRefName) mergeable=\(.mergeable)",
  "bot threads unresolved: \($bots | length)\(if .reviewThreads.pageInfo.hasNextPage then " (first 100 threads only)" else "" end)",
  ($bots[] | "  \(.id) \(.path):\(.line // "?")\(if .isOutdated then " outdated" else "" end) by \(.comments.nodes[0].author.login)\n    \(.comments.nodes[0].body | flat(1500))\n    \(.comments.nodes[0].url)"),
  "human threads unresolved: \($humans | length)",
  ($humans[] | "  \(.comments.nodes[0].url)"),
  "bot comments, latest per bot:",
  (.comments.nodes | latest_per_bot),
  "bot reviews, latest per bot:",
  (.reviews.nodes | latest_per_bot)
'

CHECKS='
"checks: pass=\([.[] | select(.bucket == "pass")] | length) fail=\([.[] | select(.bucket == "fail" or .bucket == "cancel")] | length) pending=\([.[] | select(.bucket == "pending")] | length) skipped=\([.[] | select(.bucket == "skipping")] | length)",
(.[] | select(.bucket == "fail" or .bucket == "cancel") | "  \(.bucket) \(if (.workflow // "") != "" then .workflow + " / " else "" end)\(.name) \(.link)")
'

WATCH_PR='
.data.repository.pullRequest
| "\(.url) \(.state) head=\(.headRefOid[0:9]) conflict=\(.mergeable == "CONFLICTING") bot_threads=\([.reviewThreads.nodes[] | select((.isResolved | not) and .comments.nodes[0].author.__typename == "Bot")] | length)"
'

WATCH_CHECKS='
"failing=\([.[] | select(.bucket == "fail" or .bucket == "cancel") | .name] | unique | join(",")) pending=\([.[] | select(.bucket == "pending")] | length)"
'

parse() {
  local ref="$1" slug
  local url_re='github\.com/([^/]+)/([^/]+)/pull/([0-9]+)'
  local short_re='^([^/]+)/([^#]+)#([0-9]+)$'
  local number_re='^#?([0-9]+)$'

  if [[ "$ref" =~ $url_re ]] || [[ "$ref" =~ $short_re ]]; then
    echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
  elif [[ "$ref" =~ $number_re ]]; then
    slug="$(gh repo view --json nameWithOwner -q .nameWithOwner)" || return 1
    echo "${slug%/*} ${slug#*/} ${BASH_REMATCH[1]}"
  else
    echo "cannot parse PR reference: $ref" >&2
    return 1
  fi
}

pr_query() {
  gh api graphql -f query="$QUERY" -f owner="$1" -f repo="$2" -F number="$3" --jq "$4"
}

checks_query() {
  gh pr checks "$3" --repo "$1/$2" --json name,workflow,bucket,link --jq "$4" 2>/dev/null
}

report() {
  local parsed owner repo number checks
  parsed="$(parse "$1")" || return 1
  read -r owner repo number <<<"$parsed"

  pr_query "$owner" "$repo" "$number" "$REPORT" || return 1
  checks="$(checks_query "$owner" "$repo" "$number" "$CHECKS")"
  echo "${checks:-checks: none reported yet}"
  echo
}

snapshot() {
  local ref parsed owner repo number pr checks
  for ref in "$@"; do
    parsed="$(parse "$ref")" || return 1
    read -r owner repo number <<<"$parsed"
    pr="$(pr_query "$owner" "$repo" "$number" "$WATCH_PR")" || return 1
    checks="$(checks_query "$owner" "$repo" "$number" "$WATCH_CHECKS")"
    echo "$pr ${checks:-failing= pending=unknown}"
  done
}

settled() {
  local line
  while IFS= read -r line; do
    case "$line" in
      *" OPEN "*"pending=0") ;;
      *" OPEN "*) return 1 ;;
    esac
  done <<<"$1"
  return 0
}

watch() {
  local prev="" cur key
  while true; do
    if cur="$(snapshot "$@")"; then
      if settled "$cur"; then
        echo "$cur"
        echo "settled: no check pending on any open PR"
        exit 0
      fi
      key="$(echo "$cur" | sed -E 's/ pending=.*$//')"
      if [ -n "$prev" ] && [ "$key" != "$prev" ]; then
        echo "$cur"
      fi
      prev="$key"
    fi
    sleep "$INTERVAL"
  done
}

mode=report
if [ "${1:-}" = "--watch" ]; then
  mode=watch
  shift
fi

if [ $# -eq 0 ]; then
  echo "usage: state.sh [--watch] <pr url | owner/repo#number | number>..." >&2
  exit 2
fi

if [ "$mode" = watch ]; then
  watch "$@"
fi

status=0
for ref in "$@"; do
  report "$ref" || status=1
done
exit $status
