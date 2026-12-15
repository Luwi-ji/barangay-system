# Fresh Supabase Project Setup

This is the end-to-end path for pointing the app at a new Supabase project.
The canonical schema is `supabase/migrations/20261214000000_init.sql`; do not
use the files in `supabase/legacy/`.

## 1. Create the project

1. In the Supabase dashboard, create a new project.
2. Choose a region close to the barangay and save the **database password**
   somewhere safe (needed only for CLI migrations).
3. Wait for provisioning to finish.

## 2. Collect credentials

From **Project Settings → API**, copy:

- Project URL, e.g. `https://abcdefgh.supabase.co`
- `anon` public key

Create `.env.local` in the repository root:

```dotenv
VITE_SUPABASE_URL=https://abcdefgh.supabase.co
VITE_SUPABASE_ANON_KEY=your-anon-key
VITE_SITE_URL=http://localhost:5173
VITE_PAYMENTS_ENABLED=false
```

## 3. Apply the schema

Use **one** of these methods.

### Option A: SQL editor (quickest, no password sharing)

1. Open **SQL Editor → New query** in the dashboard.
2. Paste the entire contents of `supabase/migrations/20261214000000_init.sql`.
3. Run it. The final `DO` block raises an error if any table is missing.

### Option B: Supabase CLI (keeps the migration history)

```sh
npx supabase login
npx supabase link --project-ref <your-project-ref>
npx supabase db push
```

The seed data creates six common document types and the default settings.
Edit fees, requirements, and processing days in the app's **Settings** page.

### Verify the schema

With `.env.local` in place, run:

```sh
npm run verify:schema
```

It checks, through the anon key, that every table and column the app needs
exists. It reads no rows.

### Smoke-test the flows

Create the demo accounts first (one admin, one resident — see step 5 for the
role update), then:

```sh
$env:SUPABASE_SERVICE_ROLE_KEY = '<service_role key>'   # optional, for cleanup
npm run test:smoke
```

It signs both accounts in and exercises the real contracts: ID uploads,
request creation with a generated tracking number, extra documents, the
`processing → ready_for_pickup → completed` staff progression, signed-document
delivery back to the resident, resident cancellation, and the guardrails that
block a resident from setting arbitrary statuses or promoting themselves.

The demo accounts it expects:

| Email | Password | Role |
|---|---|---|
| `admin@barangay.local` | `BarangayAdmin2026!` | admin |
| `resident@barangay.local` | `BarangayResident2026!` | resident |

## 4. Configure Auth

In **Authentication → URL Configuration**:

- **Site URL**: `http://localhost:5173` while developing, then the production
  URL (e.g. `https://your-app.vercel.app`).
- **Redirect URLs** (add all that apply):
  - `http://localhost:5173/auth/callback`
  - `http://localhost:5173/reset-password`
  - `https://your-app.vercel.app/auth/callback`
  - `https://your-app.vercel.app/reset-password`

Email confirmation is recommended for production. The database creates a
profile only after the email is confirmed, so unverified accounts cannot
submit requests. While testing, confirm users from **Authentication → Users**
if the built-in email sender is rate-limited.

Google sign-in is optional and needs Google Cloud OAuth credentials. The
button is present in the UI; leave it unused until those credentials exist.

## 5. Create the first admin

Register a normal account, confirm the email, then run this once in the SQL
editor (replace the email):

```sql
UPDATE public.profiles
SET role = 'admin'
WHERE email = 'you@example.com';
```

Sign out and back in. The account now lands on `/admin` and can manage
document types and requests.

## 6. Verify the core flows

1. Register a second resident and confirm the email.
2. Submit a request with front/back ID images and an optional extra document.
3. Confirm the request appears with a `BRG-YYYY-######` tracking number.
4. As the admin, open **Requests**, view the uploaded ID images, upload a
   signed document, and move the request through `processing` →
   `ready_for_pickup` → `completed`.
5. As the resident, cancel a different pending request and confirm the status
   history records it.

If staff cannot see IDs, re-check that `profiles.role` is `admin`/`encoder`/
`captain` for that account; storage access is based on the profile role.

## 7. Deploy to Vercel

Set these environment variables for Production and Preview:

```dotenv
VITE_SUPABASE_URL=https://abcdefgh.supabase.co
VITE_SUPABASE_ANON_KEY=your-anon-key
VITE_SITE_URL=https://your-app.vercel.app
VITE_PAYMENTS_ENABLED=false
```

Redeploy, then add the production URLs to the Supabase Auth redirect list.

## 8. Re-enabling online payments later

The schema already has payment columns and the `payments` table, and the
Stripe Edge Functions are still in the repository. To turn payments back on:

1. Deploy the functions and set `STRIPE_SECRET_KEY` and `APP_URL` as function
   secrets (see [EDGE_FUNCTIONS_SETUP.md](EDGE_FUNCTIONS_SETUP.md)).
2. Set `VITE_PAYMENTS_ENABLED=true` in the frontend environment.
3. Redeploy the frontend.

Until then, the UI shows fees and labels payment as "Pay at the barangay hall",
and `/checkout` renders a notice instead of calling Stripe.
