.PHONY: setup backend backend-dotenv web dev test clean app app-run app-test check style-update

# One-time setup. uv installs the Python in .python-version (3.14) into .venv
# itself, so the system python3 doesn't matter. Install uv once with
# `brew install uv`. web/ needs npm; the Mac app doesn't.
setup:
	uv sync
	@if command -v npm >/dev/null 2>&1; then cd web && npm install; \
	else echo "npm not found: skipping web/ (only the web frontend needs it)"; fi
	mkdir -p data
	@echo "Setup complete. Copy .env.example to .env if you want auth, then 'make dev'."

# Run backend only. Secrets come from Railway's "development" environment when
# the CLI is linked and logged in, else from .env (see scripts/with_secrets.py).
# `make backend-dotenv` skips Railway.
backend:
	uv run python scripts/with_secrets.py -m uvicorn backend.server:app --reload --port 5006

backend-dotenv:
	SECRETS_SOURCE=dotenv uv run uvicorn backend.server:app --reload --port 5006

# Run frontend only
web:
	cd web && npm run dev

# Run both (needs two terminals or a process manager — this just prints help)
dev:
	@echo "Run these in two terminals:"
	@echo "  make backend"
	@echo "  make web"

# Move the style checker (the vendor/style submodule) to a release tag, relock, and test:
#   make style-update TAG=v0.2.0
# Then commit vendor/style and uv.lock together. The tag's version must match the one in
# style's pyproject.toml, which is what GET /style/plans reports.
style-update:
	@test -n "$(TAG)" || { echo "Usage: make style-update TAG=v0.2.0"; exit 1; }
	git -C vendor/style fetch --tags origin
	git -C vendor/style checkout --detach "refs/tags/$(TAG)"
	@grep -q '^version = "$(patsubst v%,%,$(TAG))"' vendor/style/pyproject.toml || \
		{ echo "$(TAG) doesn't match the version in vendor/style/pyproject.toml"; exit 1; }
	uv lock
	uv sync
	uv run pytest backend/tests/ -q
	@echo "vendor/style is at $(TAG). Commit vendor/style and uv.lock together."

# Run backend tests
test:
	uv run pytest backend/tests/ -v

# Build + sign the Mac app (no Xcode needed), with dpcommon-macapp from the
# shared package; config is [tool.dpcommon.macapp] in pyproject.toml.
# CODESIGN_IDENTITY picks the signing identity.
app:
	uv run dpcommon-macapp app

# Same, then launch it
app-run:
	uv run dpcommon-macapp app --run

# Mac app unit tests (also runnable in Xcode via the Composer scheme)
# Picks the toolchain the way `make app` does: the Command Line Tools, or an
# installed Xcode when the CLT lack SwiftUI's macro plugin. An explicit
# DEVELOPER_DIR still wins.
app-test:
	@dir="$$(uv run --quiet python -c 'import os, sys; from dpcommon.macbuild.steps import choose_developer_dir; d, w = choose_developer_dir(dict(os.environ)); w and print(w, file=sys.stderr); print(d or "")')"; \
	if [ -n "$$dir" ]; then DEVELOPER_DIR="$$dir" swift test --package-path app/Composer; \
	else swift test --package-path app/Composer; fi

# Typecheck + build frontend
check:
	cd web && npm run typecheck && npm run build

clean:
	rm -rf .venv venv web/node_modules web/dist data/composer.db
	find . -type d -name "__pycache__" -not -path "./.venv/*" -exec rm -rf {} + 2>/dev/null || true
