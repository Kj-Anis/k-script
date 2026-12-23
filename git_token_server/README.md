# GitToken middleman API + Turso worker

Dependency-free Node.js server that is the single backend for the GitToken
Android app and the worker for the `km-fleet` Turso database. The Android app
never receives a Turso token: it authenticates as a user and calls this API.

## Endpoints

- `GET /health` — service and table counts.
- `POST /v1/auth/register`, `/v1/auth/login`, `/v1/auth/logout`,
  `/v1/auth/change-password`, `GET /v1/me`.
- `GET /v1/tokens`, `POST /v1/tokens`, `POST /v1/tokens/precheck`,
  `GET /v1/tokens/:id`, `DELETE /v1/tokens/:id` (rejected tokens only).
- `GET /v1/balance` (balance + token counts per status), `GET /v1/transactions`,
  `GET /v1/withdrawals`, `POST /v1/withdrawals`.
- `GET /v1/accounts` — confirmed GitHub accounts owned by the signed-in user.
- `GET /v1/config` — `app_config` rows (`tokens`, `add_token`, `app_update`).
- `GET /downloads/:name` — public release APK downloads from `downloads/` next
  to `server.js` (used by `app_update.updateUrl`; no Appwrite storage needed).
- `GET /v1/admin/overview`, `GET /v1/admin/tokens`,
  `GET /v1/admin/tokens/:id`, `POST /v1/admin/tokens/:id/{approve,reject}`,
  `DELETE /v1/admin/tokens/:id`,
  `POST /v1/admin/withdrawals/:id/{paid,reject}`,
  `GET /v1/admin/users` (paged search/sort + summary),
  `GET /v1/admin/users/:id`,
  `GET /v1/admin/users/:id/tokens`,
  `GET /v1/admin/users/:id/transactions`,
  `GET /v1/admin/pending-tokens`,
  `GET/POST /v1/admin/config`,
  `POST /v1/admin/users/:id/password`,
  `POST /v1/admin/users/:id/block`,
  `POST /v1/admin/users/:id/delete`,
  `POST /v1/admin/users/:id/balance/{adjust,rebuild}`.
  These power the GitTokenAdmin console with bearer user auth + role=admin.
- `POST /v1/internal/tick` — protected by `CRON_SECRET` (`x-cron-secret`).

## Worker lifecycle

Every minute (unless `AUTO_TICK=0`):

1. `PENDING` tokens are mirrored into `github_accounts` **immediately on
   submit** as claimable pool rows (`status=inactive`, `quota=yes`,
   `resetAt=NULL`, `ownerUserId` set). There is no 2-hour hold, and no 10-second
   server scanning loop: KM owns fleet status updates directly. Any legacy held
   pending rows are promoted during process/review ticks.
2. `PENDING` tokens due after 12 hours are re-checked against GitHub. Valid
   tokens become `VALID` and receive the idempotent `tx_<tokenId>` credit;
   invalid/suspended tokens become `INVALID` and their pool row becomes
   `suspend` (never auto-deleted).
3. `VALID` tokens older than 1 hour since `lastCheckedAt` are re-checked. A
   later suspension, revocation, expiry, or login change moves the token to
   `INVALID`, reverses its `TOKEN_VERIFIED` credit, recomputes the balance, and
   marks the pool row `suspend`. Non-suspension 403 responses (SAML/IP policy,
   rate limits) are skipped rather than treated as abuse.
4. **KM-owned suspension, immediate DB rejection:** KM sets
   `github_accounts.status='suspend'` when it sees a suspended GitHub account.
   The Turso trigger in `suspend_trigger.sql`
   (`trg_pool_suspend_reject_token`) immediately marks the linked token
   `INVALID`, clears its `TOKEN_VERIFIED` credit and rebuilds the owner's
   balance inside the same Turso update. `/v1/tokens`, `/v1/balance` and token
   detail also run a targeted safety-net sync on read. The Android client polls
   every 15 seconds while signed in, so the rejected status appears directly in
   the app.
5. **70-minute auto-release:** When KM enters a codespace, it calls
   `POST /v1/internal/fleet-release` (`action=codespace-started`, header
   `x-fleet-secret`) so the server sets `autoReleaseAt = server now + 70 minutes`
   and schedules a one-shot release timer. If the signal is unavailable KM
   falls back to writing `autoReleaseAt` directly into Turso. Active rows with
   `autoReleaseAt` are also rescheduled on server startup and swept by the
   manual tick / KM pre-scan. Released rows become `inactive` with claim fields
   cleared and `lastResult = 'auto-released after 70 min (server timer)'`.

There is **no periodic 60-second or 10-second polling loop**. `AUTO_TICK=1`
starts an event-driven scheduler after server boot:

- each `PENDING` token gets a one-shot 12-hour review timer (new submissions are
  scheduled immediately; startup re-schedules existing pending tokens)
- each `VALID` token gets an hourly recheck timer (overdue legacy rows are
  staggered by 1.5s at startup)
- active fleet rows with `autoReleaseAt` get one-shot release timers
- KM's `codespace-started` signal schedules the 70-minute release timer

Set `AUTO_TICK=0` to disable all automatic timers; `POST /v1/internal/tick`
still runs the review/recheck/pool/auto-release batch manually.

## Environment

- `TURSO_DATABASE_URL`, `TURSO_AUTH_TOKEN` (required; also loaded from `.env`
  next to `server.js` for Wispbyte's Environment-file style).
- `PORT` / `SERVER_PORT` (default 3000; Wispbyte uses the server port, 9062).
- `CRON_SECRET` (protects `/v1/internal/tick`).
- `AUTO_TICK=0` disables the built-in interval (tests/local probes).
- `GITHUB_API_BASE` overrides `https://api.github.com` for tests.

## Existing Appwrite users

Appwrite does not export password hashes, so imported users have
`passwordHash = NULL` and cannot log in until an administrator sets a password:

```bash
node tools/set-password.js --list
node tools/set-password.js kjanis@admin.com 'TemporaryPassword123!'
```

Or, once signed in as an admin through the API:

```http
POST /v1/admin/users/<userId>/password
{"newPassword": "TemporaryPassword123!"}
```

Resetting a password revokes the user's other active sessions.

## Local test

`test_git_token_server.js` (kept with the deployment notes in the temp folder)
starts the server with `AUTO_TICK=0`, a local mock GitHub `/user` endpoint and
the separate `km-test` Turso database, then exercises auth, precheck, submit,
2h pool mirror, 12h approval, admin approval, withdrawal/refund, non-suspended
403 skip, later-suspension invalidation + credit reversal, deletion and logout.
