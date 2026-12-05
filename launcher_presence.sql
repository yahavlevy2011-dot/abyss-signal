-- TIDRA launcher presence (run once in the TIDRA Supabase SQL Editor)
-- This migration is idempotent. It stores account/session IDs and heartbeats,
-- not network addresses or game activity.

alter table public.profiles
    add column if not exists last_seen timestamptz;

grant update (last_seen) on public.profiles to authenticated;

drop policy if exists "profiles update self" on public.profiles;
create policy "profiles update self" on public.profiles
    for update to authenticated
    using (id = auth.uid())
    with check (id = auth.uid());

create table if not exists public.online_users (
    user_id uuid not null references public.profiles(id) on delete cascade,
    session_id uuid not null,
    last_heartbeat timestamptz not null default now(),
    primary key (user_id, session_id)
);

-- Upgrade installations that stored only one presence row per account.
alter table public.online_users drop constraint if exists online_users_pkey;
alter table public.online_users
    add constraint online_users_pkey primary key (user_id, session_id);

alter table public.online_users enable row level security;

drop policy if exists "online users can be seen by signed-in players" on public.online_users;
create policy "online users can be seen by signed-in players"
    on public.online_users for select to authenticated using (true);

drop policy if exists "users manage their own live presence" on public.online_users;
create policy "users manage their own live presence"
    on public.online_users for all to authenticated
    using (user_id = auth.uid())
    with check (user_id = auth.uid());

grant select, insert, update, delete on public.online_users to authenticated;

-- Historical session rows are retained by PostgREST unless explicitly deleted.
-- They are not proof of a currently open launcher, so remove stale records and
-- make the Table Editor helper view show active sessions only.
delete from public.online_users
where last_heartbeat < now() - interval '60 seconds'
   or last_heartbeat > now() + interval '10 seconds';

create or replace view public.online_users_with_names
with (security_invoker = true)
as
select
    online_users.user_id,
    profiles.username as tidra_name,
    profiles.avatar_id,
    online_users.last_heartbeat,
    online_users.session_id
from public.online_users
join public.profiles on profiles.id = online_users.user_id
where online_users.last_heartbeat >= now() - interval '45 seconds'
  and online_users.last_heartbeat <= now() + interval '10 seconds'
order by online_users.last_heartbeat desc;

grant select on public.online_users_with_names to authenticated;
