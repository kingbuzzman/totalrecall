import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "runner-token.sh"

# A stand-in for gh: the repository is me/app; its secret was saved at $SECRET_AT (none if empty, and gh fails if it is
# "fail"); the runners are listed only for $GOOD_TOKEN, with $EXPIRES, if set, as the token's expiration header.
FAKE_GH = r"""#!/bin/bash
case "$1 $2" in
    "repo view") echo me/app ;;
    "secret list")
        [ "$SECRET_AT" = fail ] && exit 1
        if [ -n "$SECRET_AT" ]; then echo "$SECRET_AT"; fi
        ;;
    "api --include")
        [ "$3" = repos/me/app/actions/runners ] && [ "$GH_TOKEN" = "$GOOD_TOKEN" ] || exit 1
        printf 'HTTP/2.0 200 OK\r\n'
        [ -n "$EXPIRES" ] && printf 'Github-Authentication-Token-Expiration: %s\r\n' "$EXPIRES"
        printf '\r\n{"total_count":0,"runners":[]}\n'
        ;;
    *) exit 1 ;;
esac
"""

# A stand-in for open, which notes the page it was asked to open instead of opening it.
FAKE_OPEN = """#!/bin/sh
echo "$1" >> "$OPENED"
"""

SAVED_AT = "2026-12-15T09:30:00Z"


def github_time(seconds_from_now):
    return time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(time.time() + seconds_from_now))


class StartupCheckTests(unittest.TestCase):
    """The token saved last is checked first: one that still works is kept, and otherwise a new one is asked for."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        (self.root / "bin").mkdir()
        gh = self.root / "bin" / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)
        opener = self.root / "bin" / "open"
        opener.write_text(FAKE_OPEN)
        opener.chmod(0o755)
        self.opened = self.root / "opened"
        self.copy = self.root / "runner-status-token"

    def tearDown(self):
        self.directory.cleanup()

    def run_script(self, saved=(SAVED_AT, "good"), secret_at=SAVED_AT, expires=None):
        if saved is not None:
            self.copy.write_text("".join(f"{line}\n" for line in saved))
        env = dict(
            os.environ,
            PATH=f"{self.root / 'bin'}:/usr/bin:/bin",
            RUNNER_TOKEN_FILE=str(self.copy),
            SECRET_AT=secret_at,
            GOOD_TOKEN="good",
            EXPIRES=expires if expires is not None else github_time(86400),
            OPENED=str(self.opened),
        )
        # Nothing to paste: asked for a new token, it ends there.
        return subprocess.run(
            [str(SCRIPT)], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30
        )

    def assertKept(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("still works", result.stdout)
        self.assertFalse(self.opened.exists(), "asked for a new token all the same")

    def assertAskedAnew(self, result, reason):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(reason, result.stderr)
        self.assertIn("Making a new one", result.stdout)
        self.assertIn("personal-access-tokens/new", self.opened.read_text())

    def test_keeps_a_token_that_works_and_lasts(self):
        result = self.run_script()
        self.assertKept(result)

    def test_asks_anew_without_a_copy_to_check(self):
        result = self.run_script(saved=None)
        self.assertAskedAnew(result, "no copy")

    def test_asks_anew_for_an_incomplete_copy(self):
        result = self.run_script(saved=(SAVED_AT,))
        self.assertAskedAnew(result, "incomplete")

    def test_asks_anew_without_the_secret(self):
        result = self.run_script(secret_at="")
        self.assertAskedAnew(result, "no such secret")

    def test_asks_anew_when_the_secrets_cannot_be_read(self):
        result = self.run_script(secret_at="fail")
        self.assertAskedAnew(result, "can't read the secrets")

    def test_asks_anew_for_a_secret_saved_again_elsewhere(self):
        result = self.run_script(secret_at="2026-12-15T10:00:00Z")
        self.assertAskedAnew(result, "saved again elsewhere")

    def test_asks_anew_for_a_token_github_turns_down(self):
        result = self.run_script(saved=(SAVED_AT, "revoked"))
        self.assertAskedAnew(result, "can't list the runners")

    def test_asks_anew_for_a_token_expiring_within_the_hour(self):
        result = self.run_script(expires=github_time(1800))
        self.assertAskedAnew(result, "expires within the hour")

    def test_reads_an_expiration_with_a_numeric_zone(self):
        later = time.strftime("%Y-%m-%d %H:%M:%S +0000", time.gmtime(time.time() + 86400))
        result = self.run_script(expires=later)
        self.assertKept(result)

    def test_without_an_expiration_takes_a_day_from_when_it_was_saved(self):
        long_ago = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 86400))
        result = self.run_script(saved=(long_ago, "good"), secret_at=long_ago, expires="")
        self.assertAskedAnew(result, "expires within the hour")

        recent = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 600))
        self.opened.unlink()
        result = self.run_script(saved=(recent, "good"), secret_at=recent, expires="")
        self.assertKept(result)


if __name__ == "__main__":
    unittest.main()
