#!/bin/bash
# Waits up to SECONDS (10) for the Mac runner scripts/ci-runner starts, and fails if it does not come up: a job for a
# runner nobody started would otherwise wait for it for a day. Says why as a GitHub annotation of LEVEL: error (the
# default) where the Mac is required, warning where the job goes elsewhere without it. GH_TOKEN is
# RUNNER_STATUS_TOKEN, which can list the repository's runners; REPOSITORY is owner/name.
#
# Usage: GH_TOKEN=... REPOSITORY=owner/name .github/scripts/wait-for-mac-runner.sh [SECONDS [LEVEL]]

set -u

seconds="${1:-10}"
level="${2:-error}"

if [ -z "${GH_TOKEN:-}" ]; then
    echo "::$level::No RUNNER_STATUS_TOKEN: run scripts/ci-runner on the Mac, then run this job again."
    exit 1
fi
for _ in $(seq "$seconds"); do
    if ! runners=$(gh api "repos/$REPOSITORY/actions/runners" \
        --jq '[.runners[] | select(.status == "online" and any(.labels[]; .name == "totalrecall-mac"))] | length'); then
        echo "::$level::RUNNER_STATUS_TOKEN no longer works, as once it expires: run scripts/ci-runner on the Mac."
        exit 1
    fi
    if [ "$runners" -gt 0 ]; then exit 0; fi
    sleep 1
done
echo "::$level::The Mac runner is not up after $seconds seconds: run scripts/ci-runner on the Mac."
exit 1
