-- Run this in Supabase: SQL Editor -> New query, AFTER you created the admin user
-- in Authentication -> Users -> Add user (tick "Auto Confirm User").
-- Replace the e-mail below with the admin's e-mail, then click Run.
update public.profiles
   set role = 'admin', status = 'active', name = 'Admin'
 where ident = 'PUT-THE-ADMIN-EMAIL-HERE';
