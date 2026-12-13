"""The keys Settings → LLM Keys can hold: each is listed, set, read back by name, and cleared;
an unset one falls back to its environment variable."""

from backend.services import secret_store


def test_exa_is_one_of_the_keys(client, monkeypatch):
    monkeypatch.delenv("EXA_API_KEY", raising=False)
    keys = client.get("/v1/settings/llm-keys").json()["keys"]
    assert keys["exa"] == {"set": False, "source": None}

    r = client.put("/v1/settings/llm-keys", json={"exa": "exa-test"})
    assert r.status_code == 200
    assert r.json()["keys"]["exa"] == {"set": True, "source": "file"}
    assert secret_store.get("exa") == "exa-test"

    r = client.delete("/v1/settings/llm-keys/exa")
    assert r.json()["keys"]["exa"]["set"] is False
    assert secret_store.get("exa") == ""


def test_an_exa_key_in_the_environment_is_used_when_settings_has_none(client, monkeypatch):
    monkeypatch.setenv("EXA_API_KEY", "exa-env")
    assert client.get("/v1/settings/llm-keys").json()["keys"]["exa"] == {"set": True, "source": "env"}
    assert secret_store.get("exa") == "exa-env"
