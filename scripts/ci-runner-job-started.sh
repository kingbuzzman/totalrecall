#!/bin/bash
# The job-started hook of the runner scripts/ci-runner starts: run by GitHub's runner before any step of a job, it
# fails the job, before any of its code runs, unless RUNNER_OWNER both started it and re-ran it, if it was re-run (or
# real-mac.yml re-ran it for them), and, for a pull request, its branch is in RUNNER_REPOSITORY rather than a fork. A job
# can't get past it: the workflow, which a fork's pull request can change, sets neither the hook nor what it checks.
#
# Usage: set as ACTIONS_RUNNER_HOOK_JOB_STARTED, with RUNNER_OWNER and RUNNER_REPOSITORY, by scripts/ci-runner.

set -u

refuse() {
    echo "::error::This Mac runs only $RUNNER_OWNER's jobs of $RUNNER_REPOSITORY: $1"
    exit 1
}

actor="${GITHUB_ACTOR:-}"
triggering="${GITHUB_TRIGGERING_ACTOR:-$actor}"
event="${GITHUB_EVENT_NAME:-}"

[ "${GITHUB_REPOSITORY:-}" = "$RUNNER_REPOSITORY" ] || refuse "this job is of ${GITHUB_REPOSITORY:-no repository}"
[ "$actor" = "$RUNNER_OWNER" ] || refuse "this job was started by ${actor:-nobody}"
case "$triggering" in
    "$RUNNER_OWNER" | "github-actions[bot]") ;;
    *) refuse "this job was re-run by $triggering" ;;
esac
case "$event" in
    push | workflow_dispatch) ;;
    pull_request)
        head=$(jq -r '.pull_request.head.repo.full_name // empty' "${GITHUB_EVENT_PATH:-/dev/null}" 2>/dev/null)
        [ "$head" = "$RUNNER_REPOSITORY" ] || refuse "this pull request's branch is in ${head:-an unknown repository}"
        ;;
    *) refuse "this job is for a $event event" ;;
esac
echo "Running $actor's $event job on this Mac."
