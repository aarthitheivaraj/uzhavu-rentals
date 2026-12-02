-- =====================================================================
-- Uzhavu Rentals: database setup for Supabase
-- Run this whole file ONCE in Supabase: SQL Editor -> New query -> Run
-- =====================================================================

-- ---------- 1. Tables ------------------------------------------------

create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  role        text not null check (role in ('farmer','vendor','admin')),
  name        text not null,
  ident       text not null,                       -- mobile number or e-mail the user typed
  town        text not null default 'tnj',
  status      text not null default 'active' check (status in ('active','pending','blocked')),
  proof_state text not null default 'none' check (proof_state in ('none','submitted','rejected','verified')),
  proof_path  text,                                -- file path in the PRIVATE "proofs" bucket
  created_at  timestamptz not null default now()
);

create table if not exists public.equipment (
  id         text primary key,
  vendor     uuid not null references public.profiles(id) on delete cascade,
  name       text not null,
  brand      text not null,
  model      text not null,
  year       int  not null,
  cat        text not null,
  town       text not null,
  area       text not null,
  lat        double precision not null,
  lng        double precision not null,
  rate       int  not null default 0,              -- set by the server from category + year
  op_rate    int  not null default 0,
  del_km     int  not null default 0,
  photo      text,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.bookings (
  id         text primary key,
  eq         text references public.equipment(id) on delete set null,
  farmer     uuid not null references public.profiles(id) on delete cascade,
  vendor     uuid not null references public.profiles(id) on delete cascade,
  date       date not null,
  start      text not null check (start ~ '^[0-2][0-9]:[0-5][0-9]$'),
  hours      int  not null check (hours between 1 and 72),
  rate       int  not null default 0,
  rental     int  not null default 0,
  op_amt     int  not null default 0,
  with_op    boolean not null default false,
  del        int  not null default 0,
  km         int  not null default 0,
  sub        int  not null default 0,
  fee        int  not null default 0,
  total      int  not null default 0,
  status     text not null default 'pending'
             check (status in ('pending','confirmed','completed','rejected','cancelled')),
  rating     int  check (rating between 1 and 5),
  method     text not null default 'upi',
  ref        text,
  created_at timestamptz not null default now()
);

create table if not exists public.complaints (
  id         text primary key,
  booking    text not null references public.bookings(id) on delete cascade,
  farmer     uuid not null references public.profiles(id) on delete cascade,
  vendor     uuid not null references public.profiles(id) on delete cascade,
  reason     text not null,
  body       text not null check (char_length(body) between 5 and 1000),
  status     text not null default 'open' check (status in ('open','resolved')),
  note       text not null default '',
  date       date not null default current_date,
  created_at timestamptz not null default now()
);

create index if not exists bookings_eq_date_idx on public.bookings (eq, date);
create index if not exists bookings_farmer_idx  on public.bookings (farmer);
create index if not exists bookings_vendor_idx  on public.bookings (vendor);
create index if not exists equipment_vendor_idx on public.equipment (vendor);

-- ---------- 2. Helper functions --------------------------------------

create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as
$$ select role from public.profiles where id = auth.uid() $$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((select role = 'admin' from public.profiles where id = auth.uid()), false) $$;

create or replace function public.vendor_ok() returns boolean
language sql stable security definer set search_path = public as
$$ select exists (select 1 from public.profiles
                  where id = auth.uid() and role = 'vendor'
                    and status = 'active' and proof_state = 'verified') $$;

create or replace function public.farmer_ok() returns boolean
language sql stable security definer set search_path = public as
$$ select exists (select 1 from public.profiles
                  where id = auth.uid() and role = 'farmer' and status = 'active') $$;

-- price per hour = base rate of the type x (1 - 5% per year of age), minimum 45%, rounded to Rs 10
create or replace function public.price_rate(p_cat text, p_year int) returns int
language sql immutable as $$
  select greatest(50, (round((
    (case p_cat when 'tractor' then 750 when 'harvester' then 2800 when 'rotavator' then 800
                when 'plough' then 450 when 'sprayer' then 1100 when 'seeder' then 550
                when 'transplanter' then 1500 when 'pump' then 230 when 'thresher' then 900
                else 500 end)
    * greatest(0.45, 1 - 0.05 * greatest(0, extract(year from now())::int - p_year))
    / 10)::numeric))::int * 10)
$$;

-- ---------- 3. New user -> profile (role is limited to farmer / vendor) ----

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare r text := coalesce(new.raw_user_meta_data->>'role', 'farmer');
begin
  if r not in ('farmer','vendor') then r := 'farmer'; end if;   -- nobody can sign up as admin
  insert into public.profiles (id, role, name, ident, town, status)
  values (new.id, r,
          left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''), 'User'), 80),
          left(coalesce(nullif(new.raw_user_meta_data->>'ident', ''), new.email), 80),
          left(coalesce(nullif(new.raw_user_meta_data->>'town', ''), 'tnj'), 20),
          case when r = 'vendor' then 'pending' else 'active' end);
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- 4. Guards (the server decides what each role may change) -----

-- profiles: a normal user can only submit a proof; role/status/name can never be changed by the user
create or replace function public.profiles_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.is_admin() then return new; end if;   -- SQL editor / admin
  new.id := old.id; new.role := old.role; new.name := old.name; new.ident := old.ident;
  new.town := old.town; new.status := old.status; new.created_at := old.created_at;
  if new.proof_state = 'submitted' and old.proof_state in ('none','rejected') then
    -- allowed: submit a proof (path must be inside the user's own folder)
    if new.proof_path is null or split_part(new.proof_path, '/', 1) <> auth.uid()::text then
      raise exception 'errProofPath';
    end if;
  else
    new.proof_state := old.proof_state;
    new.proof_path  := old.proof_path;
  end if;
  return new;
end $$;
drop trigger if exists profiles_guard_t on public.profiles;
create trigger profiles_guard_t before update on public.profiles
  for each row execute function public.profiles_guard();

-- equipment: price is always calculated by the server, owner cannot be changed
create or replace function public.equipment_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.year < 2000 or new.year > extract(year from now())::int then raise exception 'errYear'; end if;
  if new.op_rate < 0 or new.del_km < 0 then raise exception 'errNegative'; end if;
  if tg_op = 'UPDATE' and auth.uid() is not null and not public.is_admin() then
    new.vendor := old.vendor; new.id := old.id; new.created_at := old.created_at;
  end if;
  new.rate := public.price_rate(new.cat, new.year);
  return new;
end $$;
drop trigger if exists equipment_guard_t on public.equipment;
create trigger equipment_guard_t before insert or update on public.equipment
  for each row execute function public.equipment_guard();

-- bookings: server fixes the vendor, rate and totals, and blocks double booking
create or replace function public.bookings_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare e public.equipment%rowtype; s timestamp; en timestamp; actor uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    select * into e from public.equipment where id = new.eq;
    if not found or not e.active then raise exception 'errUnavailable'; end if;
    if not exists (select 1 from public.profiles where id = e.vendor and status = 'active') then
      raise exception 'errUnavailable';
    end if;
    new.vendor := e.vendor;
    new.rate   := e.rate;
    new.rental := e.rate * new.hours;
    if new.with_op and e.op_rate > 0 then new.op_amt := e.op_rate * new.hours;
    else new.op_amt := 0; new.with_op := false; end if;
    if new.del > 0 then
      if e.del_km <= 0 or new.km <= 0 then raise exception 'errNoDelivery'; end if;
      new.del := new.km * e.del_km;
    else new.del := 0; new.km := 0; end if;
    new.sub    := new.rental + new.op_amt + new.del;
    new.fee    := round(new.sub * 0.03);
    new.total  := new.sub + new.fee;
    new.status := 'pending';
    new.rating := null;
    if new.date < current_date then raise exception 'errPast'; end if;
  else
    if actor is not null and not public.is_admin() then
      -- only status (by vendor / farmer) or rating (by farmer) may change
      declare ns text := new.status; nr int := new.rating; os text := old.status; orr int := old.rating; eqn text := new.eq;
      begin
        new := old;
        -- allowed only when the database itself clears the link after a listing is deleted
        if eqn is null and old.eq is not null and pg_trigger_depth() > 1 then new.eq := null; end if;
        if ns is distinct from os then
          if actor = old.vendor and ((os = 'pending' and ns in ('confirmed','rejected'))
                                  or (os = 'confirmed' and ns in ('completed','rejected'))) then
            new.status := ns;
          elsif actor = old.farmer and os in ('pending','confirmed') and ns = 'cancelled' then
            new.status := ns;
          else raise exception 'errTransition'; end if;
        end if;
        if nr is distinct from orr then
          if actor = old.farmer and old.status = 'completed' and orr is null and nr between 1 and 5 then
            new.rating := nr;
          else raise exception 'errRating'; end if;
        end if;
      end;
    end if;
  end if;

  -- no two active bookings of the same equipment may overlap in time
  if new.status in ('pending','confirmed') and new.eq is not null then
    perform pg_advisory_xact_lock(hashtext(new.eq));
    s  := new.date + new.start::time;
    en := s + (new.hours * interval '1 hour');
    if exists (select 1 from public.bookings b
               where b.eq = new.eq and b.id <> new.id and b.status in ('pending','confirmed')
                 and (b.date + b.start::time) < en
                 and (b.date + b.start::time) + (b.hours * interval '1 hour') > s) then
      raise exception 'errClash';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists bookings_guard_t on public.bookings;
create trigger bookings_guard_t before insert or update on public.bookings
  for each row execute function public.bookings_guard();

-- complaints: farmer files it for his own booking, only admin resolves it
create or replace function public.complaints_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare b public.bookings%rowtype;
begin
  if tg_op = 'INSERT' then
    select * into b from public.bookings where id = new.booking;
    if not found or (auth.uid() is not null and b.farmer <> auth.uid()) then raise exception 'errBooking'; end if;
    new.farmer := b.farmer; new.vendor := b.vendor;
    new.status := 'open'; new.note := ''; new.date := current_date;
  else
    new.id := old.id; new.booking := old.booking; new.farmer := old.farmer; new.vendor := old.vendor;
    new.reason := old.reason; new.body := old.body;
  end if;
  return new;
end $$;
drop trigger if exists complaints_guard_t on public.complaints;
create trigger complaints_guard_t before insert or update on public.complaints
  for each row execute function public.complaints_guard();

-- ---------- 5. Row Level Security -----------------------------------

alter table public.profiles   enable row level security;
alter table public.equipment  enable row level security;
alter table public.bookings   enable row level security;
alter table public.complaints enable row level security;

drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_admin());
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_admin()) with check (id = auth.uid() or public.is_admin());

drop policy if exists equipment_select on public.equipment;
create policy equipment_select on public.equipment for select to authenticated using (true);
drop policy if exists equipment_insert on public.equipment;
create policy equipment_insert on public.equipment for insert to authenticated
  with check (vendor = auth.uid() and public.vendor_ok());
drop policy if exists equipment_update on public.equipment;
create policy equipment_update on public.equipment for update to authenticated
  using (vendor = auth.uid() or public.is_admin()) with check (vendor = auth.uid() or public.is_admin());
drop policy if exists equipment_delete on public.equipment;
create policy equipment_delete on public.equipment for delete to authenticated
  using (vendor = auth.uid() or public.is_admin());

drop policy if exists bookings_select on public.bookings;
create policy bookings_select on public.bookings for select to authenticated
  using (farmer = auth.uid() or vendor = auth.uid() or public.is_admin());
drop policy if exists bookings_insert on public.bookings;
create policy bookings_insert on public.bookings for insert to authenticated
  with check (farmer = auth.uid() and public.farmer_ok());
drop policy if exists bookings_update on public.bookings;
create policy bookings_update on public.bookings for update to authenticated
  using (farmer = auth.uid() or vendor = auth.uid() or public.is_admin());

drop policy if exists complaints_select on public.complaints;
create policy complaints_select on public.complaints for select to authenticated
  using (farmer = auth.uid() or vendor = auth.uid() or public.is_admin());
drop policy if exists complaints_insert on public.complaints;
create policy complaints_insert on public.complaints for insert to authenticated
  with check (farmer = auth.uid() and public.farmer_ok());
drop policy if exists complaints_update on public.complaints;
create policy complaints_update on public.complaints for update to authenticated
  using (public.is_admin());

-- ---------- 6. Safe views (what other users may see) ------------------

-- names of vendors, the user himself, and farmers who booked the vendor.
create or replace view public.public_profiles as
  select p.id, p.role, p.name, p.town, p.status, p.proof_state,
         -- the phone / e-mail is shown only to the user himself, the admin, and the other side of a booking
         case when p.id = auth.uid() or public.is_admin()
                or p.id in (select b.farmer from public.bookings b where b.vendor = auth.uid())
                or p.id in (select b.vendor from public.bookings b where b.farmer = auth.uid())
              then p.ident end as ident
  from public.profiles p
  where p.role = 'vendor'
     or p.id = auth.uid()
     or public.is_admin()
     or p.id in (select b.farmer from public.bookings b where b.vendor = auth.uid());

-- which time slots are already taken (no personal details)
create or replace view public.booked_slots as
  select id, eq, date, start, hours, status
  from public.bookings where status in ('pending','confirmed');

-- average rating of each equipment
create or replace view public.equipment_ratings as
  select eq, sum(rating)::int as rs, count(rating)::int as rc
  from public.bookings where rating is not null and eq is not null group by eq;

-- ---------- 7. Permissions --------------------------------------------

revoke all on all tables in schema public from anon;
revoke all on all tables in schema public from authenticated;
grant usage on schema public to authenticated;
grant select, update            on public.profiles   to authenticated;
grant select, insert, update, delete on public.equipment  to authenticated;
grant select, insert, update    on public.bookings   to authenticated;
grant select, insert, update    on public.complaints to authenticated;
grant select on public.public_profiles, public.booked_slots, public.equipment_ratings to authenticated;

-- ---------- 8. Storage: private proofs, public equipment photos ---------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('proofs', 'proofs', false, 3145728, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = false, file_size_limit = 3145728;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', true, 3145728, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set file_size_limit = 3145728;

-- proofs: a user can upload to his own folder; only he and the admin can read
drop policy if exists proofs_insert on storage.objects;
create policy proofs_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'proofs' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists proofs_update on storage.objects;
create policy proofs_update on storage.objects for update to authenticated
  using (bucket_id = 'proofs' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists proofs_select on storage.objects;
create policy proofs_select on storage.objects for select to authenticated
  using (bucket_id = 'proofs' and ((storage.foldername(name))[1] = auth.uid()::text or public.is_admin()));

-- photos: only approved vendors upload into their own folder
drop policy if exists photos_insert on storage.objects;
create policy photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and (storage.foldername(name))[1] = auth.uid()::text and public.vendor_ok());
drop policy if exists photos_update on storage.objects;
create policy photos_update on storage.objects for update to authenticated
  using (bucket_id = 'photos' and (storage.foldername(name))[1] = auth.uid()::text and public.vendor_ok());
drop policy if exists photos_delete on storage.objects;
create policy photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists photos_select on storage.objects;
create policy photos_select on storage.objects for select to authenticated
  using (bucket_id = 'photos');
