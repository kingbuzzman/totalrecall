import importlib.machinery
import importlib.util
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "record-meetings"
loader = importlib.machinery.SourceFileLoader("record_meetings", str(SCRIPT))
record_meetings = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(record_meetings)


class FreePathsTests(unittest.TestCase):
    def test_starts_with_rec_and_transcript(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            self.assertEqual(
                record_meetings.free_paths(directory), (directory / "rec.mp3", directory / "transcript.txt")
            )

    def test_goes_past_a_partial_recording_a_crash_left(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            (directory / "rec.mp3.partial.caf").touch()
            self.assertEqual(
                record_meetings.free_paths(directory), (directory / "rec-2.mp3", directory / "transcript-2.txt")
            )


class RecordTests(unittest.TestCase):
    def test_reports_a_recorder_that_failed(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            totalrecall = tool(directory, "totalrecall", "echo 'totalrecall: cannot start' >&2; exit 1")
            transcribe = tool(directory, "transcribe", "cat > /dev/null")
            with self.assertRaises(record_meetings.RecordingFailed):
                record_meetings.record(str(totalrecall), [str(transcribe)], directory / "meeting", lambda: None)

    def test_does_not_take_a_recording_stopped_with_ctrl_c_for_one_that_failed(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            # Stopped before it started recording, or failing to save: it exits with an error all the same.
            totalrecall = tool(directory, "totalrecall", "sleep 1; echo 'totalrecall: could not save' >&2; exit 1")
            transcribe = tool(directory, "transcribe", "cat > /dev/null")

            def ctrl_c():
                raise KeyboardInterrupt

            quits = record_meetings.record(str(totalrecall), [str(transcribe)], directory / "meeting", ctrl_c)
            self.assertFalse(quits)

    def test_returns_once_both_tools_have_finished(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            totalrecall = tool(directory, "totalrecall", "exit 0")
            transcribe = tool(directory, "transcribe", "cat > /dev/null")
            quits = record_meetings.record(str(totalrecall), [str(transcribe)], directory / "meeting", lambda: None)
            self.assertFalse(quits)


def tool(directory, name, body):
    """A stand-in for one of the tools: a shell script running `body`."""
    path = directory / name
    path.write_text(f"#!/bin/sh\n{body}\n")
    path.chmod(0o755)
    return path


if __name__ == "__main__":
    unittest.main()
