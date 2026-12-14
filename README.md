# Barangay System

A React application for resident document requests and staff administration, backed by Supabase.

## Getting started

1. Install a supported Node.js version and npm.
2. Install dependencies:

   ```sh
   npm install
   ```

3. Create a `.env.local` file in the repository root:

   ```dotenv
   VITE_SUPABASE_URL=https://your-project.supabase.co
   VITE_SUPABASE_ANON_KEY=your-supabase-anon-key
   VITE_SITE_URL=http://localhost:5173
   VITE_PAYMENTS_ENABLED=false
   ```

   `VITE_SITE_URL` is optional; when omitted, the app uses the current browser origin.
   Online payments are currently disabled: the UI still shows fees, but no Stripe
   request is made while `VITE_PAYMENTS_ENABLED=false`.
4. Start the development server:

   ```sh
   npm run dev
   ```

The Supabase URL and anon key are public client configuration. Never put a Supabase service-role key or Stripe secret in a `VITE_*` variable or commit it. Configure backend secrets in the Supabase project.

## Project layout

```text
docs/                  Setup, deployment, and feature guides
src/
  components/
    admin/             Staff dashboard and management screens
    auth/              Registration, login, and password flows
    layout/            Shared page layouts
    payment/           Checkout UI
    shared/             Reusable UI components
    user/              Resident pages and requests
  lib/                 Supabase client
  services/            Auth and application services
  utils/               Shared utilities
supabase/
  functions/           Supabase Edge Functions
  sql/                 Manual schema and repair scripts
```

`src/App.jsx` defines the application routes. Feature screens are grouped under `src/components/`, with shared integrations and helpers kept in `src/lib/`, `src/services/`, and `src/utils/`.

## Database and backend

- Read the [documentation index](docs/README.md) before configuring or deploying the app.
- Apply [`supabase/migrations/`](supabase/migrations/) in order to a fresh Supabase
  project. `20261214000000_init.sql` creates the tables, RLS policies, triggers,
  storage buckets, and seed data the app expects.
- Files in [`supabase/legacy/`](supabase/legacy/) are old one-off scripts kept for
  reference. Do not run them against a new database.
- Put new incremental database migrations in `supabase/migrations/` using timestamped filenames.
- Payment checkout and verification run in [`supabase/functions/`](supabase/functions/). Online
  payments are disabled for now; when re-enabling them, configure `STRIPE_SECRET_KEY` and
  `APP_URL` as Supabase function secrets and set `VITE_PAYMENTS_ENABLED=true`. Deploy the
  functions using the [Edge Functions guide](docs/EDGE_FUNCTIONS_SETUP.md).

## Common commands

```sh
npm run dev       # Start the Vite development server
npm run build     # Create a production build in dist/
npm run preview   # Preview the production build locally
npm run lint      # Run ESLint
```

The project does not currently define an automated test script.
