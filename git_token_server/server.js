/**
 * GitToken middleman API + Turso worker (dependency-free Node.js).
 *
 * - REST API for the GitToken Android app (auth, tokens, balance, withdrawals,
 *   minimal admin actions)
 * - Turso is the source of truth; the server speaks Turso's HTTP pipeline API
 *   directly with Node's built-in fetch.
 * - A minute tick runs the 12h GitHub review, credits rewards idempotently,
 *   rechecks VALID tokens for later account suspensions, and auto-releases an
 *   active KM row 70 minutes after its codespace started (autoReleaseAt).
 *   Suspended/rejected tokens are kept as INVALID (never deleted). KM writes
 *   pool suspend status itself; a Turso trigger rejects the user's token
 *   immediately, with an on-read sync as a safety net.
 *
 * Required env:
 *   TURSO_DATABASE_URL, TURSO_AUTH_TOKEN
 * Optional env:
 *   PORT / SERVER_PORT (default 3000)
 *   GITHUB_API_BASE (default https://api.github.com)
 *   CRON_SECRET (protects POST /v1/internal/tick)
 *   AUTO_TICK=0 to disable the built-in interval
 */
'use strict'

const http = require('node:http')
const crypto = require('node:crypto')
const fs = require('node:fs')
const path = require('node:path')

// Wispbyte stores Environment-page values in a .env file next to the app; load
// it for local/standalone runs where the platform does not inject process.env.
function loadDotEnv() {
  try {
    const file = path.join(__dirname, '.env')
    if (!fs.existsSync(file)) return
    for (const rawLine of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
      const line = rawLine.trim()
      if (!line || line.startsWith('#')) continue
      const eq = line.indexOf('=')
      if (eq <= 0) continue
      const key = line.slice(0, eq).trim()
      let value = line.slice(eq + 1).trim()
      if ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'"))) {
        value = value.slice(1, -1)
      }
      if (key && process.env[key] === undefined) process.env[key] = value
    }
  } catch { /* ignore optional .env errors */ }
}
loadDotEnv()

const PORT = Number(process.env.PORT || process.env.SERVER_PORT || 3000)
const TURSO_URL = String(process.env.TURSO_DATABASE_URL || '').trim()
const TURSO_TOKEN = String(process.env.TURSO_AUTH_TOKEN || '').trim()
const GITHUB_API_BASE = String(process.env.GITHUB_API_BASE || 'https://api.github.com').replace(/\/+$/, '')
const CRON_SECRET = String(process.env.CRON_SECRET || '')
const FLEET_SIGNAL_SECRET = String(process.env.FLEET_SIGNAL_SECRET || process.env.CRON_SECRET || '')
const AUTO_RELEASE_MS = 70 * 60 * 1000
const REVIEW_DELAY_MS = 12 * 60 * 60 * 1000
const POOL_DELAY_MS = 2 * 60 * 60 * 1000
const RECHECK_AFTER_MS = 60 * 60 * 1000
const PENDING_POOL_NOTE = 'pending token: ready to claim (12h review pending)'
const SESSION_DAYS = 30
const DEFAULT_REWARD = 2.5
const MIN_WITHDRAWAL = 50
const WITHDRAW_METHODS = { bkash: 'bKash', nagad: 'Nagad' }

if (!TURSO_URL || !TURSO_TOKEN) {
  console.error('TURSO_DATABASE_URL and TURSO_AUTH_TOKEN are required')
  process.exit(2)
}

const tursoEndpoint = TURSO_URL
  .replace(/^libsql:\/\//, 'https://')
  .replace(/^wss:\/\//, 'https://')
  .replace(/^ws:\/\//, 'http://')
  .replace(/\/+$/, '')

/* -------------------------------------------------------------------------- */
/* Turso HTTP pipeline                                                        */
/* -------------------------------------------------------------------------- */

function encodeArg(value) {
  if (value === null || value === undefined) return { type: 'null' }
  if (typeof value === 'boolean') return { type: 'integer', value: value ? '1' : '0' }
  if (typeof value === 'number') {
    return Number.isInteger(value)
      ? { type: 'integer', value: String(value) }
      : { type: 'float', value }
  }
  return { type: 'text', value: String(value) }
}

function decodeCell(cell) {
  if (!cell || cell.type === 'null') return null
  if (cell.type === 'integer') return Number(cell.value)
  if (cell.type === 'float') return Number(cell.value)
  return cell.value
}

function decodeResult(result) {
  const cols = (result?.cols || []).map((c) => c.name)
  const rows = []
  for (const row of result?.rows || []) {
    const obj = {}
    row.forEach((cell, i) => { obj[cols[i]] = decodeCell(cell) })
    rows.push(obj)
  }
  return {
    cols,
    rows,
    affected: Number(result?.affected_row_count || 0),
    rowsRead: Number(result?.rows_read || 0),
    rowsWritten: Number(result?.rows_written || 0),
  }
}

async function tursoCall(requests) {
  const res = await fetch(`${tursoEndpoint}/v2/pipeline`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${TURSO_TOKEN}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ requests }),
  })
  const text = await res.text()
  let json = null
  try { json = text ? JSON.parse(text) : null } catch { /* ignore */ }
  if (res.status >= 400 || !json) {
    throw new Error(`Turso HTTP ${res.status}: ${text.slice(0, 240)}`)
  }
  return { results: json.results || [] }
}

function stmt(sql, args = [], wantRows = true) {
  return {
    type: 'execute',
    stmt: { sql, args: args.map(encodeArg), want_rows: wantRows },
  }
}

async function execute(sql, args = [], wantRows = true) {
  const { results } = await tursoCall([stmt(sql, args, wantRows), { type: 'close' }])
  const first = results[0]
  if (!first || first.type !== 'ok') {
    throw new Error(first?.error?.message || 'Turso statement failed')
  }
  return decodeResult(first.response?.result)
}

async function transaction(statements) {
  const requests = [
    stmt('BEGIN IMMEDIATE', [], false),
    ...statements.map((s) => stmt(s.sql, s.args || [], s.wantRows !== false)),
    stmt('COMMIT', [], false),
    { type: 'close' },
  ]
  const { results } = await tursoCall(requests)
  const outputs = []
  for (let i = 0; i < statements.length; i++) {
    const raw = results[i + 1]
    if (!raw || raw.type !== 'ok') {
      throw new Error(raw?.error?.message || 'Turso transaction failed')
    }
    outputs.push(decodeResult(raw.response?.result))
  }
  return outputs
}

const query = (sql, args = []) => execute(sql, args).then((r) => r.rows)

/* -------------------------------------------------------------------------- */
/* helpers                                                                    */
/* -------------------------------------------------------------------------- */

function nowIso() { return new Date().toISOString() }
function eq(a, b) { return String(a || '') === String(b || '') }
function intOf(value, fallback = 0) {
  const n = Number(value)
  return Number.isFinite(n) ? Math.trunc(n) : fallback
}
function numOf(value, fallback = 0) {
  const n = Number(value)
  return Number.isFinite(n) ? n : fallback
}
function intParam(value, fallback, min, max) {
  if (value === null || value === undefined || value === '') return fallback
  const parsed = Number(value)
  if (!Number.isFinite(parsed)) return fallback
  return Math.min(max, Math.max(min, Math.trunc(parsed)))
}
function clean(str, max) {
  const text = String(str ?? '').trim()
  return text.length > max ? text.slice(0, max) : text
}
function normalizeDate(value) {
  const ms = Date.parse(value || '')
  return Number.isFinite(ms) ? new Date(ms).toISOString() : null
}
function maskToken(raw) {
  const text = String(raw || '')
  if (text.length <= 12) return text ? `${text.slice(0, 4)}...` : ''
  return `${text.slice(0, 8)}${'•'.repeat(14)}${text.slice(-4)}`
}
function rowIdFor(login) {
  const key = String(login || '').trim().toLowerCase()
  const base = key.replace(/[^a-z0-9_.-]/g, '-')
  if (base.length <= 36 && /^[a-z0-9]/.test(base)) return base
  return `gh-${crypto.createHash('sha1').update(key).digest('hex').slice(0, 32)}`
}
function sha256(text) {
  return crypto.createHash('sha256').update(String(text)).digest('hex')
}
function newId(prefix) {
  return `${prefix}_${crypto.randomBytes(12).toString('hex')}`
}

function parseJson(body) {
  if (!body || !body.trim()) return {}
  try {
    const data = JSON.parse(body)
    return data && typeof data === 'object' ? data : {}
  } catch {
    return {}
  }
}

function hashPassword(password) {
  const salt = crypto.randomBytes(16).toString('hex')
  const hash = crypto.scryptSync(password, salt, 64).toString('hex')
  return `scrypt$${salt}$${hash}`
}

function verifyPassword(password, stored) {
  if (!stored || !stored.startsWith('scrypt$')) return false
  const [, salt, hash] = stored.split('$')
  if (!salt || !hash) return false
  const actual = crypto.scryptSync(password, salt, 64)
  const expected = Buffer.from(hash, 'hex')
  return actual.length === expected.length && crypto.timingSafeEqual(actual, expected)
}

function userDto(u) {
  let labels = []
  try { labels = JSON.parse(u.labels || '[]') } catch { /* ignore */ }
  return {
    id: u.id,
    email: u.email || '',
    name: u.name || '',
    labels: Array.isArray(labels) ? labels : [],
    role: u.role || 'user',
    status: u.status || 'active',
    createdAt: u.createdAt || null,
  }
}

function tokenDto(t, reveal = false) {
  const dto = {
    $id: t.id,
    id: t.id,
    userId: t.userId,
    maskedValue: t.maskedValue || maskToken(t.rawValue),
    provider: t.provider || 'GITHUB',
    note: t.note ?? null,
    status: t.status,
    rewardAmount: numOf(t.rewardAmount, 0),
    addedAt: t.addedAt || t.createdAt,
    submittedDate: t.submittedDate || null,
    tokenFingerprint: t.tokenFingerprint || null,
    githubUsername: t.githubUsername || null,
    githubName: t.githubName || null,
    githubEmail: t.githubEmail || null,
    verifyAfter: t.verifyAfter || null,
    verifiedAt: t.verifiedAt || null,
    failureReason: t.failureReason || null,
    $createdAt: t.createdAt,
    $updatedAt: t.updatedAt,
    lastCheckedAt: t.lastCheckedAt || null,
  }
  if (reveal) dto.rawValue = t.rawValue || null
  return dto
}

function balanceDto(b) {
  return {
    userId: b.userId,
    available: numOf(b.available),
    totalEarned: numOf(b.totalEarned),
    thisMonthEarned: numOf(b.thisMonthEarned),
    withdrawn: numOf(b.withdrawn),
    monthKey: b.monthKey || null,
    updatedAt: b.updatedAt || null,
  }
}

function txDto(t) {
  return {
    $id: t.id,
    id: t.id,
    userId: t.userId,
    type: t.type,
    amount: numOf(t.amount),
    title: t.title || '',
    timestamp: t.timestamp,
    tokenId: t.tokenId || null,
  }
}

function withdrawalDto(w) {
  return {
    $id: w.id,
    id: w.id,
    userId: w.userId,
    amount: numOf(w.amount),
    method: w.method || '',
    accountNumber: w.accountNumber || '',
    status: w.status,
    requestedAt: w.requestedAt || null,
    processedAt: w.processedAt || null,
    transactionId: w.transactionId || null,
    note: w.note || null,
  }
}

/* -------------------------------------------------------------------------- */
/* admin DTOs                                                                 */
/* -------------------------------------------------------------------------- */

function parseLabels(value) {
  try {
    const parsed = JSON.parse(value || '[]')
    if (Array.isArray(parsed)) return parsed.map((item) => String(item))
  } catch { /* ignore */ }
  return []
}

function adminUserDto(u) {
  const blocked = !!(u.status && u.status !== 'active')
  const labels = parseLabels(u.labels)
  return {
    id: u.id,
    name: u.name || '',
    email: u.email || '',
    phone: '',
    status: blocked ? 'blocked' : 'active',
    blocked,
    labels,
    role: u.role || 'user',
    registration: u.createdAt || null,
    accessedAt: u.updatedAt || null,
    emailVerification: !blocked,
    hasPassword: !!(u.passwordHash && u.passwordHash !== ''),
  }
}

function adminTokenDto(t, reveal = false) {
  return {
    id: t.id,
    userId: t.userId,
    maskedValue: t.maskedValue || '',
    rawValue: reveal ? (t.rawValue || null) : null,
    provider: t.provider || 'GITHUB',
    note: t.note || null,
    status: t.status || 'INVALID',
    rewardAmount: numOf(t.rewardAmount),
    addedAt: t.addedAt || null,
    submittedDate: t.submittedDate || null,
    githubUsername: t.githubUsername || null,
    githubName: t.githubName || null,
    verifyAfter: t.verifyAfter || null,
    verifiedAt: t.verifiedAt || null,
    failureReason: t.failureReason || null,
  }
}

function adminTransactionDto(t) {
  return {
    id: t.id,
    userId: t.userId,
    type: t.type || '',
    amount: numOf(t.amount),
    title: t.title || 'Transaction',
    tokenId: t.tokenId || null,
    timestamp: t.timestamp || null,
  }
}

function adminGithubDto(a) {
  let scopes = []
  const raw = String(a.scopes || '').trim()
  if (raw) {
    try {
      const parsed = JSON.parse(raw)
      if (Array.isArray(parsed)) scopes = parsed.map((item) => String(item))
      else scopes = raw.split(',').map((item) => item.trim()).filter(Boolean)
    } catch {
      scopes = raw.split(',').map((item) => item.trim()).filter(Boolean)
    }
  }
  return {
    id: a.id,
    login: a.login || '',
    name: a.name || null,
    avatarUrl: a.avatarUrl || null,
    email: a.email || null,
    publicRepos: intOf(a.publicRepos, 0),
    scopes,
    firstVerifiedAt: a.firstVerifiedAt || null,
    lastVerifiedAt: a.lastVerifiedAt || null,
    tokenId: a.tokenId || null,
    tokenExpiresAt: a.tokenExpiresAt || null,
  }
}

function emptyBalanceDto() {
  return {
    available: 0,
    totalEarned: 0,
    thisMonthEarned: 0,
    withdrawn: 0,
    monthKey: null,
    updatedAt: null,
  }
}

function adminBalanceDto(b) {
  if (!b) return emptyBalanceDto()
  return {
    available: numOf(b.available),
    totalEarned: numOf(b.totalEarned),
    thisMonthEarned: numOf(b.thisMonthEarned),
    withdrawn: numOf(b.withdrawn),
    monthKey: b.monthKey || null,
    updatedAt: b.updatedAt || null,
  }
}

async function summarizeAdminUsers(users) {
  if (!users.length) return []
  const ids = users.map((u) => u.id)
  const placeholders = ids.map(() => '?').join(',')
  const [balances, tokens, accounts] = await Promise.all([
    query(`SELECT * FROM balances WHERE userId IN (${placeholders})`, ids),
    query(`SELECT userId, status, verifyAfter FROM tokens WHERE userId IN (${placeholders})`, ids),
    query(
      `SELECT ownerUserId, login, name, lastVerifiedAt FROM github_accounts
       WHERE ownerUserId IN (${placeholders})
       ORDER BY lastVerifiedAt DESC`,
      ids,
    ),
  ])
  const balancesBy = new Map(balances.map((b) => [b.userId, b]))
  const tokensBy = new Map()
  for (const token of tokens) {
    if (!tokensBy.has(token.userId)) tokensBy.set(token.userId, [])
    tokensBy.get(token.userId).push(token)
  }
  const accountsBy = new Map()
  for (const account of accounts) {
    if (!accountsBy.has(account.ownerUserId)) accountsBy.set(account.ownerUserId, [])
    accountsBy.get(account.ownerUserId).push(account)
  }
  const now = Date.now()
  return users.map((user) => {
    const counts = { total: 0, valid: 0, pending: 0, invalid: 0 }
    let pendingDue = 0
    for (const token of tokensBy.get(user.id) || []) {
      counts.total += 1
      if (token.status === 'VALID') counts.valid += 1
      else if (token.status === 'PENDING') {
        counts.pending += 1
        const deadline = Date.parse(token.verifyAfter || '')
        if (Number.isFinite(deadline) && deadline <= now) pendingDue += 1
      } else {
        counts.invalid += 1
      }
    }
    const github = accountsBy.get(user.id) || []
    return {
      ...adminUserDto(user),
      tokens: counts,
      balance: adminBalanceDto(balancesBy.get(user.id)),
      githubLogin: github[0]?.login || null,
      githubName: github[0]?.name || null,
      githubCount: github.length,
      pendingDue,
    }
  })
}

function adminConfigDocument(row) {
  return {
    id: row.id,
    key: row.key,
    dailyTokenTarget: row.dailyTokenTarget === undefined ? null : row.dailyTokenTarget,
    rewardPerToken: row.rewardPerToken === undefined ? null : row.rewardPerToken,
    locked: row.locked === null || row.locked === undefined ? null : !!Number(row.locked),
    message: row.message ?? null,
    reason: row.reason ?? null,
    minSupportedVersionCode: row.minSupportedVersionCode ?? null,
    latestVersionCode: row.latestVersionCode ?? null,
    updateUrl: row.updateUrl ?? null,
    updatedAt: row.updatedAt || null,
  }
}

function accountDto(a) {
  let scopes = []
  try {
    const raw = String(a.scopes || '').trim()
    if (raw.startsWith('[')) {
      const parsed = JSON.parse(raw)
      if (Array.isArray(parsed)) scopes = parsed.map((x) => String(x))
    } else if (raw) {
      scopes = raw.split(',').map((x) => x.trim()).filter(Boolean)
    }
  } catch { /* ignore malformed scope list */ }
  return {
    id: a.id,
    userId: a.ownerUserId || a.userId || '',
    login: a.login || '',
    name: a.name || null,
    avatarUrl: a.avatarUrl || null,
    email: a.email || null,
    publicRepos: intOf(a.publicRepos, 0),
    scopes,
    firstVerifiedAt: a.firstVerifiedAt || null,
    lastVerifiedAt: a.lastVerifiedAt || null,
    tokenId: a.tokenId || null,
    tokenExpiresAt: a.tokenExpiresAt || null,
    status: a.status || 'inactive',
    quota: a.quota || 'no',
  }
}

/* -------------------------------------------------------------------------- */
/* GitHub verification                                                        */
/* -------------------------------------------------------------------------- */

async function verifyGitHubToken(raw, { allowRateLimitSkip = false } = {}) {
  if (!raw || typeof raw !== 'string') {
    return { ok: false, reason: 'No token value.' }
  }
  let res
  try {
    res = await fetch(`${GITHUB_API_BASE}/user`, {
      headers: {
        Authorization: `Bearer ${raw}`,
        Accept: 'application/vnd.github+json',
        'User-Agent': 'GitToken-API',
        'X-GitHub-Api-Version': '2022-11-28',
      },
      signal: AbortSignal.timeout(20000),
    })
  } catch (e) {
    return { ok: false, transient: true, reason: `Could not reach GitHub: ${e.message}` }
  }
  if (res.status === 401) {
    return { ok: false, reason: 'GitHub rejected the token (401 Unauthorized). It may have been revoked.' }
  }
  if (res.status === 403) {
    const text = await res.text().catch(() => '')
    const remaining = res.headers.get('x-ratelimit-remaining')
    const rateLimited = remaining === '0' || /rate limit|secondary/i.test(text)
    if (allowRateLimitSkip && rateLimited) {
      return { ok: false, transient: true, rateLimited: true, reason: 'GitHub rate limited' }
    }
    const suspended = /suspend|blocked|disabled/i.test(text)
    return {
      ok: false,
      suspended,
      reason: suspended
        ? 'GitHub account is suspended or blocked (403).'
        : 'GitHub refused the request (403 Forbidden). The account may be suspended or rate limited.',
    }
  }
  if (!res.ok) {
    return { ok: false, transient: res.status >= 500, reason: `GitHub returned ${res.status} while checking the account.` }
  }
  const user = await res.json().catch(() => null)
  if (!user || !user.login) {
    return { ok: false, reason: 'GitHub returned no account.' }
  }
  const expiresHeader = res.headers.get('github-authentication-token-expiration')
  let tokenExpiresAt = null
  if (expiresHeader) {
    const ms = Date.parse(expiresHeader)
    if (Number.isFinite(ms) && ms <= Date.now()) {
      return { ok: false, reason: 'The token has expired.' }
    }
    if (Number.isFinite(ms)) tokenExpiresAt = new Date(ms).toISOString()
  }
  return {
    ok: true,
    login: String(user.login),
    email: user.email ? String(user.email) : null,
    name: user.name ? String(user.name) : null,
    tokenExpiresAt,
  }
}

/* -------------------------------------------------------------------------- */
/* ledger / pool mirror                                                       */
/* -------------------------------------------------------------------------- */

function monthKeyOf(value) {
  const d = new Date(value || Date.now())
  return Number.isFinite(d.getTime()) ? d.toISOString().slice(0, 7) : new Date().toISOString().slice(0, 7)
}

async function refreshBalance(userId) {
  const rows = await query('SELECT type, amount, timestamp FROM transactions WHERE userId = ?', [userId])
  const currentMonth = monthKeyOf(Date.now())
  let totalEarned = 0
  let withdrawn = 0
  let thisMonthEarned = 0
  for (const tx of rows) {
    const amount = numOf(tx.amount)
    if (tx.type === 'TOKEN_VERIFIED') {
      totalEarned += amount
      if (monthKeyOf(tx.timestamp) === currentMonth) thisMonthEarned += amount
    } else if (tx.type === 'WITHDRAWAL') {
      withdrawn += amount
    }
  }
  const data = {
    userId,
    available: Math.max(0, Math.round((totalEarned - withdrawn) * 100) / 100),
    totalEarned: Math.round(totalEarned * 100) / 100,
    thisMonthEarned: Math.round(thisMonthEarned * 100) / 100,
    withdrawn: Math.round(withdrawn * 100) / 100,
    monthKey: currentMonth,
    updatedAt: nowIso(),
  }
  await execute(
    `INSERT INTO balances (userId, available, totalEarned, thisMonthEarned, withdrawn, monthKey, updatedAt)
     VALUES (?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(userId) DO UPDATE SET
       available = excluded.available,
       totalEarned = excluded.totalEarned,
       thisMonthEarned = excluded.thisMonthEarned,
       withdrawn = excluded.withdrawn,
       monthKey = excluded.monthKey,
       updatedAt = excluded.updatedAt`,
    [data.userId, data.available, data.totalEarned, data.thisMonthEarned, data.withdrawn, data.monthKey, data.updatedAt],
    false,
  )
  return data
}

async function readReward() {
  try {
    const rows = await query("SELECT rewardPerToken FROM app_config WHERE key = 'tokens' LIMIT 1")
    const value = Number(rows[0]?.rewardPerToken)
    if (Number.isFinite(value) && value >= 0.5 && value <= 1000) return value
  } catch { /* default */ }
  return DEFAULT_REWARD
}

async function mirrorPoolAccount(token, { pendingOnly = false } = {}) {
  const raw = String(token.rawValue || '').trim()
  const login = String(token.githubUsername || '').trim()
  if (!raw || !login) return null
  const id = rowIdFor(login)
  const uploadIso = normalizeDate(token.addedAt) || normalizeDate(token.createdAt) || nowIso()
  const first = normalizeDate(token.verifiedAt) || uploadIso
  const last = normalizeDate(token.lastCheckedAt) || normalizeDate(token.verifiedAt) || uploadIso
  if (pendingOnly) {
    // Pending tokens are usable by KM immediately; the 12-hour GitHub review
    // still runs later and moves the token to VALID or INVALID.
    await execute(
      `INSERT INTO github_accounts
         (id, userId, login, name, tokenId, token, firstVerifiedAt, lastVerifiedAt,
          status, quota, resetAt, claimedBy, claimedAt, lastRunAt, lastResult,
          autoReleaseAt, ownerUserId, updatedAt)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'inactive', 'yes', NULL, '', NULL, NULL, ?, NULL, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         userId = excluded.userId,
         login = excluded.login,
         name = COALESCE(excluded.name, github_accounts.name),
         tokenId = excluded.tokenId,
         token = excluded.token,
         ownerUserId = COALESCE(excluded.ownerUserId, github_accounts.ownerUserId),
         quota = CASE WHEN github_accounts.status = 'inactive'
                       AND github_accounts.lastResult LIKE 'pending token:%'
                      THEN 'yes' ELSE github_accounts.quota END,
         resetAt = CASE WHEN github_accounts.status = 'inactive'
                         AND github_accounts.lastResult LIKE 'pending token:%'
                        THEN NULL ELSE github_accounts.resetAt END,
         lastResult = CASE WHEN github_accounts.status = 'inactive'
                            AND github_accounts.lastResult LIKE 'pending token:%'
                           THEN excluded.lastResult ELSE github_accounts.lastResult END,
         updatedAt = excluded.updatedAt`,
      [
        id, login, login, token.githubName || null, token.id, raw,
        uploadIso, uploadIso, PENDING_POOL_NOTE, token.userId || null, nowIso(),
      ],
      false,
    )
    return id
  }
  await execute(
    `INSERT INTO github_accounts
       (id, userId, login, name, tokenId, token, tokenExpiresAt, firstVerifiedAt,
        lastVerifiedAt, status, quota, resetAt, claimedBy, claimedAt, lastRunAt,
        lastResult, autoReleaseAt, ownerUserId, updatedAt)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'inactive', 'yes', NULL, '', NULL, NULL, '', NULL, ?, ?)
     ON CONFLICT(id) DO UPDATE SET
       userId = excluded.userId,
       login = excluded.login,
       name = COALESCE(excluded.name, github_accounts.name),
       tokenId = excluded.tokenId,
       token = excluded.token,
       tokenExpiresAt = COALESCE(excluded.tokenExpiresAt, github_accounts.tokenExpiresAt),
       lastVerifiedAt = excluded.lastVerifiedAt,
       ownerUserId = COALESCE(excluded.ownerUserId, github_accounts.ownerUserId),
       updatedAt = excluded.updatedAt`,
    [
      id, login, login, token.githubName || null, token.id, raw,
      normalizeDate(token.tokenExpiresAt), first, last,
      token.userId || null, nowIso(),
    ],
    false,
  )
  return id
}

async function suspendPoolForToken(token, reason) {
  const login = String(token.githubUsername || '').trim()
  if (!login) return
  const id = rowIdFor(login)
  await execute(
    `UPDATE github_accounts
     SET status = 'suspend',
         claimedBy = '',
         claimedAt = NULL,
         autoReleaseAt = NULL,
         lastResult = ?,
         updatedAt = ?
     WHERE id = ? AND (tokenId IS NULL OR tokenId = ?)`,
    [clean(reason || 'token rejected', 400), nowIso(), id, token.id],
    false,
  )
}

async function recordOutbox(event, tokenId, payload) {
  try {
    await execute(
      'INSERT INTO sync_outbox (event, tokenId, payload, createdAt) VALUES (?, ?, ?, ?)',
      [event, tokenId || null, JSON.stringify(payload || {}), nowIso()],
      false,
    )
  } catch { /* outbox is best effort in the standalone server */ }
}

/* -------------------------------------------------------------------------- */
/* background worker                                                          */
/* -------------------------------------------------------------------------- */

let tickRunning = false

async function promoteHeldPendingRows() {
  const result = await execute(
    `UPDATE github_accounts
     SET quota = 'yes',
         resetAt = NULL,
         lastResult = ?,
         updatedAt = ?
     WHERE status = 'inactive'
       AND quota = 'no'
       AND lastResult LIKE 'pending token:%'`,
    [PENDING_POOL_NOTE, nowIso()],
    false,
  )
  return result.affected
}

async function processPendingPool() {
  // No 2-hour hold: any PENDING token without a pool row is mirrored at once.
  const pending = await query(
    `SELECT * FROM tokens
     WHERE status = 'PENDING'
       AND NOT EXISTS (SELECT 1 FROM github_accounts ga WHERE ga.tokenId = tokens.id)
     ORDER BY COALESCE(addedAt, createdAt) ASC LIMIT 30`,
  )
  let mirrored = 0
  for (const token of pending) {
    try {
      const id = await mirrorPoolAccount(token, { pendingOnly: true })
      if (id) mirrored += 1
    } catch (e) {
      console.error('pool sync failed', token.id, e.message)
    }
  }
  const promoted = await promoteHeldPendingRows()
  return { pending: pending.length, mirrored, promoted }
}

/**
 * KM writes `status = 'suspend'` straight into github_accounts when it sees a
 * suspended GitHub account. Mirror that decision back into the user's token
 * immediately (INVALID + credit reversal + balance rebuild) so the client app
 * shows the rejection on its next poll.
 */
async function syncPoolSuspensions(userId = null) {
  let sql = `SELECT a.id AS poolId, a.login AS poolLogin, a.tokenId AS poolTokenId,
                    a.lastResult AS poolLastResult, t.*
             FROM github_accounts a
             JOIN tokens t ON t.id = a.tokenId
             WHERE a.status = 'suspend' AND t.status <> 'INVALID'`
  const args = []
  if (userId) {
    sql += ' AND t.userId = ?'
    args.push(userId)
  }
  sql += ' ORDER BY a.updatedAt ASC LIMIT 100'
  const rows = await query(sql, args)
  let processed = 0
  for (const row of rows) {
    const rawReason = String(row.poolLastResult || '').trim()
    const reason = /suspend|block/i.test(rawReason)
      ? clean(rawReason, 256)
      : `GitHub account suspended (${clean(rawReason || 'pool row marked suspend', 200)})`
    try {
      await rejectTokenRow(row, reason, { reverseCredits: row.status === 'VALID' })
      processed += 1
    } catch (e) {
      console.error('pool suspension sync failed', row.id, e.message)
    }
  }
  return { processed }
}

async function processAutoRelease() {
  const now = nowIso()
  const result = await execute(
    `UPDATE github_accounts
     SET status = 'inactive',
         claimedBy = '',
         claimedAt = NULL,
         autoReleaseAt = NULL,
         lastResult = 'auto-released after 70 min (server timer)',
         updatedAt = ?
     WHERE status = 'active'
       AND autoReleaseAt IS NOT NULL
       AND autoReleaseAt <= ?`,
    [now, now],
    false,
  )
  return { released: result.affected }
}

/* -------------------------------------------------------------------------- */
/* event-driven jobs (no periodic polling loop)                               */
/* -------------------------------------------------------------------------- */

const schedulerEnabled = () => process.env.AUTO_TICK !== '0'
const reviewTimers = new Map()
const recheckTimers = new Map()
const releaseTimers = new Map()
const busyTokenIds = new Set()

function scheduleTimeout(ms, fn) {
  const delay = Math.max(0, Math.min(Number(ms) || 0, 2147483647))
  const timer = setTimeout(fn, delay)
  timer.unref?.()
  return timer
}

function clearJob(map, key) {
  const timer = map.get(key)
  if (timer) {
    clearTimeout(timer)
    map.delete(key)
  }
}

function scheduleReviewTimer(token, delayOverride = null) {
  if (!schedulerEnabled() || !token || token.status !== 'PENDING') return
  clearJob(reviewTimers, token.id)
  const fallbackBase = Date.parse(token.createdAt || token.addedAt || '') || Date.now()
  const dueMs = delayOverride !== null
    ? Date.now() + delayOverride
    : (Date.parse(token.verifyAfter || '') || (fallbackBase + REVIEW_DELAY_MS))
  const timer = scheduleTimeout(dueMs - Date.now(), () => {
    reviewTimers.delete(token.id)
    processReviewById(token.id).catch((e) => console.error('review failed', token.id, e.message))
  })
  reviewTimers.set(token.id, timer)
}

function scheduleRecheckTimer(token, delayOverride = null) {
  if (!schedulerEnabled() || !token || token.status !== 'VALID' || !token.rawValue) return
  clearJob(recheckTimers, token.id)
  const baseMs = Date.parse(token.lastCheckedAt || '')
    || Date.parse(token.verifiedAt || '')
    || Date.parse(token.createdAt || '')
    || Date.now()
  const delay = delayOverride !== null ? delayOverride : (baseMs + RECHECK_AFTER_MS - Date.now())
  const timer = scheduleTimeout(delay, () => {
    recheckTimers.delete(token.id)
    processRecheckById(token.id).catch((e) => console.error('recheck failed', token.id, e.message))
  })
  recheckTimers.set(token.id, timer)
}

function scheduleReleaseTimer(id, releaseAt) {
  if (!schedulerEnabled() || !id) return
  clearJob(releaseTimers, id)
  const ms = typeof releaseAt === 'number' ? releaseAt : Date.parse(String(releaseAt || ''))
  if (!Number.isFinite(ms)) return
  const timer = scheduleTimeout(ms - Date.now(), () => {
    releaseTimers.delete(id)
    releasePoolRowById(id).catch((e) => console.error('release timer failed', id, e.message))
  })
  releaseTimers.set(id, timer)
}

async function releasePoolRowById(id) {
  const now = nowIso()
  const result = await execute(
    `UPDATE github_accounts
     SET status = 'inactive',
         claimedBy = '',
         claimedAt = NULL,
         autoReleaseAt = NULL,
         lastResult = 'auto-released after 70 min (server timer)',
         updatedAt = ?
     WHERE id = ?
       AND status = 'active'
       AND autoReleaseAt IS NOT NULL
       AND autoReleaseAt <= ?`,
    [now, id, now],
    false,
  )
  return result.affected
}

async function processReviewById(id) {
  if (busyTokenIds.has(id)) return
  busyTokenIds.add(id)
  try {
    const rows = await query(
      "SELECT * FROM tokens WHERE id = ? AND status = 'PENDING' LIMIT 1",
      [id],
    )
    if (rows.length === 0) return
    const token = rows[0]
    const result = await reviewToken(token)
    if (result.outcome === 'transient') {
      // GitHub unreachable/rate limited: try again in 10 minutes.
      scheduleReviewTimer(token, 10 * 60 * 1000)
    }
  } finally {
    busyTokenIds.delete(id)
  }
}

async function processRecheckById(id) {
  if (busyTokenIds.has(id)) return
  busyTokenIds.add(id)
  try {
    const rows = await query(
      "SELECT * FROM tokens WHERE id = ? AND status = 'VALID' LIMIT 1",
      [id],
    )
    if (rows.length === 0) return
    const token = rows[0]
    const result = await recheckToken(token)
    if (result.outcome === 'transient' || result.outcome === 'skipped') {
      scheduleRecheckTimer(token, 15 * 60 * 1000)
    }
  } finally {
    busyTokenIds.delete(id)
  }
}

async function initEventScheduler() {
  if (!schedulerEnabled()) return
  try {
    await processPendingPool()
    const pending = await query("SELECT * FROM tokens WHERE status = 'PENDING'")
    for (const token of pending) scheduleReviewTimer(token)

    const valid = await query(
      "SELECT * FROM tokens WHERE status = 'VALID' AND rawValue IS NOT NULL AND rawValue <> ''",
    )
    let overdueIndex = 0
    for (const token of valid) {
      const baseMs = Date.parse(token.lastCheckedAt || '')
        || Date.parse(token.verifiedAt || '')
        || Date.parse(token.createdAt || '')
        || Date.now()
      const dueMs = baseMs + RECHECK_AFTER_MS
      if (dueMs <= Date.now()) {
        // Spread already-overdue rows (e.g. a restart) instead of bursting GitHub.
        scheduleRecheckTimer(token, overdueIndex * 1500)
        overdueIndex += 1
      } else {
        scheduleRecheckTimer(token)
      }
    }

    const active = await query(
      "SELECT id, autoReleaseAt FROM github_accounts WHERE status = 'active' AND autoReleaseAt IS NOT NULL",
    )
    for (const row of active) scheduleReleaseTimer(row.id, row.autoReleaseAt)

    console.log(
      `event scheduler ready: pending=${pending.length} valid=${valid.length} activeTimers=${active.length}`,
    )
  } catch (e) {
    console.error('event scheduler init failed', e.message)
  }
}

async function approveTokenRow(token, { reward = null, reason = 'Approved' } = {}) {
  const amount = reward === null ? await readReward() : numOf(reward, await readReward())
  const now = nowIso()
  await transaction([
    {
      sql: `INSERT INTO transactions (id, userId, type, amount, title, timestamp, tokenId, createdAt, updatedAt)
            VALUES (?, ?, 'TOKEN_VERIFIED', ?, 'Token Verified', ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET amount = excluded.amount, timestamp = excluded.timestamp, updatedAt = excluded.updatedAt`,
      args: [`tx_${token.id}`, token.userId, amount, now, token.id, now, now],
      wantRows: false,
    },
    {
      sql: `UPDATE tokens
            SET status = 'VALID', rewardAmount = ?, verifiedAt = ?, failureReason = NULL,
                lastCheckedAt = ?, updatedAt = ?
            WHERE id = ?`,
      args: [amount, now, now, now, token.id],
      wantRows: false,
    },
  ])
  await refreshBalance(token.userId)
  const updated = { ...token, status: 'VALID', rewardAmount: amount, verifiedAt: now, failureReason: null, lastCheckedAt: now }
  await mirrorPoolAccount(updated)
  await recordOutbox('token-valid', token.id, { tokenId: token.id, userId: token.userId, login: token.githubUsername, reward: amount, reason })
  clearJob(reviewTimers, token.id)
  scheduleRecheckTimer(updated, RECHECK_AFTER_MS)
  return { amount, token: updated }
}

async function rejectTokenRow(token, reason, { reverseCredits = false } = {}) {
  const now = nowIso()
  const note = clean(reason || 'Token rejected', 256)
  if (reverseCredits) {
    await execute(
      "DELETE FROM transactions WHERE tokenId = ? AND type = 'TOKEN_VERIFIED'",
      [token.id],
      false,
    )
    await execute(
      `UPDATE tokens
       SET status = 'INVALID', rewardAmount = 0, verifiedAt = ?, failureReason = ?,
           lastCheckedAt = ?, updatedAt = ?
       WHERE id = ?`,
      [now, note, now, now, token.id],
      false,
    )
    await refreshBalance(token.userId)
  } else {
    await execute(
      `UPDATE tokens
       SET status = 'INVALID', rewardAmount = 0, verifiedAt = ?, failureReason = ?,
           lastCheckedAt = ?, updatedAt = ?
       WHERE id = ?`,
      [now, note, now, now, token.id],
      false,
    )
  }
  await suspendPoolForToken(token, note)
  await recordOutbox('token-invalid', token.id, { tokenId: token.id, userId: token.userId, login: token.githubUsername, reason: note })
  clearJob(reviewTimers, token.id)
  clearJob(recheckTimers, token.id)
  if (token.githubUsername) clearJob(releaseTimers, rowIdFor(token.githubUsername))
  return { ...token, status: 'INVALID', rewardAmount: 0, verifiedAt: now, failureReason: note, lastCheckedAt: now }
}

async function reviewToken(token) {
  const verdict = await verifyGitHubToken(token.rawValue)
  if (verdict.transient) return { outcome: 'transient' }
  if (!verdict.ok) {
    await rejectTokenRow(token, verdict.reason || 'GitHub rejected the token.')
    return { outcome: 'rejected' }
  }
  if (token.githubUsername && verdict.login.toLowerCase() !== String(token.githubUsername).toLowerCase()) {
    await rejectTokenRow(token, `The token now belongs to @${verdict.login}, not @${token.githubUsername}.`)
    return { outcome: 'rejected' }
  }
  const conflict = await query(
    `SELECT id, userId FROM tokens
     WHERE id <> ? AND status <> 'INVALID'
       AND (lower(githubUsername) = lower(?) OR (githubEmail IS NOT NULL AND ? IS NOT NULL AND lower(githubEmail) = lower(?)))
     LIMIT 1`,
    [token.id, verdict.login, verdict.email, verdict.email],
  )
  if (conflict.length > 0) {
    await rejectTokenRow(token, `@${verdict.login} or its email is already registered to another token.`)
    return { outcome: 'rejected' }
  }
  const merged = {
    ...token,
    githubUsername: verdict.login,
    githubName: verdict.name || token.githubName || null,
    githubEmail: verdict.email || token.githubEmail || null,
    tokenExpiresAt: verdict.tokenExpiresAt || null,
  }
  const out = await approveTokenRow(merged)
  return { outcome: 'approved', token: out.token }
}

async function recheckToken(token) {
  const verdict = await verifyGitHubToken(token.rawValue, { allowRateLimitSkip: true })
  if (verdict.transient) return { outcome: 'transient' }
  if (!verdict.ok) {
    if (verdict.suspended || /401|revoked|expired/i.test(verdict.reason || '')) {
      await rejectTokenRow(token, verdict.reason || 'GitHub account suspended.', { reverseCredits: true })
      return { outcome: 'rejected' }
    }
    return { outcome: 'skipped' }
  }
  if (token.githubUsername && verdict.login.toLowerCase() !== String(token.githubUsername).toLowerCase()) {
    await rejectTokenRow(token, `The token now belongs to @${verdict.login}, not @${token.githubUsername}.`, { reverseCredits: true })
    return { outcome: 'rejected' }
  }
  const now = nowIso()
  await execute(
    `UPDATE tokens SET lastCheckedAt = ?, updatedAt = ? WHERE id = ? AND status = 'VALID'`,
    [now, now, token.id],
    false,
  )
  const updated = { ...token, lastCheckedAt: now }
  scheduleRecheckTimer(updated, RECHECK_AFTER_MS)
  return { outcome: 'checked', token: updated }
}

async function processDueReviews() {
  const now = nowIso()
  const due = await query(
    `SELECT * FROM tokens
     WHERE status = 'PENDING'
       AND (verifyAfter IS NULL OR verifyAfter <= ?)
     ORDER BY COALESCE(verifyAfter, createdAt) ASC LIMIT 20`,
    [now],
  )
  const tally = { approved: 0, rejected: 0, skipped: 0, transient: 0 }
  for (const token of due) {
    if (busyTokenIds.has(token.id)) {
      tally.skipped += 1
      continue
    }
    busyTokenIds.add(token.id)
    try {
      const result = await reviewToken(token)
      if (result.outcome === 'transient') {
        tally.transient += 1
        scheduleReviewTimer(token, 10 * 60 * 1000)
      } else if (result.outcome === 'approved') {
        tally.approved += 1
      } else {
        tally.rejected += 1
      }
    } finally {
      busyTokenIds.delete(token.id)
    }
  }
  return { due: due.length, ...tally }
}

async function processRechecks() {
  const cutoff = new Date(Date.now() - RECHECK_AFTER_MS).toISOString()
  const valid = await query(
    `SELECT * FROM tokens
     WHERE status = 'VALID'
       AND (lastCheckedAt IS NULL OR lastCheckedAt <= ?)
       AND rawValue IS NOT NULL AND rawValue <> ''
     ORDER BY COALESCE(lastCheckedAt, verifiedAt, createdAt) ASC LIMIT 12`,
    [cutoff],
  )
  const tally = { checked: 0, rejected: 0, skipped: 0 }
  for (const token of valid) {
    if (busyTokenIds.has(token.id)) {
      tally.skipped += 1
      continue
    }
    busyTokenIds.add(token.id)
    try {
      const result = await recheckToken(token)
      if (result.outcome === 'checked') tally.checked += 1
      else if (result.outcome === 'rejected') tally.rejected += 1
      else {
        tally.skipped += 1
        scheduleRecheckTimer(token, 15 * 60 * 1000)
      }
    } finally {
      busyTokenIds.delete(token.id)
    }
  }
  return { eligible: valid.length, ...tally }
}

async function runTick() {
  if (tickRunning) return { skipped: true }
  tickRunning = true
  try {
    const pool = await processPendingPool()
    const reviews = await processDueReviews()
    const rechecks = await processRechecks()
    const releases = await processAutoRelease()
    return { ok: true, pool, reviews, rechecks, releases }
  } finally {
    tickRunning = false
  }
}

/* -------------------------------------------------------------------------- */
/* HTTP server                                                                */
/* -------------------------------------------------------------------------- */

function send(res, status, data) {
  const body = JSON.stringify(data)
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store',
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'content-type, authorization, x-cron-secret, x-fleet-secret',
    'Access-Control-Allow-Methods': 'GET, POST, PATCH, DELETE, OPTIONS',
  })
  res.end(body)
}

function fail(res, status, message, code, details) {
  const payload = { ok: false, error: message }
  if (code) payload.code = code
  if (details) payload.details = details
  return send(res, status, payload)
}

function serveDownload(res, rawName) {
  const dir = path.join(__dirname, 'downloads')
  const name = String(rawName || '')
  if (!name || name !== path.basename(name) || name.startsWith('.')) {
    return fail(res, 404, 'Not found')
  }
  const file = path.join(dir, name)
  if (!file.startsWith(dir + path.sep)) return fail(res, 404, 'Not found')
  let stat
  try { stat = fs.statSync(file) } catch { return fail(res, 404, 'Not found') }
  if (!stat.isFile()) return fail(res, 404, 'Not found')
  const contentType = name.toLowerCase().endsWith('.apk')
    ? 'application/vnd.android.package-archive'
    : 'application/octet-stream'
  res.writeHead(200, {
    'Content-Type': contentType,
    'Content-Length': stat.size,
    'Content-Disposition': `attachment; filename="${name}"`,
    'Cache-Control': 'public, max-age=300',
    'Access-Control-Allow-Origin': '*',
  })
  fs.createReadStream(file)
    .on('error', () => { try { res.destroy() } catch { /* ignore */ } })
    .pipe(res)
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0
    const chunks = []
    req.on('data', (chunk) => {
      size += chunk.length
      if (size > 1024 * 1024) {
        reject(new Error('request too large'))
        req.destroy()
        return
      }
      chunks.push(chunk)
    })
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')))
    req.on('error', reject)
  })
}

async function currentSession(req) {
  const header = String(req.headers.authorization || '')
  const token = header.toLowerCase().startsWith('bearer ') ? header.slice(7).trim() : ''
  if (!token) return null
  const rows = await query(
    `SELECT s.id AS sessionId, s.expiresAt, u.*
     FROM sessions s JOIN users u ON u.id = s.userId
     WHERE s.tokenHash = ? AND s.revokedAt IS NULL
     LIMIT 1`,
    [sha256(token)],
  )
  if (rows.length === 0) return null
  const row = rows[0]
  if (Date.parse(row.expiresAt) <= Date.now()) return null
  if (row.status && row.status !== 'active') return null
  return { user: row, sessionId: row.sessionId, token }
}

async function createSession(userId) {
  const token = crypto.randomBytes(32).toString('base64url')
  const now = nowIso()
  const expiresAt = new Date(Date.now() + SESSION_DAYS * 24 * 3600 * 1000).toISOString()
  await execute(
    'INSERT INTO sessions (id, userId, tokenHash, expiresAt, createdAt) VALUES (?, ?, ?, ?, ?)',
    [newId('sess'), userId, sha256(token), expiresAt, now],
    false,
  )
  return { token, expiresAt }
}

async function requireUser(req, res) {
  const session = await currentSession(req)
  if (!session) {
    fail(res, 401, 'Sign in first.')
    return null
  }
  return session
}

async function requireAdmin(req, res) {
  const session = await requireUser(req, res)
  if (!session) return null
  if (session.user.role !== 'admin') {
    fail(res, 403, 'This account is not an administrator.')
    return null
  }
  return session
}

async function handleRequest(req, res) {
  if (req.method === 'OPTIONS') {
    send(res, 204, {})
    return
  }
  const url = new URL(req.url || '/', 'http://localhost')
  const pathname = url.pathname.replace(/\/+$/, '') || '/'
  const method = req.method || 'GET'
  const body = method === 'GET' || method === 'HEAD' ? {} : parseJson(await readBody(req))

  if (method === 'GET' && pathname === '/health') {
    const users = await query('SELECT COUNT(*) AS n FROM users')
    const tokens = await query('SELECT COUNT(*) AS n FROM tokens')
    return send(res, 200, { ok: true, users: users[0].n, tokens: tokens[0].n, time: nowIso() })
  }

  if (method === 'GET' && pathname.startsWith('/downloads/')) {
    let rawName = ''
    try { rawName = decodeURIComponent(pathname.slice('/downloads/'.length)) } catch { /* invalid escape */ }
    return serveDownload(res, rawName)
  }

  if (method === 'POST' && pathname === '/v1/internal/tick') {
    if (CRON_SECRET && req.headers['x-cron-secret'] !== CRON_SECRET) {
      return fail(res, 401, 'Bad cron secret.')
    }
    return send(res, 200, await runTick())
  }

  if (method === 'POST' && pathname === '/v1/internal/fleet-release') {
    const provided = String(req.headers['x-fleet-secret'] || req.headers['x-cron-secret'] || '')
    if (!FLEET_SIGNAL_SECRET || provided !== FLEET_SIGNAL_SECRET) {
      return fail(res, 401, 'Bad fleet signal secret.', 'bad_secret')
    }
    const action = clean(body.action, 32)
    if (action !== 'codespace-started') {
      return fail(res, 400, 'Unknown fleet signal action.', 'invalid_action')
    }
    const id = clean(body.id, 128)
    if (!id) return fail(res, 400, 'Missing pool row id.', 'invalid_request')
    const rows = await query('SELECT * FROM github_accounts WHERE id = ? LIMIT 1', [id])
    if (rows.length === 0) return fail(res, 404, 'Pool row not found.', 'not_found')
    const row = rows[0]
    if (row.status !== 'active') {
      return fail(res, 409, `Pool row is ${row.status || 'unknown'}, not active.`, 'not_active')
    }
    const now = nowIso()
    const autoReleaseAt = new Date(Date.now() + AUTO_RELEASE_MS).toISOString()
    await execute(
      "UPDATE github_accounts SET autoReleaseAt = ?, updatedAt = ? WHERE id = ? AND status = 'active'",
      [autoReleaseAt, now, id],
      false,
    )
    scheduleReleaseTimer(id, autoReleaseAt)
    return send(res, 200, { ok: true, id, autoReleaseAt })
  }

  if (method === 'POST' && pathname === '/v1/auth/register') {
    const email = clean(body.email, 256).toLowerCase()
    const password = String(body.password || '')
    const name = clean(body.name, 128)
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) {
      return fail(res, 400, 'Enter a valid email address.', 'invalid_email')
    }
    if (password.length < 6) return fail(res, 400, 'Password must be at least 6 characters.', 'weak_password')
    const existing = await query('SELECT id FROM users WHERE lower(email) = ? LIMIT 1', [email])
    if (existing.length > 0) return fail(res, 409, 'That email is already registered.', 'email_taken')
    const id = newId('user')
    const now = nowIso()
    await execute(
      `INSERT INTO users (id, email, name, labels, role, status, passwordHash, createdAt, updatedAt)
       VALUES (?, ?, ?, '[]', 'user', 'active', ?, ?, ?)`,
      [id, email, name, hashPassword(password), now, now],
      false,
    )
    const session = await createSession(id)
    const user = (await query('SELECT * FROM users WHERE id = ?', [id]))[0]
    return send(res, 201, { ok: true, token: session.token, expiresAt: session.expiresAt, user: userDto(user) })
  }

  if (method === 'POST' && pathname === '/v1/auth/login') {
    const email = clean(body.email, 256).toLowerCase()
    const password = String(body.password || '')
    const rows = await query('SELECT * FROM users WHERE lower(email) = ? LIMIT 1', [email])
    const user = rows[0]
    if (!user || !verifyPassword(password, user.passwordHash)) {
      return fail(res, 401, 'Wrong email or password.', 'bad_credentials')
    }
    if (user.status !== 'active') return fail(res, 403, 'This account is blocked.', 'account_blocked')
    const session = await createSession(user.id)
    return send(res, 200, { ok: true, token: session.token, expiresAt: session.expiresAt, user: userDto(user) })
  }

  if (method === 'POST' && pathname === '/v1/auth/logout') {
    const session = await requireUser(req, res)
    if (!session) return
    await execute('UPDATE sessions SET revokedAt = ? WHERE id = ?', [nowIso(), session.sessionId], false)
    return send(res, 200, { ok: true })
  }

  if (method === 'GET' && pathname === '/v1/me') {
    const session = await requireUser(req, res)
    if (!session) return
    return send(res, 200, { ok: true, user: userDto(session.user) })
  }

  if (method === 'POST' && pathname === '/v1/auth/change-password') {
    const session = await requireUser(req, res)
    if (!session) return
    const oldPassword = String(body.oldPassword || '')
    const newPassword = String(body.newPassword || '')
    if (newPassword.length < 6) return fail(res, 400, 'Password must be at least 6 characters.', 'weak_password')
    if (!verifyPassword(oldPassword, session.user.passwordHash)) {
      return fail(res, 401, 'Current password is wrong.', 'wrong_password')
    }
    await execute('UPDATE users SET passwordHash = ?, updatedAt = ? WHERE id = ?', [hashPassword(newPassword), nowIso(), session.user.id], false)
    return send(res, 200, { ok: true })
  }

  if (method === 'GET' && pathname === '/v1/tokens') {
    const session = await requireUser(req, res)
    if (!session) return
    await syncPoolSuspensions(session.user.id)
    const rows = await query('SELECT * FROM tokens WHERE userId = ? ORDER BY createdAt DESC', [session.user.id])
    return send(res, 200, { ok: true, total: rows.length, tokens: rows.map((t) => tokenDto(t, true)) })
  }

  if (method === 'POST' && pathname === '/v1/tokens/precheck') {
    const session = await requireUser(req, res)
    if (!session) return
    const fingerprint = clean(body.fingerprint, 128).toLowerCase()
    if (!/^[a-f0-9]{64}$/.test(fingerprint)) {
      return fail(res, 400, 'A valid token fingerprint is required.', 'invalid_fingerprint')
    }
    const rows = await query('SELECT id FROM tokens WHERE tokenFingerprint = ? LIMIT 1', [fingerprint])
    return send(res, 200, {
      ok: true,
      exists: rows.length > 0,
      existingTokenId: rows[0]?.id || null,
    })
  }

  if (method === 'POST' && pathname === '/v1/tokens') {
    const session = await requireUser(req, res)
    if (!session) return
    const config = await query("SELECT locked FROM app_config WHERE key = 'add_token' LIMIT 1")
    if (config[0] && Number(config[0].locked) === 1) {
      return fail(res, 403, 'Adding tokens is temporarily locked.', 'add_locked')
    }
    const raw = String(body.token || '').trim()
    if (!raw || raw.length > 512) return fail(res, 400, 'Paste a GitHub token.', 'invalid_token')
    const note = clean(body.note, 256)
    const verdict = await verifyGitHubToken(raw)
    if (!verdict.ok) {
      return fail(
        res,
        verdict.transient ? 503 : 422,
        verdict.reason || 'The token was rejected.',
        verdict.suspended ? 'account_suspended' : verdict.transient ? 'github_unreachable' : 'token_rejected',
      )
    }
    const fingerprint = sha256(raw)
    const byFingerprint = await query('SELECT id FROM tokens WHERE tokenFingerprint = ? LIMIT 1', [fingerprint])
    if (byFingerprint.length > 0) {
      return fail(res, 409, 'This token has already been submitted.', 'duplicate_token', { existingTokenId: byFingerprint[0].id })
    }
    const byLogin = await query('SELECT id FROM tokens WHERE lower(githubUsername) = lower(?) LIMIT 1', [verdict.login])
    if (byLogin.length > 0) {
      return fail(res, 409, `@${verdict.login} already has a token on file.`, 'account_linked', { login: verdict.login })
    }
    if (verdict.email) {
      const byEmail = await query('SELECT id FROM tokens WHERE githubEmail IS NOT NULL AND lower(githubEmail) = lower(?) LIMIT 1', [verdict.email])
      if (byEmail.length > 0) {
        return fail(res, 409, `${verdict.email} is already registered to another account.`, 'email_linked', { email: verdict.email })
      }
    }
    const id = newId('tok')
    const now = nowIso()
    const verifyAfter = new Date(Date.now() + REVIEW_DELAY_MS).toISOString()
    await execute(
      `INSERT INTO tokens
         (id, userId, maskedValue, provider, note, status, rewardAmount, addedAt,
          submittedDate, tokenFingerprint, githubUsername, githubName, githubEmail,
          rawValue, verifyAfter, createdAt, updatedAt)
       VALUES (?, ?, ?, 'GITHUB', ?, 'PENDING', 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        id, session.user.id, maskToken(raw), note || null, now, now.slice(0, 10),
        fingerprint, verdict.login, verdict.name || null, verdict.email || null,
        raw, verifyAfter, now, now,
      ],
      false,
    )
    const row = (await query('SELECT * FROM tokens WHERE id = ?', [id]))[0]
    await mirrorPoolAccount(row, { pendingOnly: true })
    scheduleReviewTimer(row)
    await recordOutbox('token-pending', id, { tokenId: id, userId: session.user.id, login: verdict.login })
    return send(res, 201, { ok: true, token: tokenDto(row, true) })
  }

  const tokenMatch = pathname.match(/^\/v1\/tokens\/([^/]+)$/)
  if (tokenMatch) {
    const session = await requireUser(req, res)
    if (!session) return
    if (method === 'GET') await syncPoolSuspensions(session.user.id)
    const id = decodeURIComponent(tokenMatch[1])
    const rows = await query('SELECT * FROM tokens WHERE id = ? AND userId = ? LIMIT 1', [id, session.user.id])
    if (rows.length === 0) return fail(res, 404, 'Token not found.', 'not_found')
    const token = rows[0]
    if (method === 'GET') return send(res, 200, { ok: true, token: tokenDto(token, true) })
    if (method === 'DELETE') {
      if (token.status !== 'INVALID') return fail(res, 403, 'Only rejected tokens can be deleted.', 'protected_token')
      await suspendPoolForToken(token, 'token deleted')
      await execute('DELETE FROM tokens WHERE id = ? AND userId = ?', [id, session.user.id], false)
      return send(res, 200, { ok: true })
    }
  }

  if (method === 'GET' && pathname === '/v1/balance') {
    const session = await requireUser(req, res)
    if (!session) return
    await syncPoolSuspensions(session.user.id)
    const rows = await query('SELECT * FROM balances WHERE userId = ? LIMIT 1', [session.user.id])
    const balance = rows.length > 0 ? rows[0] : await refreshBalance(session.user.id)
    const statusRows = await query('SELECT status, COUNT(*) AS n FROM tokens WHERE userId = ? GROUP BY status', [session.user.id])
    const counts = { VALID: 0, INVALID: 0, PENDING: 0 }
    for (const row of statusRows) {
      if (Object.prototype.hasOwnProperty.call(counts, row.status)) counts[row.status] = Number(row.n || 0)
    }
    return send(res, 200, { ok: true, balance: balanceDto(balance), counts })
  }

  if (method === 'GET' && pathname === '/v1/transactions') {
    const session = await requireUser(req, res)
    if (!session) return
    const rows = await query('SELECT * FROM transactions WHERE userId = ? ORDER BY timestamp DESC LIMIT 500', [session.user.id])
    return send(res, 200, { ok: true, transactions: rows.map(txDto) })
  }

  if (method === 'GET' && pathname === '/v1/withdrawals') {
    const session = await requireUser(req, res)
    if (!session) return
    const rows = await query('SELECT * FROM withdrawals WHERE userId = ? ORDER BY createdAt DESC LIMIT 200', [session.user.id])
    return send(res, 200, { ok: true, withdrawals: rows.map(withdrawalDto) })
  }

  if (method === 'POST' && pathname === '/v1/withdrawals') {
    const session = await requireUser(req, res)
    if (!session) return
    const amount = Math.round(numOf(body.amount, 0) * 100) / 100
    const methodName = clean(body.method, 16).toLowerCase()
    const accountNumber = clean(body.accountNumber, 32)
    if (!Number.isFinite(amount) || amount < MIN_WITHDRAWAL) {
      return fail(res, 400, `Minimum withdrawal is ${MIN_WITHDRAWAL}.`)
    }
    if (!WITHDRAW_METHODS[methodName]) return fail(res, 400, 'Choose bKash or Nagad.')
    if (!/^01\d{9}$/.test(accountNumber)) return fail(res, 400, 'Enter a valid 11-digit mobile number.')
    const balanceRows = await query('SELECT * FROM balances WHERE userId = ? LIMIT 1', [session.user.id])
    const balance = balanceRows.length > 0 ? balanceRows[0] : await refreshBalance(session.user.id)
    if (numOf(balance.available) < amount) return fail(res, 400, 'Not enough available balance.')
    const id = newId('wd')
    const txId = newId('tx')
    const now = nowIso()
    try {
      await transaction([
        {
          sql: `UPDATE balances
                SET available = available - ?, withdrawn = withdrawn + ?, updatedAt = ?
                WHERE userId = ?`,
          args: [amount, amount, now, session.user.id],
          wantRows: false,
        },
        {
          sql: `INSERT INTO transactions (id, userId, type, amount, title, timestamp, tokenId, createdAt, updatedAt)
                VALUES (?, ?, 'WITHDRAWAL', ?, ?, ?, NULL, ?, ?)`,
          args: [txId, session.user.id, amount, 'Withdrawal request', now, now, now],
          wantRows: false,
        },
        {
          sql: `INSERT INTO withdrawals (id, userId, amount, method, accountNumber, status, requestedAt, transactionId, note, createdAt, updatedAt)
                VALUES (?, ?, ?, ?, ?, 'PENDING', ?, ?, ?, ?, ?)`,
          args: [id, session.user.id, amount, methodName, accountNumber, now, txId, clean(body.note, 256) || null, now, now],
          wantRows: false,
        },
      ])
    } catch (e) {
      return fail(res, 400, /insufficient balance/i.test(e.message) ? 'Not enough available balance.' : e.message)
    }
    const row = (await query('SELECT * FROM withdrawals WHERE id = ?', [id]))[0]
    const txRow = (await query('SELECT * FROM transactions WHERE id = ? LIMIT 1', [txId]))[0]
    return send(res, 201, {
      ok: true,
      withdrawal: withdrawalDto(row),
      transaction: txDto(txRow),
      balance: balanceDto(await refreshBalance(session.user.id)),
    })
  }

  if (method === 'GET' && pathname === '/v1/accounts') {
    const session = await requireUser(req, res)
    if (!session) return
    const rows = await query(
      'SELECT * FROM github_accounts WHERE ownerUserId = ? ORDER BY lastVerifiedAt DESC LIMIT 100',
      [session.user.id],
    )
    return send(res, 200, { ok: true, accounts: rows.map(accountDto) })
  }

  if (method === 'GET' && pathname === '/v1/config') {
    const rows = await query('SELECT * FROM app_config ORDER BY key')
    const out = {}
    for (const row of rows) {
      out[row.key] = {
        key: row.key,
        dailyTokenTarget: row.dailyTokenTarget,
        rewardPerToken: row.rewardPerToken,
        locked: !!row.locked,
        message: row.message,
        reason: row.reason,
        minSupportedVersionCode: row.minSupportedVersionCode,
        latestVersionCode: row.latestVersionCode,
        updateUrl: row.updateUrl,
        updatedAt: row.updatedAt,
      }
    }
    return send(res, 200, { ok: true, config: out })
  }

  /* ------------------------------- admin ---------------------------------- */
  if (pathname === '/v1/admin/overview' && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const nowIsoValue = nowIso()
    const currentMonth = monthKeyOf(nowIsoValue)
    const userRows = await query(
      "SELECT COUNT(*) AS total, SUM(CASE WHEN status IS NOT NULL AND status <> 'active' THEN 1 ELSE 0 END) AS blocked FROM users",
    )
    const totalUsers = Number(userRows[0]?.total || 0)
    const blockedUsers = Number(userRows[0]?.blocked || 0)
    const statusRows = await query('SELECT status, COUNT(*) AS n FROM tokens GROUP BY status')
    const tokenCounts = { total: 0, valid: 0, pending: 0, invalid: 0 }
    for (const row of statusRows) {
      const count = Number(row.n || 0)
      tokenCounts.total += count
      if (row.status === 'VALID') tokenCounts.valid = count
      else if (row.status === 'PENDING') tokenCounts.pending = count
      else if (row.status === 'INVALID') tokenCounts.invalid = count
    }
    const balanceRows = await query('SELECT * FROM balances')
    let available = 0
    let totalEarned = 0
    let thisMonthEarned = 0
    let withdrawn = 0
    for (const row of balanceRows) {
      available += numOf(row.available)
      totalEarned += numOf(row.totalEarned)
      withdrawn += numOf(row.withdrawn)
      if (row.monthKey === currentMonth) thisMonthEarned += numOf(row.thisMonthEarned)
    }
    const dueRows = await query(
      "SELECT COUNT(*) AS n FROM tokens WHERE status = 'PENDING' AND verifyAfter IS NOT NULL AND verifyAfter <= ?",
      [nowIsoValue],
    )
    const round2 = (value) => Math.round(value * 100) / 100
    return send(res, 200, {
      ok: true,
      users: totalUsers,
      activeUsers: Math.max(0, totalUsers - blockedUsers),
      blockedUsers,
      tokens: tokenCounts,
      money: {
        available: round2(available),
        totalEarned: round2(totalEarned),
        thisMonthEarned: round2(thisMonthEarned),
        withdrawn: round2(withdrawn),
      },
      pendingReviews: tokenCounts.pending,
      pendingDue: Number(dueRows[0]?.n || 0),
      balancesTracked: balanceRows.length,
    })
  }

  if (pathname === '/v1/admin/users' && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const limit = intParam(url.searchParams.get('limit'), 24, 1, 100)
    const offset = intParam(url.searchParams.get('offset'), 0, 0, Number.MAX_SAFE_INTEGER)
    const search = clean(url.searchParams.get('search'), 128)
    const sort = clean(url.searchParams.get('sort'), 16)
    let where = ''
    const args = []
    if (search) {
      where = "WHERE lower(COALESCE(name, '')) LIKE ? OR lower(COALESCE(email, '')) LIKE ?"
      const like = `%${search.toLowerCase()}%`
      args.push(like, like)
    }
    const order = sort === 'name'
      ? 'ORDER BY name COLLATE NOCASE ASC'
      : sort === 'email'
        ? 'ORDER BY lower(email) ASC'
        : 'ORDER BY createdAt DESC'
    const totalRows = await query(`SELECT COUNT(*) AS n FROM users ${where}`, args)
    const rows = await query(
      `SELECT * FROM users ${where} ${order} LIMIT ? OFFSET ?`,
      [...args, limit, offset],
    )
    return send(res, 200, {
      ok: true,
      total: Number(totalRows[0]?.n || 0),
      offset,
      limit,
      users: await summarizeAdminUsers(rows),
    })
  }

  const adminUserDetailMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)$/)
  if (adminUserDetailMatch && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserDetailMatch[1])
    const users = await query('SELECT * FROM users WHERE id = ? LIMIT 1', [id])
    if (users.length === 0) return fail(res, 404, 'User not found.', 'not_found')
    const user = users[0]
    const statusRows = await query(
      'SELECT status, COUNT(*) AS n FROM tokens WHERE userId = ? GROUP BY status',
      [id],
    )
    const counts = { total: 0, valid: 0, pending: 0, invalid: 0 }
    for (const row of statusRows) {
      const count = Number(row.n || 0)
      counts.total += count
      if (row.status === 'VALID') counts.valid = count
      else if (row.status === 'PENDING') counts.pending = count
      else if (row.status === 'INVALID') counts.invalid = count
    }
    const balanceRows = await query('SELECT * FROM balances WHERE userId = ? LIMIT 1', [id])
    const githubRows = await query(
      'SELECT * FROM github_accounts WHERE ownerUserId = ? ORDER BY lastVerifiedAt DESC LIMIT 200',
      [id],
    )
    const txRows = await query('SELECT COUNT(*) AS n FROM transactions WHERE userId = ?', [id])
    const summary = await summarizeAdminUsers([user])
    return send(res, 200, {
      ok: true,
      user: summary[0],
      tokens: counts,
      balance: adminBalanceDto(balanceRows[0]),
      github: githubRows.map(adminGithubDto),
      transactionCount: Number(txRows[0]?.n || 0),
    })
  }

  const adminUserTokensMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)\/tokens$/)
  if (adminUserTokensMatch && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserTokensMatch[1])
    const limit = intParam(url.searchParams.get('limit'), 50, 1, 100)
    const offset = intParam(url.searchParams.get('offset'), 0, 0, Number.MAX_SAFE_INTEGER)
    const status = clean(url.searchParams.get('status'), 16).toUpperCase()
    const reveal = ['1', 'true'].includes(String(url.searchParams.get('reveal') || '').toLowerCase())
    let where = 'WHERE userId = ?'
    const args = [id]
    if (['VALID', 'PENDING', 'INVALID'].includes(status)) {
      where += ' AND status = ?'
      args.push(status)
    }
    const totalRows = await query(`SELECT COUNT(*) AS n FROM tokens ${where}`, args)
    const rows = await query(
      `SELECT * FROM tokens ${where} ORDER BY COALESCE(addedAt, createdAt) DESC LIMIT ? OFFSET ?`,
      [...args, limit, offset],
    )
    return send(res, 200, {
      ok: true,
      total: Number(totalRows[0]?.n || 0),
      offset,
      limit,
      tokens: rows.map((t) => adminTokenDto(t, reveal)),
    })
  }

  const adminUserTransactionsMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)\/transactions$/)
  if (adminUserTransactionsMatch && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserTransactionsMatch[1])
    const limit = intParam(url.searchParams.get('limit'), 50, 1, 100)
    const offset = intParam(url.searchParams.get('offset'), 0, 0, Number.MAX_SAFE_INTEGER)
    const totalRows = await query('SELECT COUNT(*) AS n FROM transactions WHERE userId = ?', [id])
    const rows = await query(
      'SELECT * FROM transactions WHERE userId = ? ORDER BY timestamp DESC LIMIT ? OFFSET ?',
      [id, limit, offset],
    )
    return send(res, 200, {
      ok: true,
      total: Number(totalRows[0]?.n || 0),
      offset,
      limit,
      transactions: rows.map(adminTransactionDto),
    })
  }

  const adminUserPasswordMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)\/password$/)
  if (adminUserPasswordMatch && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserPasswordMatch[1])
    const newPassword = String(body.newPassword || '')
    if (newPassword.length < 6) return fail(res, 400, 'Password must be at least 6 characters.', 'weak_password')
    const rows = await query('SELECT id FROM users WHERE id = ? LIMIT 1', [id])
    if (rows.length === 0) return fail(res, 404, 'User not found.', 'not_found')
    const now = nowIso()
    await execute('UPDATE users SET passwordHash = ?, updatedAt = ? WHERE id = ?', [hashPassword(newPassword), now, id], false)
    await execute(
      'UPDATE sessions SET revokedAt = ? WHERE userId = ? AND id <> ? AND revokedAt IS NULL',
      [now, id, session.sessionId],
      false,
    )
    return send(res, 200, { ok: true, userId: id })
  }

  const adminUserAdjustMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)\/balance\/adjust$/)
  if (adminUserAdjustMatch && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserAdjustMatch[1])
    const amount = Number(body.amount)
    const reason = clean(body.reason, 80)
    if (!Number.isFinite(amount) || amount === 0) {
      return fail(res, 400, 'Enter a non-zero amount.', 'invalid_amount')
    }
    if (Math.abs(amount) > 100000) {
      return fail(res, 400, 'Adjustment cannot exceed 100000.', 'invalid_amount')
    }
    const users = await query('SELECT id FROM users WHERE id = ? LIMIT 1', [id])
    if (users.length === 0) return fail(res, 404, 'User not found.', 'not_found')
    const credit = amount > 0
    const timestamp = nowIso()
    const title = `${credit ? 'Admin credit' : 'Admin debit'}${reason ? ` - ${reason}` : ''}`.slice(0, 128)
    const txId = newId('tx')
    const txAmount = Math.round(Math.abs(amount) * 100) / 100
    const txType = credit ? 'TOKEN_VERIFIED' : 'WITHDRAWAL'
    await execute(
      `INSERT INTO transactions (id, userId, type, amount, title, timestamp, tokenId, createdAt, updatedAt)
       VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?)`,
      [txId, id, txType, txAmount, title, timestamp, timestamp, timestamp],
      false,
    )
    const balance = await refreshBalance(id)
    return send(res, 200, {
      ok: true,
      transaction: { id: txId, userId: id, type: txType, amount: txAmount, title, tokenId: null, timestamp },
      balance: adminBalanceDto(balance),
    })
  }

  const adminUserRebuildMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)\/balance\/rebuild$/)
  if (adminUserRebuildMatch && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserRebuildMatch[1])
    const users = await query('SELECT id FROM users WHERE id = ? LIMIT 1', [id])
    if (users.length === 0) return fail(res, 404, 'User not found.', 'not_found')
    const balance = await refreshBalance(id)
    return send(res, 200, { ok: true, balance: adminBalanceDto(balance) })
  }

  const adminUserBlockMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)\/block$/)
  if (adminUserBlockMatch && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserBlockMatch[1])
    const blocked = body.blocked !== false
    if (id === session.user.id) return fail(res, 400, 'You cannot block your own account.', 'self_action')
    const users = await query('SELECT * FROM users WHERE id = ? LIMIT 1', [id])
    if (users.length === 0) return fail(res, 404, 'User not found.', 'not_found')
    const now = nowIso()
    await execute('UPDATE users SET status = ?, updatedAt = ? WHERE id = ?', [blocked ? 'blocked' : 'active', now, id], false)
    if (blocked) {
      await execute('UPDATE sessions SET revokedAt = ? WHERE userId = ? AND revokedAt IS NULL', [now, id], false)
    }
    const updated = (await query('SELECT * FROM users WHERE id = ? LIMIT 1', [id]))[0]
    const summary = await summarizeAdminUsers([updated])
    return send(res, 200, { ok: true, user: summary[0] })
  }

  const adminUserDeleteMatch = pathname.match(/^\/v1\/admin\/users\/([^/]+)\/delete$/)
  if (adminUserDeleteMatch && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminUserDeleteMatch[1])
    const purge = body.purge !== false
    if (id === session.user.id) {
      return fail(res, 400, 'You cannot delete your own account from the admin app.', 'self_action')
    }
    const users = await query('SELECT id FROM users WHERE id = ? LIMIT 1', [id])
    if (users.length === 0) return fail(res, 404, 'User not found.', 'not_found')
    if (purge) {
      const tokens = await query('SELECT * FROM tokens WHERE userId = ?', [id])
      for (const token of tokens) {
        await suspendPoolForToken(token, 'user deleted')
      }
      await execute('DELETE FROM transactions WHERE userId = ?', [id], false)
      await execute('DELETE FROM tokens WHERE userId = ?', [id], false)
      await execute('DELETE FROM balances WHERE userId = ?', [id], false)
      await execute('DELETE FROM github_accounts WHERE ownerUserId = ?', [id], false)
      await execute('DELETE FROM withdrawals WHERE userId = ?', [id], false)
    }
    await execute('DELETE FROM sessions WHERE userId = ?', [id], false)
    await execute('DELETE FROM users WHERE id = ?', [id], false)
    return send(res, 200, { ok: true, deleted: id, purged: purge })
  }

  if (pathname === '/v1/admin/pending-tokens' && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const totalRows = await query("SELECT COUNT(*) AS n FROM tokens WHERE status = 'PENDING'")
    const rows = await query(
      `SELECT * FROM tokens WHERE status = 'PENDING'
       ORDER BY COALESCE(verifyAfter, addedAt, createdAt) ASC LIMIT 100`,
    )
    const userIds = [...new Set(rows.map((row) => row.userId).filter(Boolean))]
    const accounts = new Map()
    if (userIds.length > 0) {
      const placeholders = userIds.map(() => '?').join(',')
      const userRows = await query(`SELECT id, email, name FROM users WHERE id IN (${placeholders})`, userIds)
      for (const user of userRows) accounts.set(user.id, user)
    }
    const now = Date.now()
    return send(res, 200, {
      ok: true,
      total: Number(totalRows[0]?.n || 0),
      tokens: rows.map((token) => {
        const deadline = Date.parse(token.verifyAfter || token.addedAt || '')
        const account = accounts.get(token.userId)
        return {
          ...adminTokenDto(token),
          userEmail: account?.email || '',
          userName: account?.name || '',
          overdue: Number.isFinite(deadline) && deadline <= now,
          dueInMs: Number.isFinite(deadline) ? deadline - now : null,
        }
      }),
    })
  }

  if (pathname === '/v1/admin/config' && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const rows = await query('SELECT * FROM app_config ORDER BY key')
    const documents = rows.map(adminConfigDocument)
    return send(res, 200, {
      ok: true,
      documents,
      global: documents.find((doc) => doc.key === 'tokens') || null,
    })
  }

  if (pathname === '/v1/admin/config' && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const key = clean(body.key, 32) || 'tokens'
    const source = body.config && typeof body.config === 'object' ? body.config : {}
    const allowed = {
      tokens: ['dailyTokenTarget', 'rewardPerToken', 'locked', 'message', 'reason'],
      add_token: ['locked', 'message', 'reason'],
      app_update: ['locked', 'message', 'reason', 'minSupportedVersionCode', 'latestVersionCode', 'updateUrl'],
    }[key]
    if (!allowed) return fail(res, 400, `Unknown config key: ${key}.`, 'invalid_config')
    const unknown = Object.keys(source).find((field) => !allowed.includes(field))
    if (unknown) return fail(res, 400, `"${unknown}" is not a field of the ${key} config.`, 'invalid_config')
    const existing = (await query('SELECT * FROM app_config WHERE key = ? LIMIT 1', [key]))[0]
    const values = {
      dailyTokenTarget: existing?.dailyTokenTarget ?? null,
      rewardPerToken: existing?.rewardPerToken ?? null,
      locked: existing ? Number(existing.locked || 0) : 0,
      message: existing?.message ?? null,
      reason: existing?.reason ?? null,
      minSupportedVersionCode: existing?.minSupportedVersionCode ?? null,
      latestVersionCode: existing?.latestVersionCode ?? null,
      updateUrl: existing?.updateUrl ?? null,
    }
    if (source.dailyTokenTarget !== undefined && source.dailyTokenTarget !== null && source.dailyTokenTarget !== '') {
      const target = Number(source.dailyTokenTarget)
      if (!Number.isInteger(target) || target < 1 || target > 1000) {
        return fail(res, 400, 'Daily target must be 1-1000.', 'invalid_config')
      }
      values.dailyTokenTarget = target
    }
    if (source.rewardPerToken !== undefined && source.rewardPerToken !== null && source.rewardPerToken !== '') {
      const reward = Number(source.rewardPerToken)
      if (!Number.isFinite(reward) || reward < 0.5 || reward > 1000) {
        return fail(res, 400, 'Reward must be 0.5-1000.', 'invalid_config')
      }
      values.rewardPerToken = Math.round(reward * 100) / 100
    }
    if (source.locked !== undefined) values.locked = source.locked ? 1 : 0
    if (source.message !== undefined) values.message = clean(source.message, 512) || null
    if (source.reason !== undefined) values.reason = clean(source.reason, 256) || null
    if (source.updateUrl !== undefined) values.updateUrl = clean(source.updateUrl, 512) || null
    for (const field of ['minSupportedVersionCode', 'latestVersionCode']) {
      if (source[field] !== undefined && source[field] !== null && source[field] !== '') {
        const value = Number(source[field])
        if (!Number.isInteger(value) || value < 0) {
          return fail(res, 400, `${field} must be a non-negative integer.`, 'invalid_config')
        }
        values[field] = value
      }
    }
    const now = nowIso()
    const id = existing?.id || `config_${key}`
    await execute(
      `INSERT INTO app_config
         (id, key, dailyTokenTarget, rewardPerToken, locked, message, reason,
          minSupportedVersionCode, latestVersionCode, updateUrl, createdAt, updatedAt)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         key = excluded.key,
         dailyTokenTarget = excluded.dailyTokenTarget,
         rewardPerToken = excluded.rewardPerToken,
         locked = excluded.locked,
         message = excluded.message,
         reason = excluded.reason,
         minSupportedVersionCode = excluded.minSupportedVersionCode,
         latestVersionCode = excluded.latestVersionCode,
         updateUrl = excluded.updateUrl,
         updatedAt = excluded.updatedAt`,
      [
        id, key, values.dailyTokenTarget, values.rewardPerToken, values.locked, values.message,
        values.reason, values.minSupportedVersionCode, values.latestVersionCode, values.updateUrl,
        existing?.createdAt || now, now,
      ],
      false,
    )
    const row = (await query('SELECT * FROM app_config WHERE id = ? LIMIT 1', [id]))[0]
    return send(res, 200, { ok: true, document: adminConfigDocument(row) })
  }

  if (pathname === '/v1/admin/tokens' && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const status = clean(url.searchParams.get('status'), 16).toUpperCase()
    const reveal = url.searchParams.get('reveal') === '1'
    const rows = status
      ? await query('SELECT * FROM tokens WHERE status = ? ORDER BY createdAt DESC LIMIT 200', [status])
      : await query('SELECT * FROM tokens ORDER BY createdAt DESC LIMIT 200')
    return send(res, 200, { ok: true, tokens: rows.map((t) => tokenDto(t, reveal)) })
  }

  const adminTokenGetMatch = pathname.match(/^\/v1\/admin\/tokens\/([^/]+)$/)
  if (adminTokenGetMatch && method === 'GET') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminTokenGetMatch[1])
    const rows = await query('SELECT * FROM tokens WHERE id = ? LIMIT 1', [id])
    if (rows.length === 0) return fail(res, 404, 'Token not found.', 'not_found')
    const reveal = ['1', 'true'].includes(String(url.searchParams.get('reveal') || '').toLowerCase())
    return send(res, 200, { ok: true, token: adminTokenDto(rows[0], reveal) })
  }

  const adminTokenMatch = pathname.match(/^\/v1\/admin\/tokens\/([^/]+)\/(approve|reject)$/)
  if (adminTokenMatch && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminTokenMatch[1])
    const action = adminTokenMatch[2]
    const rows = await query('SELECT * FROM tokens WHERE id = ? LIMIT 1', [id])
    if (rows.length === 0) return fail(res, 404, 'Token not found.', 'not_found')
    const token = rows[0]
    if (action === 'approve') {
      if (token.status === 'INVALID') return fail(res, 400, 'Rejected tokens cannot be approved.')
      let reward = null
      if (body.reward !== undefined && body.reward !== null && body.reward !== '') {
        reward = Number(body.reward)
        if (!Number.isFinite(reward) || reward < 0.5 || reward > 1000) {
          return fail(res, 400, 'Reward must be between 0.5 and 1000.', 'invalid_reward')
        }
        reward = Math.round(reward * 100) / 100
      }
      const out = await approveTokenRow(token, { reward, reason: 'Admin approval' })
      return send(res, 200, { ok: true, token: tokenDto(out.token), balance: balanceDto(await refreshBalance(token.userId)) })
    }
    const reason = clean(body.reason, 256) || 'Rejected by an administrator.'
    const out = await rejectTokenRow(token, reason, { reverseCredits: token.status === 'VALID' })
    return send(res, 200, { ok: true, token: tokenDto(out), balance: balanceDto(await refreshBalance(token.userId)) })
  }

  if (adminTokenGetMatch && method === 'DELETE') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminTokenGetMatch[1])
    const rows = await query('SELECT * FROM tokens WHERE id = ? LIMIT 1', [id])
    if (rows.length === 0) return fail(res, 404, 'Token not found.', 'not_found')
    const token = rows[0]
    await execute("DELETE FROM transactions WHERE tokenId = ? AND type = 'TOKEN_VERIFIED'", [id], false)
    await suspendPoolForToken(token, 'token deleted')
    await execute('DELETE FROM tokens WHERE id = ?', [id], false)
    const balance = await refreshBalance(token.userId)
    return send(res, 200, { ok: true, deleted: id, balance: balanceDto(balance) })
  }

  const adminWithdrawMatch = pathname.match(/^\/v1\/admin\/withdrawals\/([^/]+)\/(paid|reject)$/)
  if (adminWithdrawMatch && method === 'POST') {
    const session = await requireAdmin(req, res)
    if (!session) return
    const id = decodeURIComponent(adminWithdrawMatch[1])
    const action = adminWithdrawMatch[2]
    const rows = await query('SELECT * FROM withdrawals WHERE id = ? LIMIT 1', [id])
    if (rows.length === 0) return fail(res, 404, 'Withdrawal not found.', 'not_found')
    const w = rows[0]
    if (w.status !== 'PENDING') {
      return fail(res, 409, `This withdrawal is already ${String(w.status || '').toLowerCase()}.`, 'already_processed')
    }
    const status = action === 'paid' ? 'PAID' : 'REJECTED'
    const now = nowIso()
    if (action === 'reject') {
      await transaction([
        {
          sql: `UPDATE balances SET available = available + ?, withdrawn = withdrawn - ?, updatedAt = ? WHERE userId = ?`,
          args: [numOf(w.amount), numOf(w.amount), now, w.userId],
          wantRows: false,
        },
        {
          sql: `DELETE FROM transactions WHERE id = ?`,
          args: [w.transactionId || ''],
          wantRows: false,
        },
        {
          sql: `UPDATE withdrawals SET status = 'REJECTED', processedAt = ?, note = ?, updatedAt = ? WHERE id = ?`,
          args: [now, clean(body.note, 256) || 'Rejected by an administrator.', now, id],
          wantRows: false,
        },
      ])
    } else {
      await execute('UPDATE withdrawals SET status = ?, processedAt = ?, note = ?, updatedAt = ? WHERE id = ?',
        [status, now, clean(body.note, 256) || null, now, id], false)
    }
    const updated = (await query('SELECT * FROM withdrawals WHERE id = ?', [id]))[0]
    return send(res, 200, { ok: true, withdrawal: withdrawalDto(updated), balance: balanceDto(await refreshBalance(w.userId)) })
  }

  fail(res, 404, 'Not found')
}

const server = http.createServer((req, res) => {
  handleRequest(req, res).catch((e) => {
    console.error('request error', req.method, req.url, e.message)
    if (!res.headersSent) fail(res, 500, 'Could not complete the request.')
  })
})

server.listen(PORT, '0.0.0.0', () => {
  console.log(`GitToken API listening on 0.0.0.0:${PORT}`)
  if (process.env.AUTO_TICK !== '0') {
    // Event-driven: no periodic polling interval. Every token gets its own 12h
    // review timer and hourly recheck timer; KM signals codespace start so the
    // server can schedule the 70-minute auto-release timer. Startup reschedules
    // everything from Turso after a restart.
    initEventScheduler().catch((e) => console.error('scheduler init error', e.message))
  }
})
