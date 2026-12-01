"""Wait for this Helm revision's migration Job using its projected Pod token."""

import json
import os
from pathlib import Path
import ssl
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


credentials = Path("/var/run/llmwiki-migration")
namespace = os.environ["POD_NAMESPACE"]
job = os.environ["MIGRATION_JOB"]
url = f"https://kubernetes.default.svc/apis/batch/v1/namespaces/{namespace}/jobs/{job}"
tls = ssl.create_default_context(cafile=str(credentials / "ca.crt"))
while True:
    request = Request(url, headers={"Authorization": "Bearer " + (credentials / "token").read_text().strip()})
    try:
        with urlopen(request, context=tls, timeout=8) as response:
            conditions = json.load(response).get("status", {}).get("conditions", [])
    except HTTPError as exc:
        if exc.code != 404 and exc.code < 500:
            raise SystemExit(f"Cannot read the LLMWiki migration Job (HTTP {exc.code})") from None
    except (URLError, TimeoutError):
        pass
    else:
        for condition in conditions:
            if condition.get("status") == "True":
                if condition["type"] == "Complete":
                    print("PRD112 database migration completed")
                    raise SystemExit(0)
                if condition["type"] == "Failed":
                    raise SystemExit(f"Migration failed; inspect Job {job} in {namespace}")
    time.sleep(4)
