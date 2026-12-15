#!/usr/bin/env node
/**
 * Verify that a Supabase project exposes the tables and columns this app
 * expects. Reads configuration from .env.local / .env or the environment.
 *
 * Usage:
 *   npm run verify:schema
 *
 * Requires VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY. The anon key is
 * enough: this inspects the PostgREST OpenAPI description and does not read
 * any rows.
 */
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'

const ROOT = resolve(import.meta.dirname, '..')

const EXPECTED = {
  profiles: [
    'id', 'email', 'full_name', 'address', 'mobile', 'birth_date', 'role',
    'status', 'avatar_url', 'created_at', 'updated_at',
  ],
  document_types: [
    'id', 'name', 'description', 'price', 'processing_days', 'requirements',
    'is_active', 'category',
  ],
  requests: [
    'id', 'user_id', 'document_type_id', 'tracking_number', 'status',
    'quantity', 'purpose', 'priority', 'payment_status',
    'stripe_payment_intent_id', 'payment_date', 'admin_notes', 'processed_by',
    'id_image_url', 'id_image_back_url', 'signed_document_url', 'created_at',
    'updated_at',
  ],
  status_history: [
    'id', 'request_id', 'old_status', 'new_status', 'changed_by', 'reason',
    'notes', 'created_at',
  ],
  payments: [
    'id', 'request_id', 'user_id', 'stripe_payment_intent_id', 'amount_php',
    'currency', 'payment_method', 'payment_status', 'payment_date', 'metadata',
    'created_at', 'updated_at',
  ],
  resident_documents: [
    'id', 'request_id', 'file_path', 'file_name', 'file_type', 'file_size',
    'uploaded_by', 'document_category', 'storage_bucket', 'created_at',
  ],
  notifications: [
    'id', 'user_id', 'request_id', 'type', 'title', 'message', 'is_read',
    'created_at',
  ],
  settings: ['id', 'key', 'value', 'is_public', 'category', 'created_at'],
}

function loadEnvFile(name) {
  try {
    const raw = readFileSync(resolve(ROOT, name), 'utf8')
    for (const line of raw.split(/\r?\n/)) {
      const match = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/)
      if (!match) continue
      const [, key, value] = match
      if (process.env[key] !== undefined) continue
      process.env[key] = value.replace(/^["']|["']$/g, '')
    }
  } catch {
    // File is optional.
  }
}

loadEnvFile('.env.local')
loadEnvFile('.env')

const url = process.env.VITE_SUPABASE_URL || process.env.SUPABASE_URL
const anonKey = process.env.VITE_SUPABASE_ANON_KEY || process.env.SUPABASE_ANON_KEY

if (!url || !anonKey) {
  console.error('Missing VITE_SUPABASE_URL or VITE_SUPABASE_ANON_KEY.')
  console.error('Create .env.local first (see .env.example).')
  process.exit(1)
}

const base = url.replace(/\/$/, '')
const headers = { apikey: anonKey, Authorization: `Bearer ${anonKey}` }

// Cloudflare occasionally drops the first connection from some networks.
async function probe(path) {
  let lastError
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      return await fetch(`${base}${path}`, {
        headers,
        signal: AbortSignal.timeout(20000),
      })
    } catch (error) {
      lastError = error
      if (attempt < 3) await new Promise((resolve) => setTimeout(resolve, 1000))
    }
  }
  throw lastError
}

// Newer Supabase projects disable the PostgREST OpenAPI root, so probe each
// table instead. Asking for specific columns with limit=0 validates the
// table and its columns without reading any rows:
//   200 -> table and columns exist
//   400 -> table exists, at least one column does not
//   404 -> table (or relationship) missing
let problems = 0

for (const [table, expectedColumns] of Object.entries(EXPECTED)) {
  const query = `select=${expectedColumns.join(',')}&limit=0`
  const response = await probe(`/rest/v1/${table}?${query}`)

  if (response.ok) {
    console.log(`✓ ${table}`)
    continue
  }

  if (response.status === 404) {
    console.log(`✗ table missing: ${table}`)
    problems += 1
    continue
  }

  let detail = ''
  try {
    const body = await response.json()
    detail = body.message || body.hint || ''
  } catch {
    // Non-JSON error body.
  }

  if (response.status === 401 || response.status === 403) {
    console.error(`\n${table}: HTTP ${response.status}. The anon key was rejected.`)
    console.error('Check VITE_SUPABASE_ANON_KEY and that the project is not paused.')
    process.exit(1)
  }

  console.log(`✗ ${table}: ${detail || `HTTP ${response.status}`}`)
  problems += 1
}

console.log('')
console.log(`${Object.keys(EXPECTED).length} table(s) checked; ${problems} problem(s).`)

if (problems > 0) {
  console.error('\nApply supabase/migrations/20261214000000_init.sql, then run this again.')
  process.exit(1)
}

console.log('Schema matches the app contract. Storage buckets are checked separately in the setup guide.')
