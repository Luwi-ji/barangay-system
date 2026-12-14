# Legacy SQL scripts (do not run)

These files are the historical, hand-run scripts that built and patched the
original database. They overlap, contradict each other, and some use outdated
column names and status values (`Pending`/`Cancelled` instead of lowercase).

They are kept for reference only.

**Use the migrations instead:**

- `supabase/migrations/20261214000000_init.sql` is the single canonical schema
  for a fresh project.

Do not apply files from this folder to a new database. If you are recovering
data from an old project, read the relevant script to understand what changed,
then translate it into a new timestamped file under `supabase/migrations/`.
