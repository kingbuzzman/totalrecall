#!/bin/bash
# Saves the token that lets CI check whether the Mac runner is up, as the RUNNER_STATUS_TOKEN secret: opens GitHub's page
# for a new fine-grained token, filled in as far as GitHub allows, then takes the token pasted back, checks that it can
# list this repository's runners and no other's and saves it. The token lasts a day, so run it again on each day the runner is needed.
#
# First, though, it checks the token saved last, and stops there if it still works: a secret can't be read back, so the
# token is also kept here, readable by you alone (RUNNER_TOKEN_FILE), with when the secret was saved, which tells whether
# the secret is still that token; and the token must still list the runners, and last another hour at least.
#
# Usage: scripts/runner-token.sh

set -eu

repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
owner=${repo%%/*}
saved_copy="${RUNNER_TOKEN_FILE:-$HOME/Library/Caches/totalrecall/runner-status-token}"
# The least a token checked must still last.
margin=3600

# When the secret was last saved, as GitHub says: 2026-12-15T09:30:00Z, or nothing if there is none.
secret_saved_at() {
    gh secret list --repo "$repo" --json name,updatedAt \
        --jq '.[] | select(.name == "RUNNER_STATUS_TOKEN") | .updatedAt'
}

# Seconds since the epoch of a time as GitHub writes it: 2026-12-15T09:30:00Z, or 2026-12-15 09:30:00 UTC (or -0700).
epoch() {
    /bin/date -j -u -f %Y-%m-%dT%H:%M:%SZ "$1" +%s 2>/dev/null \
        || /bin/date -j -u -f "%Y-%m-%d %H:%M:%S %Z" "$1" +%s 2>/dev/null \
        || /bin/date -j -f "%Y-%m-%d %H:%M:%S %z" "$1" +%s 2>/dev/null
}

check() {
    if [ ! -r "$saved_copy" ]; then
        echo "RUNNER_STATUS_TOKEN: no copy of it here, to check it by" >&2
        return 1
    fi
    local saved_at token
    { read -r saved_at && read -r token; } <"$saved_copy" || true
    if [ -z "${saved_at:-}" ] || [ -z "${token:-}" ]; then
        echo "RUNNER_STATUS_TOKEN: the copy of it here is incomplete" >&2
        return 1
    fi
    local secret
    if ! secret=$(secret_saved_at); then
        echo "RUNNER_STATUS_TOKEN: can't read the secrets of $repo" >&2
        return 1
    fi
    if [ -z "$secret" ]; then
        echo "RUNNER_STATUS_TOKEN: $repo has no such secret" >&2
        return 1
    fi
    if [ "$secret" != "$saved_at" ]; then
        echo "RUNNER_STATUS_TOKEN: the secret was saved again elsewhere, at $secret, so its token is unknown" >&2
        return 1
    fi
    local response
    if ! response=$(GH_TOKEN="$token" gh api --include "repos/$repo/actions/runners" 2>/dev/null); then
        echo "RUNNER_STATUS_TOKEN: it can't list the runners of $repo: expired, revoked or lacking access" >&2
        return 1
    fi
    # When it expires, as GitHub says with each answer, or, if it does not, a day after it was saved, as it was made.
    local expires expiration
    expires=$(tr -d '\r' <<<"$response" | sed -n 's/^[Gg]ithub-[Aa]uthentication-[Tt]oken-[Ee]xpiration: *//p' | head -1)
    if [ -n "$expires" ]; then
        expiration=$(epoch "$expires") || {
            echo "RUNNER_STATUS_TOKEN: can't read when it expires: $expires" >&2
            return 1
        }
    else
        expiration=$(($(epoch "$saved_at") + 86400))
    fi
    if [ "$expiration" -lt $(($(/bin/date +%s) + margin)) ]; then
        echo "RUNNER_STATUS_TOKEN: it expires within the hour, if it has not already" >&2
        return 1
    fi
}

if check; then
    echo "RUNNER_STATUS_TOKEN still works."
    exit 0
fi
echo "Making a new one."
echo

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
saved_at=$(secret_saved_at)
mkdir -p "$(dirname "$saved_copy")"
(
    umask 077
    printf '%s\n%s\n' "$saved_at" "$token" >"$saved_copy.tmp"
)
mv "$saved_copy.tmp" "$saved_copy"
echo "Saved RUNNER_STATUS_TOKEN for $repo."

if ! check; then
    echo "error: the token just saved does not check out" >&2
    exit 1
fi
