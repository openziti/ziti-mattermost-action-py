#!/usr/bin/env bash
# Checks the webhooks, routes, and skip inputs of zhook.py with --dry-run, so it needs no Ziti identity and posts
# nothing. The pull request cases use this repo's merged PRs #35 (no wide-attachments/ files) and #36 (only
# wide-attachments/ files), read through the GitHub API with gh.
#
# Usage: ./test-routing.sh
# Needs python with requirements.txt installed (PYTHON overrides python3), jq, and gh. CI passes GH_TOKEN.
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")" && pwd)
python=${PYTHON:-python3}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

export INPUT_ZITIID='{}' GITHUB_ACTION_REPOSITORY=openziti/ziti-mattermost-action-py INPUT_GITHUBTOKEN=${GH_TOKEN:-}
export INPUT_WEBHOOKS=$'code=http://code.test/hooks/1\nplugin=http://plugin.test/hooks/2'
export INPUT_ROUTES=$'plugin: pull_request:wide-attachments/** issues\ncode: pull_request.opened:!wide-attachments/** push issues.opened issue_comment'
unset INPUT_WEBHOOKURL INPUT_SKIP

# events built from real objects, so zhook.py can render each card before the dry run prints its URLs
for n in 35 36; do
  gh api "repos/openziti/ziti-mattermost-action-py/pulls/$n" \
    | jq '{action: "opened", number: .number, pull_request: ., repository: .base.repo, sender: .user}' >"pr$n.json"
done
jq '.action = "closed"' pr35.json >pr35-closed.json
jq '.action = "closed"' pr36.json >pr36-closed.json
"$python" -c 'import sys; sys.path.insert(0, sys.argv[1]); import zhook; print(zhook.generate_test_event("push"))' \
  "$repo_dir" >push.json
"$python" -c 'import sys; sys.path.insert(0, sys.argv[1]); import zhook; print(zhook.generate_test_event("issues"))' \
  "$repo_dir" >issue-opened.json
jq '.action = "closed"' issue-opened.json >issue-closed.json

# comment <file> <action> <login> <body>: an issue_comment on PR #35
comment() {
  jq --arg action "$2" --arg login "$3" --arg body "$4" '
    (.sender | .login = $login) as $sender
    | {action: $action, issue: {number: .number, title: .pull_request.title, html_url: .pull_request.html_url,
        user: .pull_request.user, pull_request: {url: .pull_request.url}},
       comment: {body: $body, html_url: .pull_request.html_url, user: $sender},
       repository: .repository, sender: $sender}' pr35.json >"$1"
}
comment person-created.json created someone "looks good"
comment person-edited.json edited someone "looks good, fixed a typo"
comment person-deleted.json deleted someone "looks good"
comment person-skip-me.json created someone "please skip-me"
comment bot-building.json created "netfoundry-preview[bot]" "| 🔨 Building |"
comment bot-ready.json edited "netfoundry-preview[bot]" "| ✅ Ready |"
comment bot-deleted.json deleted "netfoundry-preview[bot]" "| ✅ Ready |"
jq '.pull_request.url = "https://api.github.com.evil.example/x"' pr35.json >pr-forged.json

fails=0

# expect <label> <event-name> <event-file> <channels>: channels are the names zhook.py posts to, or "none"
expect() {
  local out got
  out=$(INPUT_EVENTJSON=$(cat "$3") GITHUB_EVENT_NAME=$2 "$python" "$repo_dir/zhook.py" --dry-run 2>&1) || true
  got=$(sed -n 's|^URL: http://\([a-z]*\)\.test/.*|\1|p' <<<"$out" | sort | tr '\n' ' ' | sed 's/ $//')
  # a crash prints no URLs either, so "none" also needs zhook.py to say why it did not post
  if [[ -z $got ]] && grep -q '^Not posting' <<<"$out"; then got=none; fi
  if [[ $got == "$4" ]]; then
    echo "ok   $1: $4"
  else
    echo "FAIL $1: got ${got:-a crash}, want $4"
    tail -3 <<<"$out" | sed 's/^/       /'
    fails=$((fails + 1))
  fi
}

# expect_error <label> <event-name> <event-file>: zhook.py must exit 1
expect_error() {
  if INPUT_EVENTJSON=$(cat "$3") GITHUB_EVENT_NAME=$2 "$python" "$repo_dir/zhook.py" --dry-run >/dev/null 2>&1; then
    echo "FAIL $1: exited 0, want 1"
    fails=$((fails + 1))
  else
    echo "ok   $1: exits 1"
  fi
}

expect "PR changing only wide-attachments/ opens" pull_request pr36.json plugin
expect "PR changing no wide-attachments/ opens" pull_request pr35.json code
expect "PR changing only wide-attachments/ closes" pull_request pr36-closed.json plugin
expect "PR changing no wide-attachments/ closes" pull_request pr35-closed.json none
expect "push" push push.json code
expect "issue opens" issues issue-opened.json "code plugin"
expect "issue closes" issues issue-closed.json plugin
expect "person comments" issue_comment person-created.json code
expect "person edits a comment" issue_comment person-edited.json code
expect "person deletes a comment" issue_comment person-deleted.json code
expect "preview bot posts Building" issue_comment bot-building.json none
expect "preview bot edits to Ready" issue_comment bot-ready.json code
expect "preview bot deletes its comment" issue_comment bot-deleted.json none

export INPUT_SKIP='issue_comment comment.body~skip-me'
expect "custom skip drops a matching comment" issue_comment person-skip-me.json none
expect "custom skip replaces the default" issue_comment bot-deleted.json code
export INPUT_SKIP=''
expect "empty skip posts the bot delete" issue_comment bot-deleted.json code
unset INPUT_SKIP

expect_error "pull_request.url outside the GitHub API" pull_request pr-forged.json
INPUT_ROUTES='ghost: push' expect_error "routes names a channel webhooks lacks" push push.json
INPUT_SKIP='push sender.login' expect_error "skip condition with no operator" push push.json

echo "$fails failed"
[[ $fails -eq 0 ]]
