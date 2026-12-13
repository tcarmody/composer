"""
SSRF guard for outbound fetches: the shared guard from dpcommon.

The guard itself lives in `dpcommon.fetch` (shared with DataPoints). Use both halves:
`validate_url(url)` before fetching, for a clear error up front, and `httpx_guard` as the
client's request hook, which re-checks every request, redirects included.
"""

from dpcommon.fetch import SSRFError, httpx_guard, validate_url

__all__ = ["SSRFError", "httpx_guard", "validate_url"]
