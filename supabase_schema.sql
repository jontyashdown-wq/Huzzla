-- ============================================================================
-- Huzzla's Circle — Supabase Postgres Schema & Row Level Security (RLS)
-- Paste into Supabase Dashboard → SQL Editor → Run
-- ============================================================================

create extension if not exists "pgcrypto";

-- 1. Member Profiles (mirrors auth.users)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null unique,
  full_name text,
  role text not null default 'member' check (role in ('member', 'admin')),
  tier text not null default 'Observer' check (tier in ('Observer', 'Inner Circle', 'Syndicate Desk')),
  status text not null default 'active' check (status in ('active', 'revoked')),
  created_at timestamptz not null default now()
);

-- Helper: check if current signed-in user is an admin
create or replace function public.is_admin()
returns boolean language sql security definer stable as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and role = 'admin' and status = 'active'
  );
$$;

-- 2. Subscription Invitation Requests (from the Access page)
create table if not exists public.invitations (
  id uuid primary key default gen_random_uuid(),
  full_name text not null,
  email text not null,
  tier text not null check (tier in ('Observer', 'Inner Circle', 'Syndicate Desk')),
  books_tracked text default 'Not specified',
  status text not null default 'Pending' check (status in ('Pending', 'Approved', 'Declined')),
  reviewed_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);

-- 3. Live Tips & Cross-Book Comparisons
create table if not exists public.live_tips (
  id uuid primary key default gen_random_uuid(),
  sport text not null,
  league text not null,
  match_name text not null,
  selection text not null,
  best_book text not null,
  best_odds numeric(6,2) not null,
  market_avg numeric(6,2) not null,
  edge_pct numeric(5,2) not null,
  confidence smallint not null default 4 check (confidence between 1 and 5),
  status text not null default 'LIVE' check (status in ('LIVE', 'PRE', 'CLOSED')),
  books_json jsonb not null default '[]'::jsonb,
  reasoning text not null,
  updated_at timestamptz not null default now()
);

-- 4. Bookie Errors & Live Hedge Radar Alerts
create table if not exists public.radar_errors (
  id uuid primary key default gen_random_uuid(),
  signal_type text not null check (signal_type in ('Live Arb / Hedge', 'Bookie Error', 'Stale Line')),
  sport text not null,
  event_name text not null,
  headline text not null,
  book_a text not null,
  side_a text not null,
  odds_a numeric(6,2) not null,
  book_b text not null,
  side_b text not null,
  odds_b numeric(6,2) not null,
  arb_pct numeric(5,2) not null,
  urgency text not null default 'HIGH' check (urgency in ('CRITICAL', 'HIGH', 'MED')),
  reason text not null,
  active boolean not null default true,
  detected_at timestamptz not null default now()
);

-- 5. Subscription Lounge Broadcasts
create table if not exists public.lounge_posts (
  id uuid primary key default gen_random_uuid(),
  tier text not null check (tier in ('Observer', 'Inner Circle', 'Syndicate Desk')),
  author_name text not null default 'Admin Desk',
  body text not null,
  created_at timestamptz not null default now()
);

-- ============================================================================
-- Enable Row Level Security (RLS)
-- ============================================================================
alter table public.profiles enable row level security;
alter table public.invitations enable row level security;
alter table public.live_tips enable row level security;
alter table public.radar_errors enable row level security;
alter table public.lounge_posts enable row level security;

-- Profiles policies
create policy "Users view own profile" on public.profiles
  for select using (auth.uid() = id or public.is_admin());
create policy "Admins manage profiles" on public.profiles
  for all using (public.is_admin()) with check (public.is_admin());

-- Invitations policies (anyone can submit; only admins read/approve/decline)
create policy "Anyone can request access" on public.invitations
  for insert with check (true);
create policy "Admins manage invitations" on public.invitations
  for select using (public.is_admin());
create policy "Admins update invitations" on public.invitations
  for update using (public.is_admin()) with check (public.is_admin());

-- Live tips & Radar policies (public read or tighten to authenticated members)
create policy "Public read live tips" on public.live_tips
  for select using (true);
create policy "Admins manage live tips" on public.live_tips
  for all using (public.is_admin()) with check (public.is_admin());

create policy "Public read radar errors" on public.radar_errors
  for select using (active = true or public.is_admin());
create policy "Admins manage radar errors" on public.radar_errors
  for all using (public.is_admin()) with check (public.is_admin());

-- Lounge posts (members only see their tier or lower; admins see all)
create policy "Tier-gated lounge reads" on public.lounge_posts
  for select using (
    public.is_admin()
    or tier = 'Observer'
    or exists (
      select 1 from public.profiles p
      where p.id = auth.uid()
        and p.status = 'active'
        and (
          (lounge_posts.tier = 'Inner Circle' and p.tier in ('Inner Circle', 'Syndicate Desk'))
          or (lounge_posts.tier = 'Syndicate Desk' and p.tier = 'Syndicate Desk')
        )
    )
  );
create policy "Admins post to lounges" on public.lounge_posts
  for all using (public.is_admin()) with check (public.is_admin());
