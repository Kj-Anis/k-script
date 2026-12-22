#!/usr/bin/env node
/**
 * Ops helper: set a GitToken user's password directly in Turso.
 *
 * Existing Appwrite users were imported without password hashes (Appwrite does
 * not export them), so they need an administrator-issued password once before
 * they can sign in through the middleman API. The hash format matches
 * server.js (`scrypt$<salt>$<hash>`).
 *
 * Usage:
 *   node tools/set-password.js user@example.com 'NewPassword123!'
 *   node tools/set-password.js --list
 *
 * Reads TURSO_DATABASE_URL / TURSO_AUTH_TOKEN from the environment or from
 * git_token_server/.env (the same file the Wispbyte deployment uses).
 */
'use strict'

const crypto = require('node:crypto')
const fs = require('node:fs')
const path = require('node:path')

function loadEnv() {
  const file = path.join(__dirname, '..', '.env')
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
}
loadEnv()

const url = String(process.env.TURSO_DATABASE_URL || '').trim()
const token = String(process.env.TURSO_AUTH_TOKEN || '').trim()
if (!url || !token) {
  console.error('Set TURSO_DATABASE_URL and TURSO_AUTH_TOKEN (env or .env).')
  process.exit(2)
}
const endpoint = url.replace(/^libsql:\/\//, 'https://').replace(/\/+$/, '')

function enc(value) {
  if (value === null || value === undefined) return { type: 'null' }
  if (typeof value === 'number') {
    return Number.isInteger(value) ? { type: 'integer', value: String(value) } : { type: 'float', value }
  }
  return { type: 'text', value: String(value) }
}

async function execute(sql, args = []) {
  const res = await fetch(`${endpoint}/v2/pipeline`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      requests: [
        { type: 'execute', stmt: { sql, args: args.map(enc), want_rows: true } },
        { type: 'close' },
      ],
    }),
  })
  const json = await res.json().catch(() => null)
  const first = json?.results?.[0]
  if (!res.ok || !first || first.type !== 'ok') {
    throw new Error(first?.error?.message || `Turso HTTP ${res.status}`)
  }
  const result = first.response?.result || {}
  const cols = (result.cols || []).map((c) => c.name)
  const rows = (result.rows || []).map((row) => {
    const obj = {}
    row.forEach((cell, i) => {
      obj[cols[i]] = cell.type === 'null' ? null : cell.type === 'integer' || cell.type === 'float' ? Number(cell.value) : cell.value
    })
    return obj
  })
  return { rows, affected: Number(result.affected_row_count || 0) }
}

function hashPassword(password) {
  const salt = crypto.randomBytes(16).toString('hex')
  const hash = crypto.scryptSync(password, salt, 64).toString('hex')
  return `scrypt$${salt}$${hash}`
}

async function main() {
  const args = process.argv.slice(2)
  if (args[0] === '--list') {
    const rows = (await execute('SELECT id, email, name, role, status, passwordHash, createdAt FROM users ORDER BY createdAt')).rows
    for (const row of rows) {
      console.log(`${row.email}\t${row.role}\t${row.status}\thasPassword=${row.passwordHash ? 'yes' : 'no'}\tid=${row.id}`)
    }
    return
  }
  const [email, password] = args
  if (!email || !password) {
    console.error("Usage: node tools/set-password.js user@example.com 'NewPassword123!' | --list")
    process.exit(2)
  }
  if (password.length < 6) {
    console.error('Password must be at least 6 characters.')
    process.exit(2)
  }
  const now = new Date().toISOString()
  const result = await execute(
    'UPDATE users SET passwordHash = ?, updatedAt = ? WHERE lower(email) = lower(?)',
    [hashPassword(password), now, email.trim()],
  )
  if (result.affected === 0) {
    console.error(`No user found with email ${email}`)
    process.exit(1)
  }
  await execute('UPDATE sessions SET revokedAt = ? WHERE userId = (SELECT id FROM users WHERE lower(email) = lower(?)) AND revokedAt IS NULL', [now, email.trim()])
  console.log(`Password updated for ${email}; existing sessions revoked.`)
}

main().catch((e) => {
  console.error('ERROR', e.message)
  process.exit(1)
})
