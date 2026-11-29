-- Apply after accountability_setup.sql and the app's player_saves setup.
begin;

create table if not exists public.friend_study_activity (
  user_id uuid not null references auth.users(id) on delete cascade,
  session_key text not null,
  subject text not null,
  started_at timestamptz not null,
  ended_at timestamptz not null,
  duration_seconds integer not null check (duration_seconds > 0),
  source text not null,
  primary key (user_id, session_key)
);
create index if not exists friend_study_activity_recent
  on public.friend_study_activity (user_id, ended_at desc, session_key);

-- A recipient can change a request's status only. Keep the participants fixed
-- because the acceptance trigger uses their IDs to grant friendship access.
revoke update on public.friend_requests from public, anon, authenticated;
grant update (status) on public.friend_requests to authenticated;

grant select on public.friendships to authenticated;
grant select (user_id, display_name, invite_code), update (display_name)
  on public.hunter_profiles to authenticated;

alter table public.friend_study_activity enable row level security;
revoke all on public.friend_study_activity from public, anon, authenticated;
grant select, insert, update, delete on public.friend_study_activity to authenticated;

-- Restrictive policies also bound older permissive policies on existing installs.
drop policy if exists activity_access on public.friend_study_activity;
create policy activity_access on public.friend_study_activity for all to authenticated
  using (true) with check (true);
drop policy if exists activity_read_scope on public.friend_study_activity;
create policy activity_read_scope on public.friend_study_activity as restrictive for select to authenticated
  using (user_id = (select auth.uid()) or exists (
    select 1 from public.friendships f
    where f.user_a = least((select auth.uid()), friend_study_activity.user_id)
      and f.user_b = greatest((select auth.uid()), friend_study_activity.user_id)
  ));
drop policy if exists activity_insert_owner on public.friend_study_activity;
create policy activity_insert_owner on public.friend_study_activity as restrictive for insert to authenticated
  with check (user_id = (select auth.uid()));
drop policy if exists activity_update_owner on public.friend_study_activity;
create policy activity_update_owner on public.friend_study_activity as restrictive for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists activity_delete_owner on public.friend_study_activity;
create policy activity_delete_owner on public.friend_study_activity as restrictive for delete to authenticated
  using (user_id = (select auth.uid()));

create table if not exists public.pomodoro_live_presence (
  user_id uuid primary key references auth.users(id) on delete cascade,
  subject text not null, mode text not null, status text not null,
  remaining_seconds integer not null, duration_seconds integer not null,
  phase_started_at timestamptz, phase_ends_at timestamptz,
  updated_at timestamptz not null default now()
);
alter table public.pomodoro_live_presence add column if not exists sharing_enabled boolean not null default true;
alter table public.pomodoro_live_presence enable row level security;
revoke all on public.pomodoro_live_presence from public, anon, authenticated;
grant select, insert, update on public.pomodoro_live_presence to authenticated;
drop policy if exists live_access on public.pomodoro_live_presence;
create policy live_access on public.pomodoro_live_presence for all to authenticated
  using (true) with check (true);
drop policy if exists live_read_scope on public.pomodoro_live_presence;
create policy live_read_scope on public.pomodoro_live_presence as restrictive for select to authenticated
  using (user_id = (select auth.uid()) or (sharing_enabled and exists (
    select 1 from public.friendships f
    where f.user_a = least((select auth.uid()), pomodoro_live_presence.user_id)
      and f.user_b = greatest((select auth.uid()), pomodoro_live_presence.user_id)
  )));
drop policy if exists live_insert_owner on public.pomodoro_live_presence;
create policy live_insert_owner on public.pomodoro_live_presence as restrictive for insert to authenticated
  with check (user_id = (select auth.uid()));
drop policy if exists live_update_owner on public.pomodoro_live_presence;
create policy live_update_owner on public.pomodoro_live_presence as restrictive for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- Honor the saved preference even when an older browser publishes a timer.
create or replace function public.apply_live_study_preference()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  new.sharing_enabled := coalesce((select s.player_data #>> '{accountabilityPrefs,shareStatus}'
    from public.player_saves s where s.user_id = new.user_id), 'true') <> 'false';
  return new;
end;
$$;
revoke all on function public.apply_live_study_preference() from public, anon;
drop trigger if exists apply_live_study_preference on public.pomodoro_live_presence;
create trigger apply_live_study_preference before insert or update on public.pomodoro_live_presence
  for each row execute function public.apply_live_study_preference();

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
      and schemaname = 'public' and tablename = 'pomodoro_live_presence') then
    alter publication supabase_realtime add table public.pomodoro_live_presence;
  end if;
end;
$$;

-- Project only the fields the existing friend activity panel displays.
create or replace function public.study_activity_rows(sessions jsonb)
returns table (session_key text, subject text, started_at timestamptz, ended_at timestamptz,
               duration_seconds integer, source text)
language plpgsql stable security invoker set search_path = '' set timezone = 'UTC' as $$
declare item jsonb;
begin
  if jsonb_typeof(sessions) is distinct from 'array' then return; end if;
  for item in select value from jsonb_array_elements(sessions) loop
    begin
      ended_at := (item->>'completedAt')::timestamptz;
      duration_seconds := round(coalesce(nullif((item->>'seconds')::numeric, 0),
                                         (item->>'minutes')::numeric * 60))::integer;
      if ended_at is null or not isfinite(ended_at) or coalesce(duration_seconds, 0) < 1 then continue; end if;
      started_at := ended_at - duration_seconds * interval '1 second';
    exception when data_exception then
      continue; -- A malformed legacy entry must not block another session or a save.
    end;
    subject := left(coalesce(nullif(item->>'subject', ''), 'Other'), 80);
    session_key := coalesce(nullif(item->>'id', ''),
      'legacy:' || to_char(ended_at, 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') || ':' ||
      coalesce(nullif(item->>'subject', ''), 'study'));
    -- Keep the source values accepted by previously installed activity tables.
    source := case when item->>'source' = 'study-together' then 'study-together' else 'pomodoro' end;
    return next;
  end loop;
end;
$$;
revoke all on function public.study_activity_rows(jsonb) from public, anon;
grant execute on function public.study_activity_rows(jsonb) to authenticated;

create or replace function public.sync_saved_study_activity()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  previous_sessions jsonb;
  previous_prefs text;
  share_live boolean := (new.player_data #>> '{accountabilityPrefs,shareStatus}') is distinct from 'false';
  hunter_name text := nullif(trim(new.player_data->>'profileName'), '');
  sessions jsonb := new.player_data->'studySessions';
begin
  if tg_op = 'UPDATE' then
    previous_sessions := old.player_data->'studySessions';
    previous_prefs := old.player_data #>> '{accountabilityPrefs,shareStatus}';
  end if;
  if previous_prefs is distinct from (new.player_data #>> '{accountabilityPrefs,shareStatus}') then
    update public.pomodoro_live_presence set sharing_enabled = share_live
      where user_id = new.user_id and sharing_enabled is distinct from share_live;
  end if;
  if hunter_name is not null and (tg_op = 'INSERT' or old.player_data->>'profileName' is distinct from new.player_data->>'profileName') then
    update public.hunter_profiles set display_name = left(hunter_name, 32)
      where user_id = new.user_id and display_name is distinct from left(hunter_name, 32);
  end if;
  if sessions is not distinct from previous_sessions then return new; end if;
  if tg_op = 'UPDATE' then
    -- Remove only entries explicitly removed from this save, e.g. an undone habit.
    delete from public.friend_study_activity a
    where a.user_id = new.user_id and a.session_key in (
      select session_key from public.study_activity_rows(previous_sessions)
      except select session_key from public.study_activity_rows(sessions)
    );
  end if;
  insert into public.friend_study_activity as a
    (user_id, session_key, subject, started_at, ended_at, duration_seconds, source)
  select distinct on (r.session_key) new.user_id, r.* from public.study_activity_rows(sessions) r
  on conflict (user_id, session_key) do update set
    (subject, started_at, ended_at, duration_seconds, source) =
    (excluded.subject, excluded.started_at, excluded.ended_at, excluded.duration_seconds, excluded.source)
  where (a.subject, a.started_at, a.ended_at, a.duration_seconds, a.source) is distinct from
        (excluded.subject, excluded.started_at, excluded.ended_at, excluded.duration_seconds, excluded.source);
  return new;
end;
$$;
revoke all on function public.sync_saved_study_activity() from public, anon;
drop trigger if exists sync_saved_study_activity on public.player_saves;
create trigger sync_saved_study_activity after insert or update of player_data on public.player_saves
  for each row execute function public.sync_saved_study_activity();

-- Restore already-synced history even if the owner never opens the app again.
insert into public.friend_study_activity
  (user_id, session_key, subject, started_at, ended_at, duration_seconds, source)
select s.user_id, r.* from public.player_saves s
cross join lateral public.study_activity_rows((s.player_data->'studySessions')::jsonb) r
on conflict (user_id, session_key) do nothing;

update public.pomodoro_live_presence p set sharing_enabled = false
  from public.player_saves s where s.user_id = p.user_id
  and s.player_data #>> '{accountabilityPrefs,shareStatus}' = 'false' and p.sharing_enabled;
update public.hunter_profiles p set display_name = left(trim(s.player_data->>'profileName'), 32)
  from public.player_saves s where s.user_id = p.user_id
  and nullif(trim(s.player_data->>'profileName'), '') is not null
  and p.display_name is distinct from left(trim(s.player_data->>'profileName'), 32);

notify pgrst, 'reload schema';
commit;
