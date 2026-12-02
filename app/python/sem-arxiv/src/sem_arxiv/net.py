"""Polite HTTP client for arXiv.

arXiv terms of use: at most one request every 3 seconds, one connection,
an identifying User-Agent. The pause is enforced per process; the daemon
runs one process at a time with the same spacing.
"""

import os
import time
import urllib.error
import urllib.request

from . import __version__
from .errors import InvalidInput, Transient

MIN_INTERVAL_SEC = 3.0
TIMEOUT_SEC = 60


def user_agent():
    contact = os.environ.get("SEM_ARXIV_CONTACT", "").strip()
    base = f"sem-assistant-arxiv/{__version__}"
    return f"{base} (mailto:{contact})" if contact else base


class Http:
    """GET with size limit, error classification and request spacing.

    CLOCK and SLEEP are injectable for tests.
    """

    def __init__(self, clock=time.monotonic, sleep=time.sleep, opener=None):
        self._clock = clock
        self._sleep = sleep
        self._open = opener or urllib.request.urlopen
        self._last = None

    def get(self, url, max_bytes):
        """Return the body of URL; raise InvalidInput or Transient on failure."""
        if self._last is not None:
            wait = MIN_INTERVAL_SEC - (self._clock() - self._last)
            if wait > 0:
                self._sleep(wait)
        self._last = self._clock()
        request = urllib.request.Request(url, headers={"User-Agent": user_agent()})
        try:
            with self._open(request, timeout=TIMEOUT_SEC) as resp:
                body = resp.read(max_bytes + 1)
        except urllib.error.HTTPError as err:
            if err.code in (404, 410):
                raise InvalidInput(f"not found: {url}") from err
            if err.code == 429 or err.code >= 500:
                raise Transient(f"HTTP {err.code}: {url}") from err
            raise InvalidInput(f"HTTP {err.code}: {url}") from err
        except (urllib.error.URLError, TimeoutError, OSError) as err:
            raise Transient(f"network error for {url}: {err}") from err
        if len(body) > max_bytes:
            raise InvalidInput(f"response larger than {max_bytes} bytes: {url}")
        return body
