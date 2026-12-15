// End-to-end smoke test against a live Supabase project.
//
//   npm run test:smoke
//
// Signs in with the demo accounts, then exercises the flows the UI uses:
// ID uploads, request creation and tracking numbers, extra documents,
// the staff status progression, signed-document delivery, resident
// cancellation, and the guardrails that stop a resident escalating a
// request or promoting their own account.
//
// Requires the demo accounts from docs/FRESH_PROJECT_SETUP.md. Set
// SUPABASE_SERVICE_ROLE_KEY to let it delete its own test rows and files;
// without it the test data is left behind.
import { createClient } from '@supabase/supabase-js'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'

const env = {}
for (const line of readFileSync(resolve('.env.local'), 'utf8').split(/\r?\n/)) {
  const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/)
  if (m) env[m[1]] = m[2].replace(/^["']|["']$/g, '')
}

const url = env.VITE_SUPABASE_URL
const anon = env.VITE_SUPABASE_ANON_KEY
const svcKey = process.env.SUPABASE_SERVICE_ROLE_KEY

const results = []
const check = (label, ok, detail = '') => {
  results.push({ label, ok, detail })
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${label}${detail ? ` — ${detail}` : ''}`)
}

const png = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  'base64'
)

// This network drops the first TLS connection per origin; warm the pool.
for (let i = 0; i < 5; i += 1) {
  try {
    const r = await fetch(`${url}/auth/v1/health`, { signal: AbortSignal.timeout(15000) })
    if (r.ok) break
  } catch {
    // retry
  }
}

const resident = createClient(url, anon, { auth: { persistSession: false } })
const admin = createClient(url, anon, { auth: { persistSession: false } })

const { data: rAuth, error: rErr } = await resident.auth.signInWithPassword({
  email: 'resident@barangay.local',
  password: 'BarangayResident2026!',
})
check('resident sign-in', !rErr, rErr?.message)
const residentId = rAuth?.user?.id

const { data: aAuth, error: aErr } = await admin.auth.signInWithPassword({
  email: 'admin@barangay.local',
  password: 'BarangayAdmin2026!',
})
check('admin sign-in', !aErr, aErr?.message)
const adminId = aAuth?.user?.id

const { data: profile } = await resident.from('profiles').select('role').eq('id', residentId).single()
check('resident profile loaded', profile?.role === 'resident', `role=${profile?.role}`)

const { data: adminProfile } = await admin.from('profiles').select('role').eq('id', adminId).single()
check('admin profile loaded', adminProfile?.role === 'admin', `role=${adminProfile?.role}`)

const { data: docTypes } = await resident.from('document_types').select('id,name,price').eq('is_active', true)
check('document types visible', (docTypes?.length ?? 0) >= 6, `${docTypes?.length} types`)

const stamp = Date.now()
const frontPath = `${residentId}-id-front-${stamp}.png`
const backPath = `${residentId}-id-back-${stamp}.png`

const up1 = await resident.storage.from('id-uploads').upload(frontPath, png, { contentType: 'image/png' })
const up2 = await resident.storage.from('id-uploads').upload(backPath, png, { contentType: 'image/png' })
check('resident uploads ID front', !up1.error, up1.error?.message)
check('resident uploads ID back', !up2.error, up2.error?.message)

const docType = docTypes?.[0]
const { data: created, error: createErr } = await resident
  .from('requests')
  .insert({
    user_id: residentId,
    document_type_id: docType.id,
    purpose: 'Smoke test request',
    id_image_url: frontPath,
    id_image_back_url: backPath,
  })
  .select('id,tracking_number,status,payment_status')
  .single()
check('resident creates request', !createErr, createErr?.message)
check(
  'tracking number generated',
  /^BRG-\d{4}-\d{6}$/.test(created?.tracking_number ?? ''),
  created?.tracking_number
)
check('starts pending/unpaid', created?.status === 'pending' && created?.payment_status === 'unpaid')

const { data: createdHistory } = await resident
  .from('status_history')
  .select('new_status,notes')
  .eq('request_id', created.id)
check('creation logged in history', createdHistory?.some((h) => h.new_status === 'pending'))

const extraPath = `${residentId}/${created.id}-${stamp}.png`
const extraUp = await resident.storage.from('signed-documents').upload(extraPath, png, { contentType: 'image/png' })
check('resident uploads extra document', !extraUp.error, extraUp.error?.message)

const { error: extraRowErr } = await resident.from('resident_documents').insert({
  request_id: created.id,
  file_path: extraPath,
  file_name: 'extra.png',
  file_type: 'image/png',
  file_size: png.length,
  uploaded_by: residentId,
  document_category: 'additional-document',
})
check('resident registers extra document row', !extraRowErr, extraRowErr?.message)

// Staff flow on a second request.
const { data: second, error: secondErr } = await resident
  .from('requests')
  .insert({
    user_id: residentId,
    document_type_id: docType.id,
    purpose: 'Smoke test staff flow',
    id_image_url: frontPath,
    id_image_back_url: backPath,
  })
  .select('id,tracking_number')
  .single()
check('resident creates second request', !secondErr, secondErr?.message)

const signedPath = `${residentId}/${second.id}-${stamp}-signed.png`
const signedUp = await admin.storage.from('signed-documents').upload(signedPath, png, { contentType: 'image/png' })
check('admin uploads signed document', !signedUp.error, signedUp.error?.message)

for (const status of ['processing', 'ready_for_pickup', 'completed']) {
  const { error } = await admin
    .from('requests')
    .update({ status, processed_by: adminId, admin_notes: `Moved to ${status} by smoke test` })
    .eq('id', second.id)
  check(`admin moves request to ${status}`, !error, error?.message)
}

const { data: staffView } = await admin
  .from('requests')
  .select('id,signed_document_url,processed_by')
  .eq('id', second.id)
  .single()
check('admin can read request', staffView?.id === second.id)

const { error: signedErr } = await admin
  .from('requests')
  .update({ signed_document_url: signedPath })
  .eq('id', second.id)
check('admin attaches signed document url', !signedErr, signedErr?.message)

const { data: residentSees } = await resident
  .from('requests')
  .select('status,signed_document_url,admin_notes')
  .eq('id', second.id)
  .single()
check('resident sees final status', residentSees?.status === 'completed', residentSees?.status)
check('resident sees signed document', residentSees?.signed_document_url === signedPath)

const { data: history } = await resident
  .from('status_history')
  .select('old_status,new_status')
  .eq('request_id', second.id)
  .order('created_at')
check(
  'status history records progression',
  ['processing', 'ready_for_pickup', 'completed'].every((s) =>
    history?.some((h) => h.new_status === s)
  ),
  (history ?? []).map((h) => h.new_status).join(' -> ')
)

// Resident cancellation path.
const { error: cancelErr } = await resident
  .from('requests')
  .update({ status: 'cancelled' })
  .eq('id', created.id)
check('resident cancels own pending request', !cancelErr, cancelErr?.message)

const { data: cancelled } = await resident
  .from('requests')
  .select('status')
  .eq('id', created.id)
  .single()
check('request is cancelled', cancelled?.status === 'cancelled', cancelled?.status)

// A resident must not be able to escalate a status.
const { error: escalateErr } = await resident
  .from('requests')
  .update({ status: 'completed' })
  .eq('id', created.id)
check('resident cannot set arbitrary status', !!escalateErr, escalateErr?.message || 'update unexpectedly allowed')

const { error: roleErr } = await resident.from('profiles').update({ role: 'admin' }).eq('id', residentId)
const { data: afterRole } = await resident.from('profiles').select('role').eq('id', residentId).single()
check(
  'resident cannot self-promote',
  afterRole?.role === 'resident',
  roleErr?.message || `role=${afterRole?.role}`
)

// Cleanup with the service role so the demo data stays clean.
if (svcKey) {
  const svc = createClient(url, svcKey, { auth: { persistSession: false } })
  await svc.storage.from('id-uploads').remove([frontPath, backPath])
  await svc.storage.from('signed-documents').remove([extraPath, signedPath])
  await svc.from('requests').delete().in('id', [created.id, second.id])
  console.log('\ncleaned up smoke-test rows and files')
}

const failed = results.filter((r) => !r.ok)
console.log(`\n${results.length - failed.length}/${results.length} checks passed`)
if (failed.length) process.exit(1)
