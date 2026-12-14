"""scripts/with_secrets.py: Railway secrets for local runs, with a .env fallback."""

import importlib.util
import json
import os
import stat
from pathlib import Path

import pytest

_SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "with_secrets.py"
_spec = importlib.util.spec_from_file_location("with_secrets", _SCRIPT)
ws = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ws)


def _fake_cli(tmp_path: Path, body: str) -> str:
    cli = tmp_path / "railway"
    cli.write_text(f"#!/bin/sh\n{body}\n")
    cli.chmod(cli.stat().st_mode | stat.S_IEXEC)
    return str(cli)


@pytest.fixture
def railway_cli(tmp_path, monkeypatch):
    def install(body: str) -> str:
        cli = _fake_cli(tmp_path, body)
        monkeypatch.setattr(ws, "find_railway", lambda: cli)
        return cli
    return install


def test_merge_keeps_existing_values_and_skips_cloud_settings():
    env = {"ANTHROPIC_API_KEY": "from-shell", "PATH": "/bin"}
    railway = {
        "ANTHROPIC_API_KEY": "from-railway",
        "GOOGLE_OAUTH_CLIENT_ID": "cid",
        "GOOGLE_OAUTH_CLIENT_SECRET": "secret",
        "READ_ONLY_ENTITIES": "note,draft,collection",
        "SYNC_TARGET_URL": "https://cloud.example",
        "PORT": "8080",
        "DB_PATH": "/data/composer.db",
        "RAILWAY_ENVIRONMENT": "development",
        "EXA_API_KEY": "",
        "AUTH_API_KEY": "cloud-auth",
        "COMPOSER_INGEST_KEY": "cloud-ingest",
    }
    merged, taken = ws.merge(env, railway)
    assert "AUTH_API_KEY" not in merged  # would lock out the Mac app
    assert "COMPOSER_INGEST_KEY" not in merged  # would lock out DataPoints' ingest
    assert merged["ANTHROPIC_API_KEY"] == "from-shell"
    assert merged["GOOGLE_OAUTH_CLIENT_ID"] == "cid"
    assert merged["GOOGLE_OAUTH_CLIENT_SECRET"] == "secret"
    assert "READ_ONLY_ENTITIES" not in merged
    assert "SYNC_TARGET_URL" not in merged
    assert "PORT" not in merged and "DB_PATH" not in merged
    assert "RAILWAY_ENVIRONMENT" not in merged
    assert "EXA_API_KEY" not in merged  # empty: leave it to .env
    assert taken == ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"]


def test_loads_from_railway_development_environment(railway_cli, capsys):
    payload = json.dumps({"GOOGLE_CLIENT_ID": "cid", "SEALED": None})
    railway_cli(f"""[ "$1 $2 $3 $4" = "variables --environment development --json" ] || exit 9
echo '{payload}'""")
    env = ws.build_environment({"PATH": "/bin"})
    assert env["GOOGLE_CLIENT_ID"] == "cid"
    assert "SEALED" not in env
    assert env["SECRETS_SOURCE"] == "railway:development"
    assert "loaded 1 variable(s) from Railway (development)" in capsys.readouterr().err


def test_environment_name_is_configurable(railway_cli):
    railway_cli("""[ "$3" = "staging" ] || exit 9
echo '{}'""")
    env = ws.build_environment({"RAILWAY_DEV_ENVIRONMENT": "staging"})
    assert env["SECRETS_SOURCE"] == "railway:staging"


def test_falls_back_to_dotenv_when_railway_fails(railway_cli, capsys):
    railway_cli("echo 'Unauthorized. Please login with railway login' >&2; exit 1")
    env = ws.build_environment({"PATH": "/bin"})
    assert env["SECRETS_SOURCE"] == "dotenv"
    err = capsys.readouterr().err
    assert "WARNING: Railway unavailable" in err
    assert "railway login" in err


def test_falls_back_when_cli_missing(monkeypatch, capsys):
    monkeypatch.setattr(ws, "find_railway", lambda: None)
    env = ws.build_environment({})
    assert env["SECRETS_SOURCE"] == "dotenv"
    assert "isn't installed" in capsys.readouterr().err


def test_falls_back_on_timeout(railway_cli, monkeypatch, capsys):
    monkeypatch.setattr(ws, "TIMEOUT_SECONDS", 0.2)
    railway_cli("sleep 5")
    env = ws.build_environment({})
    assert env["SECRETS_SOURCE"] == "dotenv"
    assert "didn't answer" in capsys.readouterr().err


def test_opt_out_skips_railway(railway_cli):
    railway_cli("exit 9")
    env = ws.build_environment({"SECRETS_SOURCE": "dotenv"})
    assert env == {"SECRETS_SOURCE": "dotenv"}


def test_execs_python_with_the_merged_environment(railway_cli, monkeypatch):
    railway_cli("""echo '{"GOOGLE_CLIENT_ID": "cid"}'""")
    calls = []
    monkeypatch.setattr(os, "execve", lambda path, args, env: calls.append((path, args, env)))
    ws.main(["-m", "uvicorn", "backend.server:app"])
    path, args, env = calls[0]
    assert args[1:] == ["-m", "uvicorn", "backend.server:app"]
    assert env["GOOGLE_CLIENT_ID"] == "cid"
