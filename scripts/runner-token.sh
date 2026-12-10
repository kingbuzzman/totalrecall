#!/bin/bash
# Saves the token that lets CI check whether the Mac runner is up, as the RUNNER_STATUS_TOKEN secret: opens GitHub's page
# for a new fine-grained token, filled in as far as GitHub allows, then takes the token pasted back, checks that it can
# list this repository's runners and no other's and saves it. The token lasts a day, so run it again on each day the runner is needed.
#
# Usage: scripts/runner-token.sh

set -eu

repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
owner=${repo%%/*}
expires=$(/bin/date -v+1d +%Y-%m-%d)
url="https://github.com/settings/personal-access-tokens/new?name=totalrecall%20runner%20%28exp%3A%20$expires%29&description=Lets%20CI%20see%20whether%20the%20Mac%20runner%20is%20online&target_name=$owner&expires_in=1&administration=read"

cat <<EOF
Opening GitHub to create the token. Check that it has:
  Repository access:  Only select repositories, then pick $repo and no other
  Token name:         totalrecall runner (exp: $expires)
  Expiration:         Custom, $expires
  Permissions:        Administration, Read-only (nothing else)
then click "Generate token" and copy it.

EOF
open "$url"

read -rsp "Paste the token: " token
echo
if [ -z "$token" ]; then
    echo "error: no token pasted" >&2
    exit 1
fi

if ! GH_TOKEN="$token" gh api "repos/$repo/actions/runners" --silent 2>/dev/null; then
    echo "error: that token cannot list the runners of $repo; give it Administration read access to it" >&2
    exit 1
fi

other=$(gh repo list "$owner" --limit 100 --json nameWithOwner --jq "[.[].nameWithOwner | select(. != \"$repo\")][0] // empty")
if [ -n "$other" ] && GH_TOKEN="$token" gh api "repos/$other/actions/runners" --silent 2>/dev/null; then
    echo "error: that token can also read $other; revoke it and make one for $repo alone" >&2
    exit 1
fi

printf '%s' "$token" | gh secret set RUNNER_STATUS_TOKEN --repo "$repo"
echo "Saved RUNNER_STATUS_TOKEN for $repo."
