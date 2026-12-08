-- Workzen initial production database schema for Supabase (PostgreSQL)
-- Run this entire file in Supabase SQL Editor. Review before production launch.
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.jobs (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null references public.profiles(id) on delete restrict,
  title text not null check (char_length(title) between 4 and 120),
  category text not null check (category in ('Data Entry','Writing','Design','Translation','Programming','Research','Other')),
  description text not null check (char_length(description) between 20 and 5000),
  budget_usd numeric(12,2) not null check (budget_usd >= 1 and budget_usd <= 1000000),
  status text not null default 'open' check (status in ('open','in_progress','completed','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.applications (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs(id) on delete cascade,
  worker_id uuid not null references public.profiles(id) on delete restrict,
  cover_letter text not null default '' check (char_length(cover_letter) <= 3000),
  status text not null default 'pending' check (status in ('pending','accepted','rejected','withdrawn')),
  created_at timestamptz not null default now(),
  unique(job_id, worker_id)
);

create index if not exists jobs_status_created_idx on public.jobs(status, created_at desc);
create index if not exists jobs_client_idx on public.jobs(client_id);
create index if not exists applications_worker_idx on public.applications(worker_id, created_at desc);
create index if not exists applications_job_idx on public.applications(job_id);

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, full_name)
  values (new.id, coalesce(new.raw_user_meta_data ->> 'full_name', ''))
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

alter table public.profiles enable row level security;
alter table public.jobs enable row level security;
alter table public.applications enable row level security;

drop policy if exists "Profiles are viewable by everyone" on public.profiles;
create policy "Profiles are viewable by everyone" on public.profiles for select using (true);
drop policy if exists "Users update own profile" on public.profiles;
create policy "Users update own profile" on public.profiles for update to authenticated using (auth.uid() = id) with check (auth.uid() = id);

-- Anyone can view open jobs; signed-in owners can also view their own closed jobs.
drop policy if exists "Open jobs are public and clients see own jobs" on public.jobs;
create policy "Open jobs are public and clients see own jobs" on public.jobs for select using (status = 'open' or auth.uid() = client_id);
drop policy if exists "Authenticated users can post own jobs" on public.jobs;
create policy "Authenticated users can post own jobs" on public.jobs for insert to authenticated with check (auth.uid() = client_id);
drop policy if exists "Clients update own jobs" on public.jobs;
create policy "Clients update own jobs" on public.jobs for update to authenticated using (auth.uid() = client_id) with check (auth.uid() = client_id);

-- Workers see their own applications. A client sees applications to jobs they own.
drop policy if exists "Workers and job owners view applications" on public.applications;
create policy "Workers and job owners view applications" on public.applications for select to authenticated using (
  auth.uid() = worker_id or exists (select 1 from public.jobs j where j.id = job_id and j.client_id = auth.uid())
);
drop policy if exists "Workers apply as themselves" on public.applications;
create policy "Workers apply as themselves" on public.applications for insert to authenticated with check (
  auth.uid() = worker_id and exists (select 1 from public.jobs j where j.id = job_id and j.status = 'open' and j.client_id <> auth.uid())
);
drop policy if exists "Job owners update application status" on public.applications;
create policy "Job owners update application status" on public.applications for update to authenticated using (
  exists (select 1 from public.jobs j where j.id = job_id and j.client_id = auth.uid())
) with check (
  exists (select 1 from public.jobs j where j.id = job_id and j.client_id = auth.uid())
);

-- Important: no wallet balance or payout table is exposed to browser writes.
-- Real escrow, commission, refunds and withdrawals must be implemented server-side
-- with a verified payment-provider webhook and immutable ledger before accepting money.
