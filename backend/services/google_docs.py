"""
Send to Google Docs: Google sign-in and creating or updating a Doc from a draft.

Sign-in is Google's desktop flow: the Mac app opens Google's consent page, which
redirects back to this backend on 127.0.0.1 (`/google/callback`) with a code that is
exchanged, with PKCE, for a refresh token. The token, the account's email, and the
Drive folder's id are kept in the secret store (data/secrets.json, mode 0600).

The only Drive permission asked for is `drive.file`, which reaches just the files and
folders Composer creates: a "Composer drafts" folder, made on the first send, and the
Docs in it. Drafts are rendered from Markdown to HTML and uploaded with the Google Docs
type, so Drive converts them (headings, lists, links, emphasis, quotes, tables).

Needs GOOGLE_OAUTH_CLIENT_ID and GOOGLE_OAUTH_CLIENT_SECRET: a "Desktop app" OAuth
client in a Google Cloud project with the Drive API turned on.
"""

from __future__ import annotations

import base64
import hashlib
import json
import logging
import re
import secrets
import time
from dataclasses import dataclass
from urllib.parse import urlencode

import httpx
from markdown_it import MarkdownIt

from ..config import config
from . import secret_store

logger = logging.getLogger(__name__)

AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL = "https://oauth2.googleapis.com/token"
REVOKE_URL = "https://oauth2.googleapis.com/revoke"
DRIVE_FILES = "https://www.googleapis.com/drive/v3/files"
DRIVE_UPLOAD = "https://www.googleapis.com/upload/drive/v3/files"

SCOPES = "openid email https://www.googleapis.com/auth/drive.file"
FOLDER_NAME = "Composer drafts"
DOC_MIME = "application/vnd.google-apps.document"
FOLDER_MIME = "application/vnd.google-apps.folder"

# How long a started sign-in waits for Google's redirect
_SIGN_IN_TTL_SECONDS = 600


class GoogleError(Exception):
    """A failure to report to the client. `code` lets the app react (sign in again)."""

    def __init__(self, message: str, *, code: str = "google_error", status: int = 502):
        super().__init__(message)
        self.code = code
        self.status = status


def _client() -> httpx.AsyncClient:
    # Tests swap this for one with a mock transport
    return httpx.AsyncClient(timeout=30.0)


# -- sign-in ---------------------------------------------------------------------------


@dataclass
class _Pending:
    verifier: str
    redirect_uri: str
    expires: float


_pending: dict[str, _Pending] = {}


def is_configured() -> bool:
    return bool(config.GOOGLE_OAUTH_CLIENT_ID and config.GOOGLE_OAUTH_CLIENT_SECRET)


def _require_configured() -> None:
    if not is_configured():
        raise GoogleError(
            "Google sign-in isn't set up on this Composer: add GOOGLE_OAUTH_CLIENT_ID and "
            "GOOGLE_OAUTH_CLIENT_SECRET to its .env.",
            code="google_not_configured",
            status=503,
        )


def status() -> dict:
    return {
        "configured": is_configured(),
        "connected": bool(secret_store.get_internal("google_refresh_token")),
        "account": secret_store.get_internal("google_account") or None,
    }


def start_sign_in(redirect_uri: str) -> str:
    """The consent page URL to open in the browser."""
    _require_configured()
    now = time.monotonic()
    for key in [k for k, p in _pending.items() if p.expires < now]:
        _pending.pop(key, None)

    state = secrets.token_urlsafe(24)
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    _pending[state] = _Pending(verifier, redirect_uri, now + _SIGN_IN_TTL_SECONDS)
    return AUTH_URL + "?" + urlencode({
        "client_id": config.GOOGLE_OAUTH_CLIENT_ID,
        "redirect_uri": redirect_uri,
        "response_type": "code",
        "scope": SCOPES,
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
        # A refresh token every time, so signing in again replaces a revoked one
        "access_type": "offline",
        "prompt": "consent",
    })


def _email_from_id_token(id_token: str | None) -> str | None:
    """The id token comes straight from Google's token endpoint over TLS, so its claims
    are read without verifying the signature; it's used only to show the account."""
    if not id_token:
        return None
    try:
        payload = id_token.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        return json.loads(base64.urlsafe_b64decode(payload)).get("email")
    except (IndexError, ValueError):
        return None


async def finish_sign_in(state: str, code: str) -> str | None:
    """Exchange the redirect's code for tokens and keep the refresh token. Returns the
    account's email."""
    _require_configured()
    pending = _pending.pop(state, None)
    if pending is None or pending.expires < time.monotonic():
        raise GoogleError("This sign-in has expired. Start it again from Composer.",
                          code="google_sign_in_expired", status=400)
    async with _client() as client:
        resp = await client.post(TOKEN_URL, data={
            "client_id": config.GOOGLE_OAUTH_CLIENT_ID,
            "client_secret": config.GOOGLE_OAUTH_CLIENT_SECRET,
            "code": code,
            "code_verifier": pending.verifier,
            "grant_type": "authorization_code",
            "redirect_uri": pending.redirect_uri,
        })
    if resp.status_code != 200:
        logger.warning("Google token exchange failed: %s %s", resp.status_code, resp.text[:200])
        raise GoogleError("Google didn't accept the sign-in. Try again.", code="google_sign_in_failed")
    tokens = resp.json()
    refresh = tokens.get("refresh_token")
    if not refresh:
        raise GoogleError("Google didn't return a refresh token. Try again.", code="google_sign_in_failed")
    account = _email_from_id_token(tokens.get("id_token"))
    secret_store.set_internal("google_refresh_token", refresh)
    secret_store.set_internal("google_account", account or "")
    # A different account can't see the old account's folder
    secret_store.set_internal("google_folder_id", "")
    return account


async def sign_out() -> None:
    token = secret_store.get_internal("google_refresh_token")
    for name in ("google_refresh_token", "google_account", "google_folder_id"):
        secret_store.set_internal(name, "")
    if token:
        try:
            async with _client() as client:
                await client.post(REVOKE_URL, data={"token": token})
        except httpx.HTTPError as exc:
            # Forgotten here either way; revoking is a courtesy
            logger.warning("Revoking the Google token failed: %s", exc)


async def _access_token(client: httpx.AsyncClient) -> str:
    _require_configured()
    refresh = secret_store.get_internal("google_refresh_token")
    if not refresh:
        raise GoogleError("Sign in to Google first.", code="google_sign_in_needed", status=409)
    resp = await client.post(TOKEN_URL, data={
        "client_id": config.GOOGLE_OAUTH_CLIENT_ID,
        "client_secret": config.GOOGLE_OAUTH_CLIENT_SECRET,
        "refresh_token": refresh,
        "grant_type": "refresh_token",
    })
    if resp.status_code == 400 and resp.json().get("error") == "invalid_grant":
        # Revoked, expired, or the account's password changed
        secret_store.set_internal("google_refresh_token", "")
        raise GoogleError("Google signed Composer out. Sign in again.",
                          code="google_sign_in_needed", status=409)
    if resp.status_code != 200:
        logger.warning("Google token refresh failed: %s %s", resp.status_code, resp.text[:200])
        raise GoogleError("Couldn't reach Google. Try again.")
    return resp.json()["access_token"]


# -- Docs ------------------------------------------------------------------------------


_md = MarkdownIt("commonmark", {"html": False}).enable(["table", "strikethrough"])

# A bullet pasted from a web page or another doc: tabs around a bullet character, often
# wrapped in an empty bold pair ("**\t•\t****Label:**"). Read as a Markdown list item.
_PASTED_BULLET = re.compile(r"^[ \t]*(?:\*\*)?[ \t]*[•◦▪‣●][ \t]*(?:\*\*)?[ \t]*")
_LIST_ITEM = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s")
_FENCE = re.compile(r"^\s*(```|~~~)")

# A blank line in the draft is an empty paragraph in the Doc, as in the editor. Markdown
# has no empty paragraph, so a marker stands in for one and is swapped after rendering.
_EMPTY_MARKER = "composer-empty-paragraph-7f3a1c"
EMPTY_PARAGRAPH = "<p><br></p>"


def _line_kind(line: str, previous: str | None) -> str:
    if _LIST_ITEM.match(line) or (previous == "list" and line[:1] in (" ", "\t")):
        return "list"
    if line.lstrip().startswith(">"):
        return "quote"
    if line.lstrip().startswith("|"):
        return "table"
    return "text"


def _as_editor_reads_it(body: str) -> str:
    """Composer's editor writes a paragraph per line with no blank line between, and its
    export treats every line as a block. Standard Markdown would join those lines into one
    paragraph, so put a blank line between them, keeping a list's, a quote's, or a table's
    lines (and code blocks) together. A blank line the writer left becomes an empty
    paragraph, so the Doc spaces paragraphs as the draft does. Pasted bullets become list
    items."""
    out: list[str] = []
    in_fence = False
    previous: str | None = None    # the kind of the last non-blank line, None after a blank
    started = False                # blank lines before the first text are dropped
    blanks = 0                     # blank lines waiting: kept only if text follows

    def flush_blanks() -> None:
        nonlocal blanks
        for _ in range(blanks):
            out.extend(["", _EMPTY_MARKER, ""])
        blanks = 0

    for raw in (body or "").split("\n"):
        if _FENCE.match(raw) and not in_fence:
            flush_blanks()
            started = True
        if _FENCE.match(raw):
            if not in_fence and previous is not None:
                out.append("")
            in_fence = not in_fence
            out.append(raw)
            previous = None if not in_fence else "code"
            if not in_fence:
                out.append("")
            continue
        if in_fence:
            out.append(raw)
            continue
        if not raw.strip():
            if started:
                blanks += 1
            previous = None
            continue
        flush_blanks()
        started = True
        line = _PASTED_BULLET.sub("- ", raw, count=1)
        kind = _line_kind(line, previous)
        if previous is not None and not (kind == previous and kind != "text"):
            out.append("")
        out.append(line)
        previous = kind
    return "\n".join(out)


def markdown_to_html(body: str) -> str:
    """The draft as an HTML page for Drive to convert, read the way Composer's editor reads
    it. Raw HTML in the draft is shown as text, not passed through."""
    return (
        '<!DOCTYPE html><html><head><meta charset="utf-8"></head><body>'
        + _md.render(_as_editor_reads_it(body)).replace(f"<p>{_EMPTY_MARKER}</p>", EMPTY_PARAGRAPH)
        + "</body></html>"
    )


def _multipart(metadata: dict, html: str) -> tuple[bytes, str]:
    boundary = "composer-" + secrets.token_hex(12)
    body = (
        f"--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n"
        f"{json.dumps(metadata)}\r\n"
        f"--{boundary}\r\nContent-Type: text/html; charset=UTF-8\r\n\r\n"
        f"{html}\r\n--{boundary}--\r\n"
    ).encode("utf-8")
    return body, f"multipart/related; boundary={boundary}"


async def _usable(client: httpx.AsyncClient, headers: dict, file_id: str) -> bool:
    """Whether Composer can still write to this file: it exists and isn't in the trash."""
    resp = await client.get(f"{DRIVE_FILES}/{file_id}", params={"fields": "id,trashed"}, headers=headers)
    if resp.status_code == 404:
        return False
    _raise_for_drive(resp)
    return not resp.json().get("trashed", False)


def _raise_for_drive(resp: httpx.Response) -> None:
    if resp.status_code < 400:
        return
    logger.warning("Drive returned %s: %s", resp.status_code, resp.text[:300])
    if resp.status_code in (401, 403):
        raise GoogleError(
            "Google refused the request. If this is a work account, its admin may need to "
            "allow Composer; otherwise sign in again.",
            code="google_forbidden",
        )
    raise GoogleError(f"Google Drive returned {resp.status_code}. Try again.")


async def _folder_id(client: httpx.AsyncClient, headers: dict) -> str:
    folder = secret_store.get_internal("google_folder_id")
    if folder and await _usable(client, headers, folder):
        return folder
    resp = await client.post(
        DRIVE_FILES, params={"fields": "id"}, headers=headers,
        json={"name": FOLDER_NAME, "mimeType": FOLDER_MIME},
    )
    _raise_for_drive(resp)
    folder = resp.json()["id"]
    secret_store.set_internal("google_folder_id", folder)
    return folder


@dataclass
class SentDoc:
    doc_id: str
    url: str
    created: bool


async def send_draft(*, title: str, body: str, existing_doc_id: str | None) -> SentDoc:
    """Create a Doc from the draft, or replace the text of the Doc it was sent to before.
    A previous Doc that was deleted or trashed is replaced by a new one."""
    html = markdown_to_html(body)
    async with _client() as client:
        headers = {"Authorization": f"Bearer {await _access_token(client)}"}
        fields = {"fields": "id,webViewLink", "uploadType": "multipart"}

        if existing_doc_id and await _usable(client, headers, existing_doc_id):
            content, ctype = _multipart({"name": title}, html)
            resp = await client.patch(
                f"{DRIVE_UPLOAD}/{existing_doc_id}", params=fields, content=content,
                headers={**headers, "Content-Type": ctype},
            )
            _raise_for_drive(resp)
            data = resp.json()
            return SentDoc(data["id"], data["webViewLink"], created=False)

        folder = await _folder_id(client, headers)
        content, ctype = _multipart({"name": title, "mimeType": DOC_MIME, "parents": [folder]}, html)
        resp = await client.post(
            DRIVE_UPLOAD, params=fields, content=content,
            headers={**headers, "Content-Type": ctype},
        )
        _raise_for_drive(resp)
        data = resp.json()
        return SentDoc(data["id"], data["webViewLink"], created=True)
