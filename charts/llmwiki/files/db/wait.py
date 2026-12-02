"""Wait for this Helm revision's migration Job using its projected Pod token."""

import json
import os
from pathlib import Path
import signal
import ssl
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


def job_completed(namespace, job, deadline):
    credentials = Path("/var/run/llmwiki-migration")
    url = f"https://kubernetes.default.svc/apis/batch/v1/namespaces/{namespace}/jobs/{job}"
    tls = ssl.create_default_context(cafile=str(credentials / "ca.crt"))
    while (remaining := deadline - time.monotonic()) > 0:
        token = (credentials / "token").read_text().strip()
        request = Request(url, headers={"Authorization": "Bearer " + token})
        try:
            with urlopen(request, context=tls, timeout=min(8, remaining)) as response:
                conditions = json.load(response).get("status", {}).get("conditions", [])
        except HTTPError as exc:
            if exc.code != 404 and exc.code < 500:
                raise SystemExit(f"Cannot read migration Job {namespace}/{job} (HTTP {exc.code})") from None
        except (URLError, TimeoutError):
            pass
        else:
            for condition in conditions:
                if condition.get("status") == "True":
                    if condition["type"] == "Complete":
                        return True
                    if condition["type"] == "Failed":
                        raise SystemExit(f"Migration failed; inspect Job {namespace}/{job}")
        time.sleep(min(4, max(0, deadline - time.monotonic())))
    return False


def main():
    namespace = os.environ["POD_NAMESPACE"]
    job = os.environ["MIGRATION_JOB"]
    seconds = int(os.environ["MIGRATION_WAIT_TIMEOUT_SECONDS"])
    if seconds < 1:
        raise SystemExit("MIGRATION_WAIT_TIMEOUT_SECONDS must be positive")

    def timed_out(*_):
        raise SystemExit(f"Timed out after {seconds}s waiting for migration Job {namespace}/{job} to complete")

    deadline = time.monotonic() + seconds
    # A socket timeout alone cannot bound DNS resolution or an entire response body.
    previous_handler = signal.signal(signal.SIGALRM, timed_out)
    try:
        signal.setitimer(signal.ITIMER_REAL, seconds)
        if not job_completed(namespace, job, deadline):
            timed_out()
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, previous_handler)
    print("PRD112 database migration completed")


if __name__ == "__main__":
    main()
