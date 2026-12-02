"""Exercise the migration wait init container without a Kubernetes cluster."""

import importlib.util
import io
import json
import os
from pathlib import Path
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError, URLError


source = Path(__file__).resolve().parents[1] / "files/db/wait.py"
spec = importlib.util.spec_from_file_location("wait_for_migration", source)
wait = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wait)


def job_response(condition=None):
    conditions = [{"type": condition, "status": "True"}] if condition else []
    return io.BytesIO(json.dumps({"status": {"conditions": conditions}}).encode())


class MigrationWaitTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {
            "POD_NAMESPACE": "wiki",
            "MIGRATION_JOB": "wiki-db-7",
            "MIGRATION_WAIT_TIMEOUT_SECONDS": "9",
        }))
        self.enterContext(patch.object(wait.ssl, "create_default_context"))
        self.enterContext(patch.object(wait.Path, "read_text", return_value="test-token"))
        self.urlopen = self.enterContext(patch.object(wait, "urlopen"))

    def test_pending_job_can_complete(self):
        self.urlopen.side_effect = [job_response(), job_response("Complete")]
        with patch.object(wait.time, "sleep") as sleep:
            wait.main()
        sleep.assert_called_once_with(4)
        self.assertEqual(self.urlopen.call_count, 2)

    def test_failed_job_and_forbidden_access_fail_immediately(self):
        for result, message in [
            (job_response("Failed"), "Migration failed.*wiki/wiki-db-7"),
            (HTTPError("test", 403, "forbidden", {}, None), "wiki/wiki-db-7.*HTTP 403"),
        ]:
            with self.subTest(message=message), patch.object(wait.time, "sleep") as sleep:
                self.urlopen.side_effect = [result]
                with self.assertRaisesRegex(SystemExit, message):
                    wait.main()
                sleep.assert_not_called()

    def test_transient_failures_share_the_deadline_across_requests_and_sleeps(self):
        for error in [
            HTTPError("test", 404, "missing", {}, None),
            HTTPError("test", 503, "unavailable", {}, None),
            URLError("unavailable"),
            TimeoutError(),
        ]:
            with self.subTest(error=error), patch.object(wait, "time") as clock:
                now = 0
                request_timeouts = []

                def advance(seconds):
                    nonlocal now
                    now += seconds

                def request(*_, timeout, **kwargs):
                    request_timeouts.append(timeout)
                    self.assertLessEqual(len(request_timeouts), 2)
                    advance(2)
                    raise error

                clock.monotonic.side_effect = lambda: now
                clock.sleep.side_effect = advance
                self.urlopen.side_effect = request
                with self.assertRaisesRegex(SystemExit, "Timed out after 9s.*wiki/wiki-db-7"):
                    wait.main()
                self.assertEqual(request_timeouts, [8, 3])
                self.assertEqual([call.args[0] for call in clock.sleep.call_args_list], [4, 1])
                self.assertEqual(now, 9)

    def test_wall_clock_deadline_interrupts_a_stalled_response_body(self):
        self.urlopen.return_value = job_response("Complete")

        def stalled_read(_response):
            threading.Event().wait(3)
            self.fail("Response body read exceeded the one-second deadline")

        with patch.dict(os.environ, MIGRATION_WAIT_TIMEOUT_SECONDS="1"), patch.object(wait.json, "load", stalled_read):
            with self.assertRaisesRegex(SystemExit, "Timed out after 1s.*wiki/wiki-db-7"):
                wait.main()
