-- TIDRA live launcher presence
-- Run this once in the Supabase SQL Editor.  The launcher writes one short-
-- lived row while it is open.  Clients only count rows refreshed recently, so
-- a computer that loses power or closes TIDRA cannot stay online forever.

create table if not exists public.online_users (
    user_id uuid not null references public.profiles(id) on delete cascade,
    session_id uuid not null,
    last_heartbeat timestamptz not null default now(),
    primary key (user_id, session_id)
);

-- Migrate older installations that used one row per account. This preserves
-- existing rows while allowing multiple launcher computers per account.
alter table public.online_users drop constraint if exists online_users_pkey;
alter table public.online_users add constraint online_users_pkey primary key (user_id, session_id);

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
