# Conference Room: stop writing task cards into the Stevo bug tracker

## What this is about

The Conference Room writes its coordination cards into the `bugs` table of the
Stevo bug tracker's Supabase project. That table is the Stevo **app** bug board —
bugs and feature requests for the Stevo app (and Stevo Poker). It is not a task
board for the team's general work.

Nothing about the room's coordination is wrong. It is in the wrong table. This
asks you to move it to its own table in the **same** Supabase project, using the
**same** service-role credential. Only the table name changes.

## The facts

- Project: Supabase `jmmtuiwylzgqdstqztkx`, schema `public`, table `bugs`
- Cards are written with `reporter = 'Conference room'` and `category = 'Room request'`
- 230 cards since 2026-11-10, still writing daily (10 on 2026-12-23)
- Writes arrive as `service_role`, so they bypass RLS
- The room does not fire-and-forget: all 230 cards have been updated after
  creation, 520 update events total. The room holds `bugs.id` values and
  comes back to them.

Subject matter of those 230 cards: finance app and RentCast values, LLC property
files, container sale agreements, Amazon order lookups, Steve-O roast clips,
TikTok post labels, team rosters, overnight build queues, approval threads.
Legitimate team work — but not Stevo app bugs.

Scale of the problem on the board: of the 33 active (non-closed, non-parked)
cards, 26 were room cards and 7 were real Stevo work.

## What has already been done (stopgap, not a fix)

The bug tracker front-end now hides `category = 'Room request'` from the board,
its stat counts, the activity indicator and the deploy bar. They stay viewable by
picking "Room requests" in the category filter.

**This changed nothing the room depends on.** No constraint, no trigger, no
blocked write. The room's reads, writes and updates behave exactly as before.
The cards are still in `bugs` — just not displayed. The move below is the actual
fix.

## What to build

A `room_requests` table in the same project, then point the room at it.

Columns the room actually populates today (measured across the 230 cards), so the
new table matches real usage rather than copying the bug board's dead columns:

| Column | Used | Note |
|---|---|---|
| `title` | 230 | |
| `status` | 230 | only `questions`, `in-review`, `in-progress`, `parked`, `closed` |
| `reporter` | 230 | always `Conference room` |
| `assigned_to` | 230 | the board assigns cards to Steve / Davis / Bots; the room uses the same field for routing between agents, so keep it |
| `steps` | 230 | |
| `notes` | 230 | |
| `question` | 224 | |
| `answer` | 44 | |
| `what_was_done` | 37 | |
| `how_to_test` | 21 | |
| `category` | 230 | always `Room request`; redundant once the table is separate — use it for a real topic (finance, social, poker, rentals) or drop it |
| `feedback`, `loe`, `attachments`, `severity` | 0 | not used by the room; omit |

```sql
create table public.room_requests (
  id          uuid primary key default gen_random_uuid(),
  title       text not null,
  status      text not null default 'questions',
  topic       text,              -- replaces the blanket 'Room request' category
  reporter    text,              -- 'Conference room', or the agent that filed it
  assigned_to text,              -- routing between Grok / Codex / Claude / Muse
  steps       text,
  notes       text,
  question    text,
  answer      text,
  what_was_done text,
  how_to_test text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

alter table public.room_requests enable row level security;
-- service_role bypasses RLS, so the room keeps working with no policy.
-- Add a read policy only if a human UI needs to see these.
```

## Migration order — this sequence matters

Run it in this order or in-flight cards break.

1. **Create** `room_requests`.
2. **Update the room's writer and updater** to target `room_requests`. Both
   paths — the room updates cards it already created, so changing only the
   insert path will strand every later update.
3. **Backfill**, preserving ids so any id the room is still holding resolves:
   ```sql
   insert into public.room_requests
     (id, title, status, topic, reporter, assigned_to, steps, notes,
      question, answer, what_was_done, how_to_test, created_at, updated_at)
   select id, title, status, null, reporter, assigned_to, steps, notes,
          question, answer, what_was_done, how_to_test, created_at, updated_at
   from public.bugs where category = 'Room request';
   ```
4. **Verify** the room is writing and updating in the new table and has stopped
   touching `bugs`. Check with:
   ```sql
   select max(created_at) from public.bugs where category = 'Room request';
   ```
   That timestamp must stop advancing.
5. **Only then delete** from `bugs`:
   ```sql
   delete from public.bugs where category = 'Room request';
   ```
   Note this also fires the bug board's activity trigger, writing 230 `deleted`
   rows into `bug_activity`. If that noise is unwanted, clear those rows after:
   `delete from public.bug_activity where bug_title like 'Room request:%';`

## One card to handle by hand

`a3b9d5b7-39e9-4840-b2fc-2f2c4bc1ec6d` — "Squares: the host messages everyone on a
board at once (Message everyone). LIVE 11/24 4:39". Filed by the room under
`category = 'Room request'`, but it is a genuine Stevo app item. It is closed, so
nothing is pending. **Leave it in `bugs`** and give it a real category (`Squares`)
rather than migrating it. It is the only one of the 230 like this.

## Please do not

- Block or redirect writes database-side. A CHECK constraint or an insert-
  redirect trigger breaks the room, because of the update path described above.
- Delete from `bugs` before step 4 confirms the room has moved.
- Assume the bug board's schema is a template. It carries columns the room
  never fills (`severity`, `loe`, `attachments`, `feedback`) and a `ref`
  integer that is the board's own short #id — `room_requests` should not
  copy `ref`; give it its own numbering if it wants one.

## Done looks like

- The room creates and updates its cards in `room_requests`.
- `select count(*) from public.bugs where category = 'Room request'` returns 0.
- `select max(created_at) from public.bugs where reporter = 'Conference room'`
  stops advancing.
- Nothing in the room's coordination between Grok, Codex, Claude and Muse has
  changed behaviour — same project, same credential, different table.

## Going forward

Stevo app bugs and features belong in `bugs`. Stevo Poker items are welcome there
too (the board already has a `Poker` category in active use). Everything else —
finances, rentals, social, approvals, build queues — belongs in `room_requests`.

If the room needs to file a genuine Stevo app bug, write it straight into `bugs`
with a real category (`Squares`, `Pools`, `Poker`, `Bets`, `Social`, `Core app`,
`Crash`, `feature`) and **not** `Room request` — a card marked `Room request` is
hidden from the board by default and will be missed.
