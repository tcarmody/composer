"""
Google sign-in for Send to Google Docs. X-API-Key guarded, except the callback:
Google's redirect comes from the browser, so it's checked by the one-time state
(and PKCE) instead.
"""

import html

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import HTMLResponse

from ..auth import verify_api_key
from ..services import google_docs

router = APIRouter(prefix="/google", tags=["google"])


def _http(exc: google_docs.GoogleError) -> HTTPException:
    return HTTPException(status_code=exc.status, detail={"code": exc.code, "message": str(exc)})


@router.get("/status", dependencies=[Depends(verify_api_key)])
async def google_status() -> dict:
    """Whether sign-in is set up here, whether Composer is signed in, and as whom."""
    return google_docs.status()


@router.post("/sign-in", dependencies=[Depends(verify_api_key)])
async def google_sign_in(request: Request) -> dict:
    """Start signing in: returns the consent page URL for the app to open."""
    # Google's desktop flow redirects to the loopback address this backend listens on
    redirect_uri = f"http://127.0.0.1:{request.url.port or 80}/google/callback"
    try:
        return {"url": google_docs.start_sign_in(redirect_uri)}
    except google_docs.GoogleError as exc:
        raise _http(exc)


@router.post("/sign-out", dependencies=[Depends(verify_api_key)])
async def google_sign_out() -> dict:
    await google_docs.sign_out()
    return google_docs.status()


def _page(heading: str, text: str, status: int = 200) -> HTMLResponse:
    return HTMLResponse(
        status_code=status,
        content=(
            "<!DOCTYPE html><html><head><meta charset='utf-8'><title>Composer</title>"
            "<style>body{font:16px -apple-system,system-ui,sans-serif;max-width:32em;"
            "margin:15vh auto;padding:0 1em;color:#222}</style></head><body>"
            f"<h1>{html.escape(heading)}</h1><p>{html.escape(text)}</p></body></html>"
        ),
    )


@router.get("/callback", include_in_schema=False)
async def google_callback(state: str = "", code: str = "", error: str = "") -> HTMLResponse:
    if error:
        return _page("Not signed in", "Google sign-in was cancelled. You can close this tab.", 400)
    try:
        account = await google_docs.finish_sign_in(state, code)
    except google_docs.GoogleError as exc:
        return _page("Not signed in", str(exc), exc.status)
    who = f" as {account}" if account else ""
    return _page("Signed in to Google", f"Composer is signed in{who}. You can close this tab and go back to Composer.")
