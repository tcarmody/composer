"""Start a local process with its secrets from Railway, falling back to .env.

    python scripts/with_secrets.py -m uvicorn backend.server:app --port 5006

Everything after the script name is passed to this same Python, so the line
above runs `python -m uvicorn ...` once the environment is set. The process is
exec'd, not spawned: it keeps this PID, so a parent that terminates it (the
Mac app) still stops the server.

Railway holds the secrets (Google Docs OAuth client, LLM keys, ...) so local runs
don't need a copy in .env. This asks the Railway CLI for the variables of the
service this directory is linked to (`railway link`), in the environment named
by RAILWAY_DEV_ENVIRONMENT (default "development"). It never falls back to
production: if that environment doesn't exist, it's treated like Railway
being unavailable.

Precedence, highest first:
  1. variables already in the environment (shell exports)
  2. Railway's variables
  3. .env, which backend/config.py loads without overriding 1 or 2

Empty values in Railway are skipped, so they don't hide a value in .env.

If the CLI is missing, logged out, offline, or the environment is missing,
this says so on stderr and the server starts on .env alone. Set
SECRETS_SOURCE=dotenv to skip Railway on purpose.

The launched process sees SECRETS_SOURCE set to "railway:<env>" or "dotenv".
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parent.parent

# Variables that describe the cloud deployment rather than secrets. A local run
# keeps its own values (its .env or the defaults in backend/config.py) even if
# the Railway environment defines them.
LOCAL_ONLY = frozenset({
    "PORT",
    "DB_PATH",
    "CORS_ORIGINS",
    # The cloud copy is read-only and points at the cloud DataPoints; the Mac's isn't.
    "READ_ONLY_ENTITIES",
    "DATAPOINTS_URL",
    "DATAPOINTS_API_KEY",
    "DATAPOINTS_FALLBACK_URL",
    "DATAPOINTS_FALLBACK_API_KEY",
    # Sync runs from the Mac to the cloud, so the cloud's own sync settings don't apply.
    "SYNC_TARGET_URL",
    "SYNC_API_KEY",
    # Auth keys guard the cloud copy. The Mac's backend listens on loopback and
    # runs with auth off unless its .env sets them; taking the cloud's would
    # lock out the Mac app (its Keychain key) and DataPoints' ingest.
    "AUTH_API_KEY",
    "COMPOSER_INGEST_KEY",
})

# Where the Railway CLI lands on a Mac. An app opened from Finder gets a bare
# PATH (/usr/bin:/bin:...), so look in these too.
_CLI_DIRS = ("/opt/homebrew/bin", "/usr/local/bin", str(Path.home() / ".railway" / "bin"))

TIMEOUT_SECONDS = 15


def find_railway() -> str | None:
    found = shutil.which("railway")
    if found:
        return found
    for d in _CLI_DIRS:
        candidate = Path(d) / "railway"
        if os.access(candidate, os.X_OK):
            return str(candidate)
    return None


class RailwayUnavailable(Exception):
    pass


def fetch_railway_variables(cli: str, environment: str) -> dict[str, str]:
    """The linked service's variables in `environment`, via the Railway CLI."""
    try:
        result = subprocess.run(
            [cli, "variables", "--environment", environment, "--json"],
            cwd=PROJECT_ROOT,
            capture_output=True,
            text=True,
            timeout=TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired:
        raise RailwayUnavailable(f"the Railway CLI didn't answer in {TIMEOUT_SECONDS}s (offline?)")
    except OSError as e:
        raise RailwayUnavailable(f"couldn't run the Railway CLI: {e}")
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().splitlines()
        raise RailwayUnavailable(detail[-1] if detail else f"railway exited {result.returncode}")
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        raise RailwayUnavailable("the Railway CLI's output wasn't JSON")
    if not isinstance(data, dict):
        raise RailwayUnavailable("the Railway CLI's output wasn't a set of variables")
    return {str(k): str(v) for k, v in data.items() if v is not None}


def merge(env: dict[str, str], railway: dict[str, str]) -> tuple[dict[str, str], list[str]]:
    """`env` plus Railway's secrets, without overriding what `env` already has.

    Returns the new environment and the names taken from Railway.
    """
    merged = dict(env)
    taken = []
    for key, value in sorted(railway.items()):
        if key.startswith("RAILWAY_") or key in LOCAL_ONLY or key in env or not value:
            continue
        merged[key] = value
        taken.append(key)
    return merged, taken


def _say(message: str) -> None:
    print(f"[secrets] {message}", file=sys.stderr, flush=True)


def build_environment(env: dict[str, str]) -> dict[str, str]:
    if env.get("SECRETS_SOURCE") == "dotenv":
        _say("SECRETS_SOURCE=dotenv: skipping Railway, using .env")
        return env

    environment = env.get("RAILWAY_DEV_ENVIRONMENT") or "development"
    cli = find_railway()
    if cli is None:
        reason = "the Railway CLI isn't installed (brew install railway)"
    else:
        try:
            variables = fetch_railway_variables(cli, environment)
        except RailwayUnavailable as e:
            reason = str(e)
        else:
            merged, taken = merge(env, variables)
            merged["SECRETS_SOURCE"] = f"railway:{environment}"
            _say(f"loaded {len(taken)} variable(s) from Railway ({environment}): {', '.join(taken) or 'none'}")
            return merged

    dotenv = PROJECT_ROOT / ".env"
    fallback = "using .env" if dotenv.exists() else "and there's no .env either, so no secrets are set"
    _say(f"WARNING: Railway unavailable, {fallback}. Reason: {reason}")
    return {**env, "SECRETS_SOURCE": "dotenv"}


def main(argv: list[str]) -> None:
    if not argv:
        sys.exit("usage: python scripts/with_secrets.py -m uvicorn backend.server:app [...]")
    env = build_environment(dict(os.environ))
    os.execve(sys.executable, [sys.executable, *argv], env)


if __name__ == "__main__":
    main(sys.argv[1:])
