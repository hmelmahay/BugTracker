-- ── log_bug_activity: the current, authoritative body ────────────────────────
--
-- Dumped from the live tracker database (jmmtuiwylzgqdstqztkx) on 2026-12-23
-- with pg_get_functiondef, so this file is the version that is actually running.
--
-- WHY THIS FILE EXISTS
--
-- This function has silently regressed twice, both times because someone
-- recreated it from an older copy instead of from what was live:
--
--   2026-08-15  fix_log_bug_activity_attachments_array_append
--               Fixed `v_changed || 'attachments'`, which Postgres resolved as
--               array || array and tried to parse the word as an array literal.
--               Every change to bugs.attachments failed with 22P02
--               "malformed array literal: attachments".
--   2026-08-30  log_bug_activity_with_ref
--               Added the short #id to summaries -- by recreating the function
--               from a pre-fix copy, which brought the attachments bug back.
--   2026-09-05  fix_log_bug_activity_attachments_array_append (again)
--               Re-applied the same fix on top of the ref-aware body.
--
-- So: BEFORE YOU EDIT THIS FUNCTION, dump what is live and start from that --
--   select pg_get_functiondef(oid) from pg_proc where proname = 'log_bug_activity';
-- Do not start from this file if it is older than the database. Two details are
-- easy to drop and neither fails loudly:
--   * array_append(v_changed, 'attachments'::text) -- the typed append. A bare
--     `||` with an untyped literal breaks every attachments write.
--   * NEW.ref / OLD.ref and bug_ref in the insert -- drop these and bug_activity
--     rows get a null ref and summaries lose their "#N".
--
-- The helper label functions are included so this file can rebuild the whole
-- activity path on its own. Running it is idempotent.

CREATE OR REPLACE FUNCTION public.bug_status_label(s text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case s
    when 'open'          then 'Bugs'
    when 'features-open' then 'Features'
    when 'questions'     then 'Questions'
    when 'in-progress'   then 'In Progress'
    when 'in-review'     then 'Review'
    when 'parked'        then 'Parked'
    when 'closed'        then 'Closed'
    else coalesce(s, '?')
  end;
$function$;

CREATE OR REPLACE FUNCTION public.bug_field_label(f text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case f
    when 'loe'           then 'LOE'
    when 'assigned_to'   then 'assignee'
    when 'what_was_done' then 'what was done'
    when 'how_to_test'   then 'how to test'
    else f
  end;
$function$;

CREATE OR REPLACE FUNCTION public.log_bug_activity()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_actor   text;
  v_changed text[] := '{}';
  v_summary text;
  v_action  text;
  v_title   text;
  v_bug_id  uuid;
  v_ref     integer;
  v_extra   int;
  fields    text[] := array['title','status','category','loe','severity','assigned_to',
                            'reporter','steps','notes','question','answer',
                            'what_was_done','how_to_test','feedback'];
  f         text;
  old_j     jsonb;
  new_j     jsonb;
begin
  begin
    v_actor := coalesce(auth.jwt() ->> 'email', auth.jwt() ->> 'role', 'api');
  exception when others then
    v_actor := 'api';
  end;

  if (TG_OP = 'INSERT') then
    v_action  := 'created';
    v_bug_id  := NEW.id;
    v_title   := NEW.title;
    v_ref     := NEW.ref;
    v_summary := 'Added #' || NEW.ref || ' "' || NEW.title || '" to ' || bug_status_label(NEW.status);

  elsif (TG_OP = 'DELETE') then
    v_action  := 'deleted';
    v_bug_id  := OLD.id;
    v_title   := OLD.title;
    v_ref     := OLD.ref;
    v_summary := 'Deleted #' || OLD.ref || ' "' || OLD.title || '"';

  else
    v_action := 'updated';
    v_bug_id := NEW.id;
    v_title  := NEW.title;
    v_ref    := NEW.ref;
    old_j    := to_jsonb(OLD);
    new_j    := to_jsonb(NEW);

    foreach f in array fields loop
      if (old_j ->> f) is distinct from (new_j ->> f) then
        v_changed := array_append(v_changed, f);
      end if;
    end loop;
    if to_jsonb(OLD.attachments) is distinct from to_jsonb(NEW.attachments) then
      v_changed := array_append(v_changed, 'attachments'::text);
    end if;

    if array_length(v_changed, 1) is null then
      return null;
    end if;

    if OLD.status is distinct from NEW.status then
      v_summary := 'Moved #' || NEW.ref || ' "' || NEW.title || '" ' ||
                   bug_status_label(OLD.status) || ' → ' || bug_status_label(NEW.status);
      v_extra := array_length(v_changed, 1) - 1;
      if v_extra > 0 then
        v_summary := v_summary || ' (+' || v_extra || ' other change' ||
                     case when v_extra = 1 then '' else 's' end || ')';
      end if;
    else
      select 'Updated #' || NEW.ref || ' "' || NEW.title || '" — ' ||
             string_agg(bug_field_label(x), ', ' order by ord)
        into v_summary
        from unnest(v_changed) with ordinality as t(x, ord);
    end if;
  end if;

  insert into public.bug_activity (bug_id, bug_ref, bug_title, action, summary, changed_fields, actor)
  values (v_bug_id, v_ref, v_title, v_action, v_summary, v_changed, v_actor);

  return null;
end;
$function$;

-- The trigger, for rebuilding from scratch. Already present on the live table.
-- drop trigger if exists bugs_log_activity on public.bugs;
-- CREATE TRIGGER bugs_log_activity AFTER INSERT OR DELETE OR UPDATE ON public.bugs
--   FOR EACH ROW EXECUTE FUNCTION log_bug_activity();
