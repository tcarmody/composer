"""A cited quote dragged onto a draft joins the draft's Sources, as the Quote to Draft
command does: the editor sends the citation's URL and the quoted text, and the source is
recorded when the library has that article."""

from backend.config import state


def make_draft(client):
    r = client.post("/drafts", json={"title": "A draft", "body": ""})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def make_item(url):
    item, _ = state.items.create(
        source="datapoints", source_ref=url, url=url, title="An article", author=None,
        published_at=None, content="Text.", summary=None, key_points=None, keywords=None,
        related_links=None, metadata=None,
    )
    return item.id


def sources(client, draft_id):
    return client.get(f"/drafts/{draft_id}/sources").json()["sources"]


def test_a_dropped_quote_from_a_library_article_joins_sources(client):
    draft_id = make_draft(client)
    item_id = make_item("https://www.example.com/a")
    r = client.post(f"/drafts/{draft_id}/sources",
                    json={"url": "https://www.example.com/a", "excerpt": "The quoted words."})
    assert r.status_code == 200, r.text
    [source] = sources(client, draft_id)
    assert source["item_id"] == item_id
    assert source["excerpt"] == "The quoted words."


def test_a_second_quote_from_the_same_article_adds_no_second_source(client):
    draft_id = make_draft(client)
    make_item("https://example.com/b")
    for excerpt in ["One.", "Two."]:
        client.post(f"/drafts/{draft_id}/sources", json={"url": "https://example.com/b", "excerpt": excerpt})
    assert len(sources(client, draft_id)) == 1


def test_an_article_not_in_the_library_adds_nothing(client):
    draft_id = make_draft(client)
    r = client.post(f"/drafts/{draft_id}/sources", json={"url": "https://example.com/missing", "excerpt": "x"})
    assert r.status_code == 200, r.text
    assert sources(client, draft_id) == []
