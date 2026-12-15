import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "test-timeouts"
# How many tests the script expects to run at once: as many as this Mac has cores.
WIDTH = os.cpu_count() or 1

# A stand-in for `swift test`: plays the steps of the scenario file it is given into the event stream, then exits with
# its status. It writes its process ID next to the scenario, to tell it was stopped. A "relayed" scenario is played as
# swift test runs its test bundles: each stream opened, up to its close, by a test process of its own, one after the
# other, into a file of its own, copied into the stream asked for only once that process has ended.
STAND_IN = """
import json, os, subprocess, sys, time
scenario_path = sys.argv[1]
scenario = json.load(open(scenario_path))
path = sys.argv[sys.argv.index("--event-stream-output-path") + 1]
if scenario.get("relayed") and "PID_FILE" not in os.environ:
    bundles = [[]]
    for step in scenario["steps"]:
        bundles[-1].append(step)
        if step == "close":
            bundles.append([])
    with open(path, "w") as stream:
        for index, steps in enumerate(bundle for bundle in bundles if bundle):
            own = os.path.join(os.path.dirname(scenario_path), f"event-stream-{index}-Probe.jsonl")
            bundle_path = f"{scenario_path}.{index}"
            json.dump({"steps": steps}, open(bundle_path, "w"))
            subprocess.run(
                [sys.executable, sys.argv[0], bundle_path, "--event-stream-output-path", own],
                env={**os.environ, "PID_FILE": scenario_path + ".pid"},
            )
            stream.write(open(own).read())
            stream.flush()
    sys.exit(scenario.get("exit", 0))
open(os.environ.get("PID_FILE", scenario_path + ".pid"), "w").write(str(os.getpid()))
stream = None
for step in scenario["steps"]:
    if step == "open":
        stream = open(path, "w")
    elif step == "close":
        stream.close()
    elif isinstance(step, (int, float)):
        time.sleep(step)
    else:
        stream.write(json.dumps(step) + "\\n")
        stream.flush()
sys.exit(scenario.get("exit", 0))
"""


class TestTimeoutsTests(unittest.TestCase):
    def test_returns_the_tests_exit_status(self):
        result = run_tests(["open", *started_run(test("Probe.quick()")), *ran("Probe.quick()")], exit=3)
        self.assertEqual(result.returncode, 3)

    def test_stops_a_test_running_past_its_limit(self):
        result = run_tests(["open", *started_run(test("Probe.hangs()")), started("Probe.hangs()"), 60])
        self.assertEqual(result.returncode, 1)
        self.assertIn("timed out: Probe.hangs() (Probe/Probe.swift:3)", result.stderr)
        self.assertIn("past its 1 s limit", result.stderr)
        self.assertFalse(is_running(result.stand_in))

    def test_gives_a_test_tagged_with_a_timeout_that_limit(self):
        result = run_tests(
            ["open", *started_run(test("Probe.slow()", tags=[".timeout4s"])), started("Probe.slow()"), 2,
             ended("Probe.slow()")]
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_gives_a_test_with_several_timeout_tags_the_longest(self):
        result = run_tests(
            ["open", *started_run(test("Probe.slow()", tags=[".timeout4s", ".timeout2s"])), started("Probe.slow()"),
             3, ended("Probe.slow()")]
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_times_each_case_of_a_parameterized_test(self):
        test_id = "Probe.cases(n:)"
        result = run_tests(
            ["open", *started_run(test(test_id, parameterized=True)), started(test_id),
             started(test_id, case="1"), ended(test_id, case="1"), started(test_id, case="2"), 60]
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("timed out: Probe.cases(n:) [2]", result.stderr)

    def test_counts_no_time_while_more_tests_are_running_than_run_at_once(self):
        busy = [f"Probe.busy{n}()" for n in range(WIDTH)]
        result = run_tests(
            ["open", *started_run(*[test(name, tags=[".timeout10s"]) for name in busy], test("Probe.queued()")),
             *[started(name) for name in busy], started("Probe.queued()"), 2,
             *[ended(name) for name in busy], ended("Probe.queued()")]
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_counts_a_tests_time_from_when_no_more_are_running_than_run_at_once(self):
        busy = [f"Probe.busy{n}()" for n in range(WIDTH)]
        result = run_tests(
            ["open", *started_run(*[test(name, tags=[".timeout10s"]) for name in busy], test("Probe.hangs()")),
             *[started(name) for name in busy], started("Probe.hangs()"), 2, *[ended(name) for name in busy], 60]
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("timed out: Probe.hangs()", result.stderr)
        self.assertFalse(is_running(result.stand_in))

    def test_runs_no_more_tests_at_once_than_width_says(self):
        result = run_tests(
            ["open", *started_run(test("Probe.busy()", tags=[".timeout10s"]), test("Probe.queued()")),
             started("Probe.busy()"), started("Probe.queued()"), 2, ended("Probe.busy()"), ended("Probe.queued()")],
            width=1,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_stops_the_tests_when_none_starts_or_ends_while_more_are_running_than_run_at_once(self):
        stuck = [f"Probe.stuck{n}()" for n in range(WIDTH + 1)]
        result = run_tests(
            ["open", *started_run(*[test(name) for name in stuck]), *[started(name) for name in stuck], 60]
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("stuck: no test started or ended", result.stderr)
        self.assertFalse(is_running(result.stand_in))

    def test_follows_one_test_process_after_another(self):
        result = run_tests(
            ["open", *started_run(test("First.quick()")), *ran("First.quick()"), "close",
             "open", *started_run(test("Second.hangs()")), started("Second.hangs()"), 60]
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("timed out: Second.hangs()", result.stderr)

    def test_stops_a_test_running_past_its_limit_in_a_test_process_of_swift_tests(self):
        result = run_tests(["open", *started_run(test("Probe.hangs()")), started("Probe.hangs()"), 60], relayed=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("timed out: Probe.hangs()", result.stderr)
        self.assertFalse(is_running(result.stand_in))

    def test_reads_what_swift_test_copies_from_a_test_process_once(self):
        result = run_tests(
            ["open", *started_run(test("Probe.quick()")), *ran("Probe.quick()"), 2, "close"], exit=3, relayed=True
        )
        self.assertEqual(result.returncode, 3, result.stderr)

    def test_numbers_each_test_as_it_ends(self):
        result = run_tests(
            ["open", *started_run(test("Probe.first()"), test("Probe.second()")), *ran("Probe.first()"),
             started("Probe.second()"), issue("Probe.second()"), ended("Probe.second()")]
        )
        lines = result.stdout.splitlines()
        self.assertRegex(lines[0], r"^\[1\] ✔ Probe\.first\(\) \(\d+\.\d s\)$")
        self.assertRegex(lines[1], r"^\[2\] ✘ Probe\.second\(\)")

    def test_counts_a_known_issue_as_passing(self):
        result = run_tests(
            ["open", *started_run(test("Probe.known()")), started("Probe.known()"), issue("Probe.known()", known=True),
             ended("Probe.known()")]
        )
        self.assertIn("[1] ✔ Probe.known()", result.stdout)

    def test_numbers_a_parameterized_test_once(self):
        test_id = "Probe.cases(n:)"
        result = run_tests(
            ["open", *started_run(test(test_id, parameterized=True)), started(test_id), started(test_id, case="1"),
             ended(test_id, case="1"), started(test_id, case="2"), ended(test_id, case="2"), ended(test_id)]
        )
        self.assertEqual(result.stdout.splitlines(), [result.stdout.splitlines()[0]])
        self.assertIn("[1] ✔ Probe.cases(n:)", result.stdout)

    def test_numbers_each_test_of_a_skipped_suite(self):
        suite = {"version": 0, "kind": "test", "payload": {"kind": "suite", "id": "Probe.Suite", "name": "Suite"}}
        skipped = event("testSkipped")
        skipped["payload"]["testID"] = "Probe.Suite"
        result = run_tests(
            ["open", *started_run(suite, test("Probe.Suite/one()"), test("Probe.Suite/two()")), skipped],
        )
        self.assertIn("[1] ↷ Probe.Suite/one() skipped", result.stdout)
        self.assertIn("[2] ↷ Probe.Suite/two() skipped", result.stdout)

    def test_numbers_the_tests_of_a_short_lived_test_process_after_a_followed_one(self):
        result = run_tests(
            ["open", *started_run(test("First.slow()", tags=[".timeout4s"])), started("First.slow()"), 2,
             ended("First.slow()"), "close", "open", *started_run(test("Second.quick()")), *ran("Second.quick()")],
            relayed=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[1] ✔ First.slow()", result.stdout)
        self.assertIn("[2] ✔ Second.quick()", result.stdout)
        self.assertNotIn("[3]", result.stdout)

    def test_counts_the_tests_swift_test_list_has_that_the_filters_pick(self):
        listed = "A.Suite/one()\nA.Suite/two()\nA.Other/three()\nB.Suite/four()\n"
        commands = []

        def list_tests(command, **_):
            commands.append(command)
            return subprocess.CompletedProcess(command, 0, stdout=listed)

        with unittest.mock.patch("subprocess.run", list_tests):
            script = load_script()
            self.assertEqual(script.count_tests(["swift", "test", "--skip-build", "--filter", "A\\.Suite"]), 2)
            self.assertEqual(script.count_tests(["swift", "test", "--filter", "Suite", "--skip", "two"]), 2)
            self.assertEqual(script.count_tests(["swift", "test"]), 4)
            self.assertIsNone(script.count_tests([sys.executable, "stand-in.py"]))
        self.assertEqual(commands[0], ["swift", "test", "list", "--skip-build"])

    def test_fails_when_no_test_run_shows_up_in_the_stream(self):
        result = run_tests([])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no test run showed up", result.stderr)

    def test_fails_on_another_version_of_the_stream(self):
        record = test("Probe.quick()")
        record["version"] = 1
        result = run_tests(["open", event("runStarted"), record, 60])
        self.assertEqual(result.returncode, 1)
        self.assertIn("the event stream is version 1", result.stderr)
        self.assertFalse(is_running(result.stand_in))

    def test_fails_on_a_timeout_tag_it_cannot_read(self):
        result = run_tests(["open", *started_run(test("Probe.quick()", tags=[".timeout1m"])), 60])
        self.assertEqual(result.returncode, 1)
        self.assertIn("is tagged .timeout1m, which isn't a timeout", result.stderr)


def run_tests(steps, exit=0, relayed=False, width=None):
    """Runs the script on the stand-in playing `steps`, with a limit of 1 s a test, and `width` tests at once if given;
    the result has the process ID of the one playing them."""
    with tempfile.TemporaryDirectory() as directory:
        directory = Path(directory)
        stand_in = directory / "swift-test.py"
        stand_in.write_text(STAND_IN)
        scenario = directory / "scenario.json"
        scenario.write_text(json.dumps({"steps": steps, "exit": exit, "relayed": relayed}))
        result = subprocess.run(
            [str(SCRIPT), "--seconds", "1", *(["--width", str(width)] if width else []), sys.executable,
             str(stand_in), str(scenario)],
            capture_output=True,
            text=True,
            timeout=60,
            env={**os.environ, "GITHUB_ACTIONS": ""},
        )
        pid_file = Path(f"{scenario}.pid")
        result.stand_in = int(pid_file.read_text()) if pid_file.exists() else None
        return result


def is_running(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def test(test_id, tags=(), parameterized=False):
    payload = {
        "kind": "function",
        "id": f"{test_id}/Probe.swift:3:2",
        "name": test_id.split(".")[-1],
        "isParameterized": parameterized,
        "sourceLocation": {"fileID": "Probe/Probe.swift", "line": 3, "column": 2},
    }
    if tags:
        payload["_tags"] = list(tags)
    return {"version": 0, "kind": "test", "payload": payload}


def event(kind, test_id=None, case=None):
    payload = {"kind": kind, "instant": {"absolute": time.monotonic(), "since1970": time.time()}, "messages": []}
    if test_id is not None:
        payload["testID"] = f"{test_id}/Probe.swift:3:2"
    if case is not None:
        payload["_testCase"] = {"id": f"case {case}", "displayName": case}
    return {"version": 0, "kind": "event", "payload": payload}


def issue(test_id, known=False):
    record = event("issueRecorded", test_id)
    record["payload"]["issue"] = {"isKnown": known}
    return record


def load_script():
    loader = importlib.machinery.SourceFileLoader("test_timeouts", str(SCRIPT))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


def started_run(*records):
    return [*records, event("runStarted")]


def started(test_id, case=None):
    return event("testCaseStarted" if case else "testStarted", test_id, case)


def ended(test_id, case=None):
    return event("testCaseEnded" if case else "testEnded", test_id, case)


def ran(test_id):
    return [started(test_id), ended(test_id)]


if __name__ == "__main__":
    unittest.main()
