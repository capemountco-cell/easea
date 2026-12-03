# Cloud backend for sync and quality tracking

The app (`apple/Easea/Services/Cloud.swift`, `CloudSync.swift`, `QualityReporter.swift`) talks to
the backend directly over its REST API with the publishable key. Row-level security is what
keeps each user's data private, so these policies are required, not optional.

## Live setup (2026-12-01)

Lovable Cloud couldn't be enabled (not enough credits), so the backend lives in the owner's own
Supabase project **fillsign** (`qxicmbqqyedtggaowvrr`, org "Next", free plan), shared with that
app, with everything prefixed `vidmate_`:

- table `public.vidmate_projects`, table `public.vidmate_edit_quality`, bucket `vidmate-media`,
  trigger function `public.vidmate_touch_updated_at`; migration `vidmate_sync_and_quality`.
- Same columns and policies as below. Verified with two test users: owner upload, upsert, pull,
  download and delete work; the other user can't read or overwrite; anonymous reports insert
  but can't be read.
- Sign-in emails use the project's default templates (shared with fillsign). The app accepts the
  6-digit code or the pasted sign-in link. For a nicer email, add `Your code: {{ .Token }}` to the
  Magic Link and Confirm signup templates (Authentication → Emails in the Supabase dashboard).
- Free-plan limits: 50 MB per file (bigger videos are skipped with a message; the rest still
  syncs), 1 GB storage, and Supabase's built-in email sender allows only a few emails per hour.
  Upgrading the org to Pro, or adding custom SMTP, lifts these.

## Original request for Lovable (kept for a later move to Lovable Cloud)

Enable Lovable Cloud for this project, then set up the following. No UI changes to the website.

1. **Auth: email one-time code.** Enable email sign-in with a 6-digit code (OTP). Edit the
   magic-link and sign-up email templates so they show the code (`{{ .Token }}`) prominently,
   e.g. subject "Your Vidmate code" and body "Your sign-in code is {{ .Token }}". New users are
   created on first sign-in.

2. **Table `public.synced_projects`** (one row per project per user):
   - `id uuid primary key` (the client sets it to the project's id)
   - `user_id uuid not null default auth.uid() references auth.users(id) on delete cascade`
   - `title text not null default ''`
   - `document jsonb not null default '{}'::jsonb`
   - `media jsonb not null default '[]'::jsonb`
   - `deleted boolean not null default false`
   - `created_at timestamptz not null default now()`
   - `updated_at timestamptz not null default now()`, set to `now()` by a BEFORE INSERT OR UPDATE
     trigger, so the server clock orders changes
   - index on `(user_id, updated_at)`
   - RLS on. Policies for the `authenticated` role: select, insert, update and delete only where
     `user_id = auth.uid()` (insert/update with check `user_id = auth.uid()`). Nothing for `anon`.
   - Clients upsert with `POST /rest/v1/synced_projects` and
     `Prefer: resolution=merge-duplicates`, so the update policy must allow the owner's upsert.

3. **Storage bucket `project-media`**: private, the largest file size limit the plan allows
   (videos are often 100 MB–2 GB), any video MIME type. Policies for `authenticated`: select,
   insert, update and delete objects in this bucket only where
   `(storage.foldername(name))[1] = auth.uid()::text` (paths are `<user id>/<project id>/<file>`).

4. **Table `public.edit_quality`** (anonymous edit metrics, insert-only):
   - `id bigint generated always as identity primary key`
   - `created_at timestamptz not null default now()`
   - `kind text not null check (kind in ('cut','export'))`
   - `install_id uuid not null`, `edit_id uuid not null`
   - `app_version text`, `platform text`, `editor text`, `pace text`
   - `footage_sec real`, `final_sec real`
   - `source_count int`, `clip_count int`, `word_count int`
   - `retakes_removed int`, `fillers_removed int`, `heard_retakes int`
   - `user_edits int`, `re_edits int`, `captions boolean`
   - RLS on. One policy: `anon` and `authenticated` may INSERT (with check true). No select,
     update or delete policies for clients. Index on `created_at`.

Reply with the project URL and the publishable (anon) key.

## Reading the quality data

Supabase SQL (MCP `execute_sql` on project `qxicmbqqyedtggaowvrr`), for example:

```sql
select editor, count(*) filter (where kind='cut') as cuts,
       avg(final_sec / nullif(footage_sec, 0)) filter (where kind='cut') as kept_share,
       avg(user_edits) filter (where kind='export') as hand_edits_before_export,
       avg((re_edits > 0)::int) filter (where kind='export') as re_edit_rate,
       count(distinct edit_id) filter (where kind='export')::float
         / nullif(count(distinct edit_id) filter (where kind='cut'), 0) as export_rate
from vidmate_edit_quality where created_at > now() - interval '7 days' group by editor;
```

Fewer hand edits, fewer re-edits and a higher export rate mean the automatic cut was right.
