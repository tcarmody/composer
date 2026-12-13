"""
Article summarizer: a thin call to `dpcommon.summarize`, which DataPoints uses too.

The prompts, the request (one STANDARD-tier call, with the system prompt and the
instructions cached), and the parser all come from dpcommon, so a summary made
here reads like one made in DataPoints. Edit the prompts in datapoints-common.
Unlike DataPoints there's no critic pass or cache; and a reply that isn't the
JSON asked for is refused rather than recovered from prose.
"""

from __future__ import annotations

from dataclasses import dataclass

from dpcommon import summarize as shared

from . import llm

TIMEOUT = 60.0
MIN_CONTENT_CHARS = 200


class SummarizeError(Exception):
    """Raised when the summarizer cannot produce a summary."""


@dataclass
class ArticleSummary:
    headline: str
    summary: str
    key_points: list[str]
    content_type: str | None
    model_used: str


async def summarize_article(
    *,
    content: str,
    title: str = "",
    url: str = "",
) -> ArticleSummary:
    """Summarize `content` in one request."""
    provider = llm.get_provider()
    if provider is None:
        raise SummarizeError(llm.KEY_MISSING_MESSAGE)
    cleaned = (content or "").strip()
    if len(cleaned) < MIN_CONTENT_CHARS:
        raise SummarizeError(
            "Content is too short to summarize. Try fetching full text first."
        )

    try:
        response = await shared.request_summary_async(
            provider, cleaned, title, url, timeout=TIMEOUT
        )
    except llm.LLM_ERRORS as e:
        raise SummarizeError(llm.describe_error(e)) from e

    if not response.text.strip():
        raise SummarizeError("Anthropic returned an empty response.")

    # dpcommon's parser recovers what it can from a malformed reply, as DataPoints
    # wants; Composer would rather say so, so check the JSON first.
    data = shared.loads_json(response.text)
    if data is None:
        raise SummarizeError("Could not parse the summarizer's reply as JSON.")
    if not str(data.get("headline") or "").strip() or not str(data.get("summary") or "").strip():
        raise SummarizeError("Summarizer response missing headline or summary.")
    parsed = shared.parse_summary(response.text, title)
    return ArticleSummary(
        headline=parsed.headline,
        summary=parsed.summary,
        key_points=parsed.key_points,
        content_type=parsed.content_type,
        model_used=response.model,
    )
