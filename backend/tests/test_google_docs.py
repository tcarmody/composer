"""
Send to Google Docs, against a fake Google (an httpx mock transport): sign-in with
PKCE and a one-time state, the Drive folder, creating and replacing Docs, and the
ways it fails.
"""

import base64
import hashlib
import json
from urllib.parse import parse_qs, urlparse

import httpx
import pytest

from backend.config import config
from backend.services import google_docs, secret_store


def _id_token(email: str) -> str:
    claims = base64.urlsafe_b64encode(json.dumps({"email": email}).encode()).decode().rstrip("=")
    return f"header.{claims}.signature"


class FakeGoogle:
    def __init__(self):
        self.files: dict[str, dict] = {}
        self.calls: list[tuple[str, str]] = []
        self.verifier_ok = None
        self.refresh_error = None
        self.drive_status = None
        self.revoked: list[str] = []
        self._n = 0

    def _new_id(self, prefix):
        self._n += 1
        return f"{prefix}{self._n}"

    def handler(self, request: httpx.Request) -> httpx.Response:
        url, method = request.url, request.method
        self.calls.append((method, url.path))
        if url.host == "oauth2.googleapis.com" and url.path == "/token":
            form = parse_qs(request.content.decode())
            if form["grant_type"] == ["authorization_code"]:
                self.verifier_ok = form["code_verifier"][0]
                return httpx.Response(200, json={
                    "access_token": "at", "refresh_token": "rt-1", "id_token": _id_token("tim@work.example"),
                })
            if self.refresh_error:
                return httpx.Response(400, json={"error": self.refresh_error})
            assert form["refresh_token"] == ["rt-1"]
            return httpx.Response(200, json={"access_token": "at"})
        if url.path == "/revoke":
            self.revoked.append(parse_qs(request.content.decode())["token"][0])
            return httpx.Response(200)
        assert request.headers["authorization"] == "Bearer at"
        if self.drive_status:
            return httpx.Response(self.drive_status, json={"error": {"message": "no"}})

        parts = url.path.rstrip("/").split("/")
        if method == "GET":
            f = self.files.get(parts[-1])
            return httpx.Response(200, json={"id": parts[-1], "trashed": f["trashed"]}) if f else httpx.Response(404)
        if method == "POST" and url.path == "/drive/v3/files":
            body = json.loads(request.content)
            fid = self._new_id("folder-")
            self.files[fid] = {**body, "trashed": False}
            return httpx.Response(200, json={"id": fid})
        if url.path.startswith("/upload/drive/v3/files"):
            assert url.params["uploadType"] == "multipart"
            raw = request.content.decode()
            meta = json.loads(raw.split("\r\n\r\n", 1)[1].split("\r\n", 1)[0])
            html = raw.split("Content-Type: text/html; charset=UTF-8\r\n\r\n", 1)[1]
            if method == "POST":
                fid = self._new_id("doc-")
                self.files[fid] = {**meta, "html": html, "trashed": False}
            else:
                fid = parts[-1]
                self.files[fid].update(name=meta["name"], html=html)
            return httpx.Response(200, json={"id": fid, "webViewLink": f"https://docs.google.com/document/d/{fid}/edit"})
        raise AssertionError(f"unexpected {method} {url}")


@pytest.fixture
def google(monkeypatch, db):
    fake = FakeGoogle()
    monkeypatch.setattr(config, "GOOGLE_OAUTH_CLIENT_ID", "cid.apps.googleusercontent.com")
    monkeypatch.setattr(config, "GOOGLE_OAUTH_CLIENT_SECRET", "csecret")
    monkeypatch.setattr(google_docs, "_client", lambda: httpx.AsyncClient(transport=httpx.MockTransport(fake.handler)))
    monkeypatch.setattr(google_docs, "_pending", {})
    return fake


def _sign_in(client) -> str:
    url = client.post("/google/sign-in").json()["url"]
    state = parse_qs(urlparse(url).query)["state"][0]
    page = client.get("/google/callback", params={"state": state, "code": "auth-code"})
    assert page.status_code == 200, page.text
    return url


def _draft(client, title="Issue 300", body="# Issue 300\n\nHello *world*.") -> str:
    return client.post("/drafts", json={"title": title, "body": body}).json()["id"]


def test_without_a_client_it_says_so(client):
    assert client.get("/google/status").json() == {"configured": False, "connected": False, "account": None}
    resp = client.post("/google/sign-in")
    assert resp.status_code == 503
    assert resp.json()["detail"]["code"] == "google_not_configured"
    resp = client.post(f"/drafts/{_draft(client)}/google-doc", json={})
    assert resp.json()["detail"]["code"] == "google_not_configured"


def test_sign_in_asks_for_drive_file_only_with_pkce(client, google):
    url = _sign_in(client)
    q = parse_qs(urlparse(url).query)
    assert q["scope"] == ["openid email https://www.googleapis.com/auth/drive.file"]
    assert q["redirect_uri"][0].startswith("http://127.0.0.1:") and q["redirect_uri"][0].endswith("/google/callback")
    challenge = base64.urlsafe_b64encode(hashlib.sha256(google.verifier_ok.encode()).digest()).rstrip(b"=").decode()
    assert q["code_challenge"] == [challenge] and q["code_challenge_method"] == ["S256"]
    assert client.get("/google/status").json() == {
        "configured": True, "connected": True, "account": "tim@work.example",
    }
    assert secret_store.get_internal("google_refresh_token") == "rt-1"
    # Never listed among the Settings keys
    assert "google_refresh_token" not in secret_store.status()


def test_a_callback_with_an_unknown_state_signs_nothing_in(client, google):
    page = client.get("/google/callback", params={"state": "made-up", "code": "x"})
    assert page.status_code == 400
    assert not client.get("/google/status").json()["connected"]


def test_a_state_works_once(client, google):
    url = client.post("/google/sign-in").json()["url"]
    state = parse_qs(urlparse(url).query)["state"][0]
    assert client.get("/google/callback", params={"state": state, "code": "c"}).status_code == 200
    assert client.get("/google/callback", params={"state": state, "code": "c"}).status_code == 400


def test_the_callback_needs_no_api_key_but_the_rest_do(client, google, monkeypatch):
    monkeypatch.setattr(config, "AUTH_API_KEY", "k")
    assert client.get("/google/status").status_code == 401
    assert client.post("/google/sign-in").status_code == 401
    url = client.post("/google/sign-in", headers={"X-API-Key": "k"}).json()["url"]
    state = parse_qs(urlparse(url).query)["state"][0]
    assert client.get("/google/callback", params={"state": state, "code": "c"}).status_code == 200


def test_sending_before_signing_in(client, google):
    resp = client.post(f"/drafts/{_draft(client)}/google-doc", json={})
    assert resp.status_code == 409
    assert resp.json()["detail"]["code"] == "google_sign_in_needed"


def test_send_makes_the_folder_and_a_doc_and_links_the_draft(client, google):
    _sign_in(client)
    draft_id = _draft(client)
    resp = client.post(f"/drafts/{draft_id}/google-doc", json={})
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["google_doc_id"] == "doc-2"
    assert body["google_doc_url"] == "https://docs.google.com/document/d/doc-2/edit"
    folder, doc = google.files["folder-1"], google.files["doc-2"]
    assert folder["name"] == "Composer drafts" and folder["mimeType"] == google_docs.FOLDER_MIME
    assert doc["mimeType"] == google_docs.DOC_MIME and doc["parents"] == ["folder-1"]
    assert doc["name"] == "Issue 300"
    assert "<h1>Issue 300</h1>" in doc["html"] and "<em>world</em>" in doc["html"]
    assert client.get(f"/drafts/{draft_id}").json()["google_doc_url"] == body["google_doc_url"]


def test_a_second_send_asks_then_replaces_the_same_doc(client, google):
    _sign_in(client)
    draft_id = _draft(client)
    first = client.post(f"/drafts/{draft_id}/google-doc", json={}).json()
    client.patch(f"/drafts/{draft_id}", json={"body": "Rewritten."})

    ask = client.post(f"/drafts/{draft_id}/google-doc", json={})
    assert ask.status_code == 409
    assert ask.json()["detail"] == {
        "code": "google_doc_exists",
        "message": "This draft is already in Google Docs. Replace that Doc's text?",
        "url": first["google_doc_url"],
    }
    again = client.post(f"/drafts/{draft_id}/google-doc", json={"replace": True}).json()
    assert again["google_doc_id"] == first["google_doc_id"]
    assert "Rewritten." in google.files[first["google_doc_id"]]["html"]
    assert len([f for f in google.files if f.startswith("doc-")]) == 1


def test_a_trashed_doc_is_replaced_by_a_new_one(client, google):
    _sign_in(client)
    draft_id = _draft(client)
    first = client.post(f"/drafts/{draft_id}/google-doc", json={}).json()
    google.files[first["google_doc_id"]]["trashed"] = True
    again = client.post(f"/drafts/{draft_id}/google-doc", json={"replace": True}).json()
    assert again["google_doc_id"] != first["google_doc_id"]


def test_the_folder_is_made_once_and_again_if_trashed(client, google):
    _sign_in(client)
    a = client.post(f"/drafts/{_draft(client, 'A')}/google-doc", json={}).json()
    b = client.post(f"/drafts/{_draft(client, 'B')}/google-doc", json={}).json()
    folders = [f for f in google.files if f.startswith("folder-")]
    assert folders == ["folder-1"]
    assert google.files[a["google_doc_id"]]["parents"] == google.files[b["google_doc_id"]]["parents"]
    google.files["folder-1"]["trashed"] = True
    client.post(f"/drafts/{_draft(client, 'C')}/google-doc", json={})
    assert len([f for f in google.files if f.startswith("folder-")]) == 2


def test_a_revoked_sign_in_asks_to_sign_in_again(client, google):
    _sign_in(client)
    google.refresh_error = "invalid_grant"
    resp = client.post(f"/drafts/{_draft(client)}/google-doc", json={})
    assert resp.status_code == 409
    assert resp.json()["detail"]["code"] == "google_sign_in_needed"
    assert not client.get("/google/status").json()["connected"]


def test_a_refused_request_mentions_the_admin(client, google):
    _sign_in(client)
    google.drive_status = 403
    resp = client.post(f"/drafts/{_draft(client)}/google-doc", json={})
    assert resp.status_code == 502
    assert resp.json()["detail"]["code"] == "google_forbidden"
    assert "admin" in resp.json()["detail"]["message"]


def test_sign_out_forgets_and_revokes(client, google):
    _sign_in(client)
    client.post(f"/drafts/{_draft(client)}/google-doc", json={})
    assert client.post("/google/sign-out").json()["connected"] is False
    assert google.revoked == ["rt-1"]
    assert secret_store.get_internal("google_folder_id") == ""


def test_markdown_becomes_html_drive_can_convert():
    html = google_docs.markdown_to_html(
        "## Section\n\n- one\n- **two**\n\n> quoted\n\n[link](https://x.example)\n\n"
        "| a | b |\n|---|---|\n| 1 | 2 |\n\n<script>alert(1)</script>"
    )
    for piece in ("<h2>Section</h2>", "<li><strong>two</strong></li>", "<blockquote>",
                  '<a href="https://x.example">link</a>', "<table>", '<meta charset="utf-8">'):
        assert piece in html
    assert "<script>" not in html


def test_an_older_database_gains_the_draft_columns(tmp_path):
    import sqlite3

    from backend.database import Database
    from backend.repositories import DraftsRepository

    path = tmp_path / "old.db"
    conn = sqlite3.connect(path)
    conn.execute(
        "CREATE TABLE drafts (id TEXT PRIMARY KEY, title TEXT, body TEXT NOT NULL DEFAULT '', "
        "status TEXT NOT NULL DEFAULT 'wip', created_at TEXT NOT NULL DEFAULT (datetime('now')), "
        "updated_at TEXT NOT NULL DEFAULT (datetime('now')))"
    )
    conn.execute("INSERT INTO drafts (id, title) VALUES ('d1', 'Old')")
    conn.commit()
    conn.close()
    draft = DraftsRepository(Database(path, track_sync=False)).get("d1")
    assert draft.title == "Old" and draft.google_doc_id is None


def test_each_line_is_a_paragraph_as_in_the_editor():
    # The Mac editor writes one line per paragraph, with no blank line between
    html = google_docs.markdown_to_html("First paragraph.\n**What’s new:** Second.\nThird.")
    assert html.count("<p>") == 3
    assert "<p><strong>What’s new:</strong> Second.</p>" in html


def test_pasted_bullets_become_a_list():
    # As a draft pasted from a web page stores them: tabs, a bullet, and empty bold around it
    body = (
        "Intro line.\n"
        "**\t•\t****Input/output:** Text and images in\n"
        "**\t•\t****Knowledge cutoff:** May 18, 2026\n"
        "\t•\tPlain pasted bullet\n"
        "After the list."
    )
    html = google_docs.markdown_to_html(body)
    assert "<ul>" in html and html.count("<li>") == 3
    assert "<li><strong>Input/output:</strong> Text and images in</li>" in html
    assert "<li>Plain pasted bullet</li>" in html
    assert "•" not in html and "**" not in html
    assert "<p>After the list.</p>" in html


def test_lists_quotes_tables_and_code_keep_their_lines_together():
    body = (
        "- one\n- two\n"
        "> quoted\n> still quoted\n"
        "| a | b |\n|---|---|\n| 1 | 2 |\n"
        "```\ncode line 1\ncode line 2\n```"
    )
    html = google_docs.markdown_to_html(body)
    assert html.count("<ul>") == 1 and html.count("<li>") == 2
    assert html.count("<blockquote>") == 1
    assert html.count("<table>") == 1 and "<td>2</td>" in html
    assert "code line 1\ncode line 2" in html


def _blocks(html: str) -> list[str]:
    body = html.split("<body>", 1)[1].split("</body>", 1)[0]
    return [b for b in body.split("\n") if b]


def test_a_blank_line_becomes_an_empty_paragraph():
    assert _blocks(google_docs.markdown_to_html("One.\n\nTwo.\nThree.")) == [
        "<p>One.</p>", google_docs.EMPTY_PARAGRAPH, "<p>Two.</p>", "<p>Three.</p>",
    ]


def test_each_blank_line_counts_and_the_ends_are_trimmed():
    assert _blocks(google_docs.markdown_to_html("\n\nOne.\n\n\nTwo.\n\n")) == [
        "<p>One.</p>", google_docs.EMPTY_PARAGRAPH, google_docs.EMPTY_PARAGRAPH, "<p>Two.</p>",
    ]


def test_blank_lines_around_a_list_and_inside_code():
    html = google_docs.markdown_to_html("Intro.\n\n- a\n- b\n\nAfter.\n\n```\nx\n\ny\n```")
    blocks = _blocks(html)
    assert blocks[:2] == ["<p>Intro.</p>", google_docs.EMPTY_PARAGRAPH]
    assert "<p>After.</p>" in blocks
    assert html.count(google_docs.EMPTY_PARAGRAPH) == 3
    assert "x\n\ny" in html            # a code block keeps its own blank line
