"""
The item summarizer: dpcommon's shared summary, then the style tool's automatic fixes
under the Data Points profile. The model is replaced by a canned reply.
"""

from __future__ import annotations

import json
from types import SimpleNamespace

import pytest

from backend.services import llm, summarizer

REPLY = {
    "headline": "NVIDIA ships 24 GB card for US developers",
    "summary": (
        "NVIDIA released a card with 24 GB of memory in the US. The company said it was "
        '30 percent faster and quoted a partner: "we tested 3 cards in the US." '
        "It costs $3 per 1M input tokens to run the bundled model."
    ),
    "key_points": ["The card has 24 GB of memory.", "It was 30 percent faster, NVIDIA said."],
    "content_type": "news",
}


@pytest.fixture
def canned(monkeypatch):
    """Have the shared request return `reply` as the model's text."""
    def install(reply):
        async def request(provider, content, title, url, timeout=None):
            text = reply if isinstance(reply, str) else json.dumps(reply)
            return SimpleNamespace(text=text, model="fake-model")

        monkeypatch.setattr(llm, "get_provider", lambda: object())
        monkeypatch.setattr(summarizer.shared, "request_summary_async", request)

    return install


async def test_a_summary_gets_the_data_points_fixes(canned):
    canned(REPLY)
    result = await summarizer.summarize_article(content="x" * 300, title="T")

    assert result.headline == "Nvidia ships 24GB card for U.S. developers"
    assert result.summary == (
        "Nvidia released a card with 24GB of memory in the U.S. The company said it was "
        '30% faster and quoted a partner: "we tested 3 cards in the US." '
        "It costs $3 per million input tokens to run the bundled model."
    )
    assert result.key_points == [
        "The card has 24GB of memory.", "It was 30% faster, Nvidia said."]
    assert result.model_used == "fake-model"


async def test_a_fault_in_the_style_tool_leaves_the_summary_as_written(canned, monkeypatch):
    from batchstyle import autofix

    def broken(text, profile):
        raise RuntimeError("rules failed to load")

    monkeypatch.setattr(autofix, "apply", broken)
    canned(REPLY)
    result = await summarizer.summarize_article(content="x" * 300, title="T")

    assert result.summary == REPLY["summary"]
    assert result.key_points == REPLY["key_points"]


async def test_a_reply_that_is_not_json_is_still_refused(canned):
    canned("Here is a summary in prose.")
    with pytest.raises(summarizer.SummarizeError):
        await summarizer.summarize_article(content="x" * 300, title="T")
