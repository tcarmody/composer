# Composer

Companion to [DataPoints](../macreader/) — the workbench where promoted research material gets arranged into threads, outlines, and drafts.

See [COMPOSER_ARCHITECTURE.md](COMPOSER_ARCHITECTURE.md) for the full plan.

## Status

Phase 1: ingest + library. Items can be pushed into `/v1/ingest/items` (idempotent on `source + source_ref`), listed/filtered/searched through `/items`, archived and deleted. The web UI is a two-pane library: list on the left, detail on the right.

## Quick start

```bash
make setup                  # one-time: uv sync (Python 3.14 into .venv) + npm install
make backend                # terminal 1: uvicorn on :5006
make web                    # terminal 2: vite on :3001
./scripts/seed_fixtures.sh  # optional: seed 5 sample items for testing
```

Open <http://localhost:3001>. The header shows a green dot when the backend is healthy.

## Mac app

Builds from the command line with SwiftPM (no xcodegen) using
`dpcommon-macapp`, the build tool from the shared
[dpcommon](https://github.com/tcarmody/datapoints-common) package (DataPoints'
Mac app uses it too). Its settings for this app are `[tool.dpcommon.macapp]`
in `pyproject.toml`.

```bash
make app                                          # release, host arch, signed
make app-run                                      # ...and launch it
make app-test                                     # unit tests (Swift Testing)
uv run dpcommon-macapp app --universal            # arm64 + x86_64
uv run dpcommon-macapp app --sign "Apple Development"   # or set CODESIGN_IDENTITY
```

It uses the Command Line Tools unless they lack SwiftUI's macro plugin, which
since CLT 27.2 ships only with Xcode; then it uses an installed Xcode and says
so (set `DEVELOPER_DIR` to choose yourself). Without `--sign`, it signs with a
Developer ID identity if you have one, then
Apple Development, then ad-hoc. Output lands in
`app/Composer/builds/Composer.app`. The build bakes the repo path it built
from into the bundle, so the app finds this clone's `.venv/` and `backend/` on
whatever machine built it. `app/Composer/project.yml` (xcodegen)
still works for opening the same sources in Xcode; both read bundle metadata
from that file.

## API

Public (consumed by DataPoints, guarded by `X-Ingest-Key`):

```
POST /v1/ingest/items          idempotent on (source, source_ref)
POST /v1/ingest/items/batch    same, array payload
GET  /v1/health                public
```

Internal (consumed by the web UI, guarded by `X-API-Key`):

```
GET    /items?q=&archived=&limit=&offset=
GET    /items/{id}
PATCH  /items/{id}             body: { archived: true | false }
DELETE /items/{id}
```

## Style checker

Drafts can be checked against The Batch's style guide. The checker is the
[style tool](https://github.com/tcarmody/style), included as a git submodule at
`vendor/style` and installed from there, so clone with `--recurse-submodules`
(or run `git submodule update --init` in an existing clone) before `make setup`.

The style tool's repository is private, so Railway can't fetch the submodule
when it builds from GitHub. The backend is deployed by the
[Deploy backend](.github/workflows/deploy-backend.yml) workflow instead: it
checks out with submodules and runs `railway up`. Its header lists the secrets
and variable it needs.

It reads a draft's Markdown, makes the mechanical fixes at once and reads the
draft in the background for the rest; you accept or reject each change, and
**apply** writes the accepted ones back into the draft, touching only the words
that changed. Applying is refused if the draft has changed since the check.
It uses the Anthropic key from Settings; a Gemini key there offers the Gemini
models as well. `STYLE_PLAN` sets the default models (see `.env.example`).

Each draft's check is kept with the draft (`style_checks`, local only, deleted with the
draft), saved after every decision and when the reading passes finish, so a restart or deploy
doesn't lose your decisions. Opening Style on a draft that hasn't changed since its last check
picks that check up where you left it; **Check again** starts over. A kept check of a draft
edited since is shown as out of date and can't be applied. If a restart caught the reading
passes mid-read, the check says they were interrupted.

**Settings → Style** shows, for each rule, how often its flags were shown, approved, edited,
and dismissed, and the share accepted, over all time or the last 30 days, from the checker's
dismissal record in the `style/` folder beside the database. A rule you keep dismissing is a
question about the guide, not the copy.

```
GET    /style/plans                         model choices, the default, the guide in use
GET    /style/rules/stats                   per rule: shown, approved, edited, dismissed
POST   /drafts/{id}/style                   start a check, or resume an unchanged draft's last
                                            one unless `fresh` (SSE: started, progress, done)
GET    /drafts/{id}/style                   the check as it stands
POST   /drafts/{id}/style/flags/{flag_id}   approve | dismiss | settle | edit | reopen | regenerate
POST   /drafts/{id}/style/fixes/{fix_id}    undo a mechanical fix, or put it back
POST   /drafts/{id}/style/rewrite           research summaries: sections rewritten to accord
POST   /drafts/{id}/style/apply             write the accepted changes into the draft
```

The submodule is pinned to a release tag of the style tool. To update the checker:

```bash
make style-update TAG=v0.2.0
```

That checks out the tag, confirms it matches the version in style's `pyproject.toml`, relocks,
and runs the backend tests; then commit `vendor/style` and `uv.lock` together.
`GET /style/plans` reports the version in use. The style tool's
`tests/test_embedding_contract.py` covers everything Composer imports from it, so a release
that would break Composer fails there first.

## Summaries

**Summarize** on an item (`POST /items/{id}/summarize`) writes the same kind of summary DataPoints
does: the prompts, the request, and the parser are `dpcommon.summarize`, so edit the prompts in
datapoints-common and bump dpcommon here. Composer makes one request on the standard model, with
no critic pass or cache, and refuses a reply that isn't the JSON it asked for.

## Draft history

Every change to a draft's body keeps the version it replaced in `draft_revisions`, labeled with
what made the change: the writer's edits, style changes, a fact-check correction, an AI Assist
suggestion, added text, a restore, or a sync. The editor autosaves every second or so, so edits
(and syncs) share one version for up to five minutes; the others always get their own. **History**
in the Mac toolbar or Tools menu, and on the web, lists the versions, shows one beside the current
text, and restores it. A restore keeps the text it replaces as a version too, so it can be undone
the same way.

Everything is kept for 30 days; after that, a draft keeps the newest version of each day. The
server thins them at startup and once a day. Versions stay on the instance that made them and are
never synced.

## Fact-checking a draft

**Fact-check** (`POST /drafts/{id}/factcheck`, streamed) pulls the claims worth checking from the
draft or the selection, most important first, and checks the first eight. Each one is checked two
ways at once:

- **Your library.** Up to six passages, from the draft's own sources first and then the rest of
  the library (hybrid search), go to Claude as documents with citations on, so what it finds
  points at the exact passage. No web access.
- **The web**, which gives the verdict. With an Exa key in Settings → LLM Keys (or
  `EXA_API_KEY`), the claim is searched on [Exa](https://exa.ai) and the top five pages go to
  Claude as documents with citations on, like the library's, so each web source shows the
  passage it rests on. Without one, or if Exa fails or finds nothing for a claim, Claude
  searches with Anthropic's web search tool instead.

When the library bears on a claim, the panel shows that under the verdict ("In your library:
Supported", or "Contradicted" with what your source says), each passage labeled **Library** and
opening its item when clicked. A source of yours that disagrees with the web may simply be out of
date. At the end the panel says how many claims the library covered and lists any claims past
the first eight, which weren't checked: select a passage to check those. See
`backend/services/factcheck.py`.

## Ready to publish?

**Ready?** opens one list of what's still open in a draft before it goes out, in the order it
appears in the draft:

- **Fact-check claims** the web didn't support (contradicted, needs context, unverified, or a
  check that failed), and any your own library contradicts. A whole-draft fact-check is kept
  (`factcheck_runs`, one per draft, local only), so its results outlast the panel; checking a
  selection isn't kept.
- **Spelling and grammar** from the proofreader, on the Mac. The web panel says it isn't checked
  there.
- **What wasn't checked**, in plain words: a fact-check never run, one made before the latest
  edit ("out of date"), claims past the first eight, and style. Style isn't run here yet: it
  waits until a draft has a publication to check against.

**Check** saves the draft, then runs the fact-check only if it's missing or out of date. Click a
claim to select it in the draft; on the Mac, **Apply** puts in a correction and **Fix** a
proofreading repair. **Dismiss** sets a claim aside (a new check starts over). The draft is
**Ready** when the fact-check is current and nothing is open. It never blocks export. Any edit,
an applied correction included, puts the check out of date. See
`backend/services/readiness.py`.

## Send to Google Docs

On the Mac, a draft's **Export** menu has **Send to Google Docs**. The first send makes a Doc
from the saved draft in a **Composer drafts** folder in your Drive and opens it; the draft keeps
its link (**Open in Google Docs**). A later send asks before replacing that Doc's text with the
draft's; edits made in the Doc are then lost, though Docs' version history keeps them. A Doc
that was deleted or trashed is replaced by a new one.

Composer asks Google only for `drive.file`, which reaches just the files and folders Composer
creates, plus your email to show which account it's using. The first send, or **Settings →
General → Google Docs**, opens Google's sign-in in your browser; it returns to the local backend
on `127.0.0.1`. The refresh token is kept in `data/secrets.json` (mode 0600) and never shown;
**Sign Out** forgets it and revokes it with Google. The Markdown becomes HTML for Drive to
convert: headings, lists, links, emphasis, quotes, and tables carry over. See
`backend/services/google_docs.py`.

To set it up, in the Google Cloud project behind DataPoints' Google sign-in:

1. Turn on the **Google Drive API**.
2. Under **Credentials**, create an OAuth client of type **Desktop app**.
3. On the **OAuth consent screen**, add the `drive.file` scope. While the app is in testing,
   add the account you'll send from as a test user. A work account's Google Workspace admin
   may also have to allow the app.
4. Put the client's id and secret in Composer's `.env` as `GOOGLE_OAUTH_CLIENT_ID` and
   `GOOGLE_OAUTH_CLIENT_SECRET`, and restart Composer.

The web app doesn't offer it yet: sign-in returns to the Mac's own backend, so the cloud copy
leaves these unset.

## AI Assist's fact check

Every AI Assist suggestion (rewrite, tighten, expand, summarize, audio) comes back with a check
of the facts it changed: the style tool's Pass 7, which compares the passage with the rewrite
and reports any number, quotation, link, model name or proper name that differs. The Mac app
shows what changed under the suggestion, before **Replace**. A summary may drop facts and an
audio script rounds its figures, so those differences aren't reported for those actions; see
`backend/services/assist_check.py`. The check reads no style guide, so it applies to every
publication. Without the style tool installed, suggestions come back unchecked.

One known limit: Pass 7 doesn't count a capitalized word that opens a sentence as a name, so a
first name changed there goes unreported.

## Layout

```
backend/
  config.py           env + shared app state
  database.py         sqlite + schema (items + FTS5)
  auth.py             X-API-Key + X-Ingest-Key guards
  schemas.py          pydantic models
  repositories/       thin SQL wrappers
  routes/             fastapi routers (health, ingest, items)
  server.py           app factory, lifespan, CORS
web/
  src/
    lib/api.ts        typed fetch client
    components/       Library (list + detail panes)
scripts/
  seed_fixtures.sh    5 sample items via curl
data/                 sqlite lives here (gitignored)
```

## Auth

Two keys, both optional in dev (unset = open):

- `AUTH_API_KEY` — frontend → backend (`/items/*`)
- `COMPOSER_INGEST_KEY` — DataPoints → Composer (`/v1/ingest/*`)

Copy `.env.example` to `.env` to set them.

## The cloud copy is read-only

The Railway instance gets notes, drafts, and collections from the Mac through sync, which
replaces its copies wholesale, so anything edited there would be lost at the next sync. Set
`READ_ONLY_ENTITIES=note,draft,collection` on Railway (never locally): the routes that change
them answer 409 with a sentence saying to edit on the Mac, `/v1/health` lists them under
`read_only`, and the web app hides their create, delete, restore, and apply controls and shows
their text read-only. Reading, search, Ask, fact-check, AI Assist, and style checks still work,
as do promoting items and sync itself. `backend/tests/test_read_only.py` fails if a new write
route is added without a guard.
