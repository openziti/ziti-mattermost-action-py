# ziti-mattermost-action-py

GitHub Action that posts to a Mattermost webhook endpoint over OpenZiti

This GitHub workflow action uses [Ziti Python SDK](https://github.com/openziti/ziti-sdk-py) to post an event's payload information to a [Mattermost](https://mattermost.com/) instance over a `Ziti` connection. This allows the Mattermost server to remain private, i.e. not directly exposed to the internet.

## Usage

See [action.yml](action.yml) for descriptions of all available inputs.

```yml
name: ziti-mattermost-action-py
on:
  create:
  delete:
  issues:
  issue_comment:
  pull_request_review:
  pull_request_review_comment:
  pull_request:
  push:
  fork:
  release:
    types: [released]

jobs:
  ziti-webhook:
    runs-on: ubuntu-latest
    name: Ziti Mattermost Action - Py
    steps:
    - uses: openziti/ziti-mattermost-action-py@v1
      with:
        # Identity JSON containing key to access a Ziti network
        zitiId: ${{ secrets.ZITI_MATTERMOST_IDENTITY }}

        # URL to post the payload. Note that the `zitiId` must provide access to a service 
        # intercepting `my-mattermost-ziti-server`
        webhookUrl: http://{my-mattermost-ziti-server}/hook/{my-mattermost-webhook-id}}

        eventJson: ${{ toJson(github.event) }}
```

### Inputs

#### `zitiId`

The `zitiId` input is the JSON formatted string of an identity enrolled  in an OpenZiti Network.

The identity can be created by enrolling via the `ziti edge enroll path/to/jwt [flags]` command.  The `ziti` CLI executable can be obtained [here](https://github.com/openziti/ziti/releases/latest).

#### `webhookUrl`

This input value is a Mattermost "Incoming Webhook" URL available over an OpenZiti Network to the identity specified by `zitiId`. This URL should be configured in Mattermost to allow posting to any valid channel with any sender username. Each post uses the `sender.login` and avatar from the GitHub Action event.

A Mattermost incoming webhook is locked to one channel. To post an event to more than one channel, list one webhook
URL per line:

```yml
        webhookUrl: |
          ${{ secrets.ZHOOK_URL_DEV_NOTIFICATIONS }}
          ${{ secrets.ZHOOK_URL_GITHUB_SIG_CORE }}
```

The action posts to every URL. If it cannot reach Mattermost for any of them, the step fails after the last one.

When `webhookUrl` or `zitiId` is empty, the action posts nothing and the step passes. Runs from forks get no secrets,
so they end here.

#### `webhooks` and `routes`

`webhookUrl` sends every event to every URL. To send different events to different channels, name each channel's URL
in `webhooks`, one `channel=url` per line, and list the events each channel gets in `routes`:

```yml
      with:
        webhooks: |
          doc=${{ secrets.ZHOOK_URL_DOC_NOTIFICATIONS }}
          dev=${{ secrets.ZHOOK_URL_DEV_NOTIFICATIONS }}
        routes: |
          doc: issue_comment pull_request_review pull_request_review_comment issues pull_request:docusaurus/**
          dev: issues.opened release push fork watch pull_request.opened:!docusaurus/**
        githubToken: ${{ github.token }}
```

Each `routes` line is a channel name, a colon, and rules separated by spaces. An event goes to a channel when any of
its rules match. A rule is one of:

- `event`, such as `push`. Matches every event of that name.
- `event.action`, such as `issues.opened`. Matches only that action.
- `pull_request:glob` or `pull_request.action:glob`. Matches a PR that changes a file matching the glob.
- `pull_request:!glob`. Matches a PR that changes a file outside the glob, the way `paths-ignore` does.

A path rule lists the PR's changed files through the GitHub API, so pass `githubToken`. A channel with no `routes`
line gets every event. A `routes` line for a channel that `webhooks` does not name fails the step, and so does a path
on a rule for any event but `pull_request`.

`webhookUrl` and `webhooks` work together: every `webhookUrl` URL gets every event, and each `webhooks` channel gets
the events routed to it. An empty URL in `webhooks` posts nothing, so fork runs pass.

The workflow's own `on:` block still decides which events run the action. `routes` only picks channels for them.

### Events the action does not post

The action exits without posting for:

- a `pull_request_review` that is not an approval.
- an `issues` event other than `opened`, `closed` or `reopened`.
- a `push` that creates a branch and has no commits. The `create` event posts the new branch. A tag push still posts.
- a `push` that deletes a branch or tag. The `delete` event posts it.
- an event that matches a `skip` rule.

#### `skip`

Each `skip` line is a rule: an event, then conditions on fields of the event JSON. The action does not post an event
that matches every condition of any rule. The default skips the preview bots' comments until the preview is ready,
and their deletes when the PR closes:

```yml
        skip: |
          issue_comment.deleted sender.login=netfoundry-preview[bot]
          issue_comment sender.login=netfoundry-preview[bot] comment.body!~Ready
          issue_comment.deleted sender.login=vercel[bot]
          issue_comment sender.login=vercel[bot] comment.body!~Ready
```

- The event is `event` or `event.action`, the same as in `routes`.
- A field is a dotted path into the event JSON, such as `sender.login`, `comment.body`, or `pull_request.draft`. A
  missing field reads as empty text, and a JSON boolean reads as `true` or `false`.
- The operators are `=` (equals), `!=` (does not equal), `~` (contains), and `!~` (does not contain).
- A value cannot contain spaces.

A caller's `skip` replaces the default, so keep the default lines to keep that behavior. An empty `skip` posts
everything. To also stop Dependabot's PRs from posting, for example:

```yml
        skip: |
          issue_comment.deleted sender.login=netfoundry-preview[bot]
          issue_comment sender.login=netfoundry-preview[bot] comment.body!~Ready
          pull_request sender.login=dependabot[bot]
```

## Card width in Mattermost 12

Mattermost 12 caps message attachments at 700px wide, so these cards fill only part of a wide channel. A webhook
cannot change that. The [Wide Attachments plugin](wide-attachments/README.md) in this repo removes the cap and wraps
card text under the thumbnail. A Mattermost system admin installs it once per server.

## Testing

`./test-routing.sh` checks `webhooks`, `routes`, and `skip` with `--dry-run`, so it needs no Ziti identity and posts
nothing. It needs `requirements.txt` installed, `jq`, and `gh`. The Lint workflow runs it on every push and PR.

The Run Zhook workflow posts each event live to the `-mm-webhook-testing` channel, using the
`ZHOOK_URL_MM_WEBHOOK_TESTING` secret. It runs zhook four ways (directly, in Docker, as an action, and as an action with
`routes` and `skip`), so each event posts there four times. Only the `routes` run skips a comment containing `skip-me`,
so a skip-me comment posts three times, not four. GitHub runs `issue_comment` workflows from the default branch, so
comment events test the workflow on `main`, not the one on a PR branch.

Test `zhook.py` locally before deploying it as a GitHub Action using the built-in test mode:

### Basic Usage

```bash
# Quick test with default push event
INPUT_ZITIID="$(< /path/to/ziti-identity.json)" \
INPUT_WEBHOOKURL="http://webhook.mattermost.ziti/hooks/YOUR_ID" \
python3 zhook.py --test

# Test different event types
python3 zhook.py --test --event-type pull_request
python3 zhook.py --test --event-type issues
python3 zhook.py --test --event-type release

# Preview payload without sending (dry-run)
python3 zhook.py --test --event-type push --dry-run
```

### Available Options

**Event types:** `push`, `pull_request`, `issues`, `release`, `watch`, `fork`

**Flags:**

- `--test`: Enable test mode with generated event data
- `--event-type TYPE`: Specify which GitHub event to simulate (default: push)
- `--dry-run`: Preview the webhook payload without sending it

**Environment variables:**

- `INPUT_ZITIID`: Ziti identity JSON (required, or use `INPUT_ZITIJWT`)
- `INPUT_ZITIJWT`: Ziti enrollment JWT (alternative to `INPUT_ZITIID`)
- `INPUT_WEBHOOKURL`: Mattermost webhook URLs, one per line (uses default if neither it nor `INPUT_WEBHOOKS` is set in
  test mode)
- `INPUT_WEBHOOKS`, `INPUT_ROUTES`: named webhook URLs and the events each one gets (optional)
- `GITHUB_ACTION_REPOSITORY`: Override repository name (optional)
- `ZITI_LOG`: Ziti log level 0-6 (default: 3)

### Advanced: Manual Event JSON

For testing with custom event data, provide your own `INPUT_EVENTJSON`:

```bash
INPUT_ZITIID="$(< /path/to/ziti-identity.json)" \
INPUT_WEBHOOKURL="http://webhook.mattermost.ziti/hooks/YOUR_ID" \
INPUT_EVENTJSON='{"repository": {...}, "sender": {...}}' \
GITHUB_EVENT_NAME="push" \
python3 zhook.py
```

## Container Image

The Action's Docker image is built in-place by the calling GitHub Action runner and cached for subsequent runs.

This is configured in action.yml with `image: Dockerfile` and ensures the Dockerfile in the repository at the called Git ref is used to build the image and run the action.

This allows the Action to be tested with the exact same image that will be used in the GitHub Action.

## Releasing

To simplify consumption of this action in projects the following scheme is implemented:

- releases are tagged with semver tags: `vX.Y.Z` (e.g. `v1.0.0`)
- `vN` branches point to the latest `vN.x.x` tag (e.g. `v1` -> `v1.0.2`)

This allows automatic updates for minor action releases.

When a new release is ready:

- create a new release/tag (like `v1.0.2`)
- advance the corresponding release branch to the tag created in the previous step

