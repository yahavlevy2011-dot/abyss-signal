-- TIDRA launcher presence migration for Supabase.
-- Run from the Supabase SQL Editor as the project database owner (postgres).
-- Safe to rerun. Does not replace or alter the existing names view.

-- Profiles heartbeat used as the compatibility fallback by older clients.
alter table public.profiles
    add column if not exists last_seen timestamptz;

grant update (last_seen) on table public.profiles to authenticated;

-- Add a self-only update policy without replacing existing profile policies.
do $$
begin
    if not exists (
        select 1 from pg_policies
        where schemaname = 'public'
          and tablename = 'profiles'
          and policyname = 'TIDRA own heartbeat update'
    ) then
        execute 'create policy "TIDRA own heartbeat update" on public.profiles '
             || 'for update to authenticated using (id = auth.uid()) '
             || 'with check (id = auth.uid())';
    end if;
end
$$;

-- Per-launcher sessions let multiple machines share one TIDRA account.
create table if not exists public.online_users (
    user_id uuid not null references public.profiles(id) on delete cascade,
    session_id uuid,
    last_heartbeat timestamptz default now()
);

-- Upgrade an existing table without assuming its original constraint layout.
alter table public.online_users
    add column if not exists session_id uuid;
alter table public.online_users
    add column if not exists last_heartbeat timestamptz default now();

update public.online_users
set session_id = gen_random_uuid()
where session_id is null;

update public.online_users
set last_heartbeat = now()
where last_heartbeat is null;

alter table public.online_users
    alter column session_id set not null;
alter table public.online_users
    alter column last_heartbeat set default now();
alter table public.online_users
    alter column last_heartbeat set not null;

-- Remove duplicate session rows before enforcing the upsert key.
with duplicates as (
    select ctid,
           row_number() over (
               partition by user_id, session_id
               order by last_heartbeat desc, ctid desc
           ) as rn
    from public.online_users
)
delete from public.online_users as presence
using duplicates
where presence.ctid = duplicates.ctid
  and duplicates.rn > 1;

-- Keep a composite primary key where one already exists. Replace older
-- single-column primary keys that would block multiple launcher sessions.
do $$
declare
    current_pk text;
    current_columns text[];
begin
    select c.conname, array_agg(a.attname::text order by k.ordinality)
      into current_pk, current_columns
    from pg_constraint c
    cross join lateral unnest(c.conkey) with ordinality as k(attnum, ordinality)
    join pg_attribute a
      on a.attrelid = c.conrelid and a.attnum = k.attnum
    where c.conrelid = 'public.online_users'::regclass
      and c.contype = 'p'
    group by c.conname;

    if current_pk is not null
       and current_columns is distinct from array['user_id', 'session_id'] then
        execute format('alter table public.online_users drop constraint %I', current_pk);
        current_pk := null;
    end if;

    if current_pk is null then
        execute 'alter table public.online_users add constraint online_users_pkey primary key (user_id, session_id)';
    end if;
end
$$;

alter table public.online_users enable row level security;

drop policy if exists "online users can be seen by signed-in players"
    on public.online_users;
create policy "online users can be seen by signed-in players"
    on public.online_users for select to authenticated using (true);

drop policy if exists "users manage their own live presence"
    on public.online_users;
create policy "users manage their own live presence"
    on public.online_users for all to authenticated
    using (user_id = auth.uid())
    with check (user_id = auth.uid());

grant select, insert, update, delete on table public.online_users to authenticated;

-- Presence records are temporary. Clear old sessions left by closed/crashed launchers.
delete from public.online_users
where last_heartbeat < now() - interval '60 seconds'
   or last_heartbeat > now() + interval '10 seconds';
