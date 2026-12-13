"""
The article fetcher refuses private addresses, including behind a redirect.

dpcommon's guard (0.2.0) checks every request the httpx client sends. Before, the URL passed in
was checked and redirects were followed blindly, so a public link redirecting to cloud metadata
(169.254.169.254) would have been fetched.
"""

import httpx
import pytest

from backend.services import fetcher
from dpcommon.fetch import ssrf


@pytest.fixture
def mock_web(monkeypatch):
    """Route the fetcher's httpx client through a mock: example.com redirects to metadata."""
    fetched = []

    def handler(request):
        fetched.append(str(request.url))
        if request.url.host == "example.com":
            return httpx.Response(302, headers={"Location": "http://169.254.169.254/latest/meta-data/"})
        return httpx.Response(200, text="<html><body>secret credentials</body></html>")

    real = httpx.AsyncClient

    def client(**kwargs):
        return real(transport=httpx.MockTransport(handler), **kwargs)

    monkeypatch.setattr(fetcher.httpx, "AsyncClient", client)
    monkeypatch.setattr(ssrf.socket, "getaddrinfo", lambda *a, **k: [(2, 1, 6, "", ("93.184.216.34", 80))])
    return fetched


async def test_a_redirect_to_a_private_address_is_refused(mock_web):
    with pytest.raises(fetcher.FetchError, match="Refused to follow"):
        await fetcher.fetch_article("http://example.com/story")
    assert mock_web == ["http://example.com/story"], "the private address must never be requested"


@pytest.mark.parametrize("url", ["http://localhost/", "http://[::ffff:127.0.0.1]/", "http://10.0.0.1/"])
async def test_a_private_url_is_refused_up_front(url, mock_web):
    with pytest.raises(fetcher.FetchError):
        await fetcher.fetch_article(url)
    assert mock_web == []
