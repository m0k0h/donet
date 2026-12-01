-- ════════════════════════════════════════════════════════════════════════════
-- doneT: VUELTA ATRÁS de 1-migrar.sql. Devuelve todo de `donet` a `public`.
--
-- Úsalo solo si después de migrar algo no funciona y hay que volver a la versión
-- anterior de la app (la que habla con `public`). Una sola transacción, sin
-- copiar nada: los datos, también los creados después de migrar, se conservan.
-- Se puede repetir. Después, quita `donet` de Settings → API → Exposed schemas.
-- ════════════════════════════════════════════════════════════════════════════

begin;

do $$
begin
  if to_regclass('donet.tasks') is null and to_regclass('public.tasks') is null then
    raise exception 'No encuentro las tablas de doneT ni en donet ni en public';
  end if;
end;
$$;

create temp table donet_realtime_antes on commit drop as
  select tablename from pg_publication_tables
  where pubname = 'supabase_realtime' and schemaname in ('public', 'donet')
    and tablename in ('tasks', 'projects', 'task_comments', 'labels', 'task_labels',
      'households', 'household_members', 'household_invites', 'shopping_items',
      'shopping_section_memory', 'shopping_purchases',
      'google_accounts', 'google_tokens', 'google_calendars');

-- 1. Tablas de vuelta a public.
do $$
declare
  t text;
begin
  foreach t in array array[
    'tasks', 'projects', 'task_comments', 'labels', 'task_labels',
    'households', 'household_members', 'household_invites', 'shopping_items',
    'shopping_section_memory', 'shopping_purchases',
    'google_accounts', 'google_tokens', 'google_calendars'
  ] loop
    if to_regclass(format('donet.%I', t)) is not null then
      if to_regclass(format('public.%I', t)) is not null then
        raise exception 'La tabla % está a la vez en donet y en public: revisar a mano', t;
      end if;
      execute format('alter table donet.%I set schema public', t);
      raise notice 'Tabla devuelta: %', t;
    end if;
  end loop;
end;
$$;

-- 2. Funciones de vuelta a public.
do $$
declare
  f text;
begin
  foreach f in array array[
    'is_household_member(uuid)',
    'create_household(text, text)',
    'create_household_invite(uuid)',
    'household_invite_info(text)',
    'join_household(text, text)',
    'leave_household(uuid)',
    'check_household_limit()',
    'google_secret(text)',
    'google_client_id()',
    'google_connect(text, text)',
    'google_access_token(uuid)',
    'google_disconnect(uuid)'
  ] loop
    if to_regprocedure('donet.' || f) is not null then
      if to_regprocedure('public.' || f) is not null then
        raise exception 'La función % está a la vez en donet y en public: revisar a mano', f;
      end if;
      execute 'alter function donet.' || f || ' set schema public';
      raise notice 'Función devuelta: %', f;
    end if;
  end loop;
end;
$$;

-- 3. El código de las funciones vuelve a nombrar `public.tabla`.

create or replace function public.is_household_member(h uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.household_members m
    where m.household_id = h and m.user_id = (select auth.uid())
  );
$$;

create or replace function public.create_household(household_name text, member_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  h uuid;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  insert into public.households (name, created_by) values (trim(household_name), uid) returning id into h;
  insert into public.household_members (household_id, user_id, display_name) values (h, uid, trim(member_name));
  return h;
end;
$$;

create or replace function public.create_household_invite(h uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  c text := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
begin
  if not public.is_household_member(h) then raise exception 'not_member'; end if;
  insert into public.household_invites (code, household_id, created_by) values (c, h, (select auth.uid()));
  return c;
end;
$$;

create or replace function public.household_invite_info(invite_code text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select h.name from public.household_invites i
  join public.households h on h.id = i.household_id
  where i.code = upper(trim(invite_code)) and i.expires_at > now();
$$;

create or replace function public.join_household(invite_code text, member_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  h uuid;
  n int := 1;
  candidate text;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  select household_id into h from public.household_invites
  where code = upper(trim(invite_code)) and expires_at > now();
  if h is null then raise exception 'invalid_invite'; end if;
  insert into public.household_members (household_id, user_id, display_name)
  values (h, uid, trim(member_name))
  on conflict (household_id, user_id) do nothing;

  if (select count(*) from public.household_members where household_id = h) > 1
     and (select name from public.households where id = h) ~ '^Mi lista( [0-9]+)?$' then
    loop
      candidate := case when n = 1 then 'Compartida' else 'Compartida ' || n end;
      exit when not exists (
        select 1 from public.households x
        join public.household_members m on m.household_id = x.id
        where x.id <> h and x.name = candidate
          and m.user_id in (select user_id from public.household_members where household_id = h)
      );
      n := n + 1;
    end loop;
    update public.households set name = candidate where id = h;
  end if;
  return h;
end;
$$;

create or replace function public.leave_household(h uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.household_members where household_id = h and user_id = (select auth.uid());
  if not exists (select 1 from public.household_members where household_id = h) then
    delete from public.households where id = h;
  end if;
end;
$$;

create or replace function public.check_household_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.household_members
    where household_id = new.household_id and user_id = new.user_id
  ) then
    return new;
  end if;
  if (select count(*) from public.household_members where user_id = new.user_id) >= 3 then
    raise exception 'list_limit';
  end if;
  return new;
end;
$$;

create or replace function public.google_secret(secret_name text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select decrypted_secret from vault.decrypted_secrets where name = secret_name limit 1;
$$;

create or replace function public.google_client_id()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select public.google_secret('google_client_id');
$$;

create or replace function public.google_connect(code text, redirect_uri text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  cid text := public.google_secret('google_client_id');
  csecret text := public.google_secret('google_client_secret');
  res extensions.http_response;
  tok jsonb;
  info jsonb;
  acc uuid;
begin
  if uid is null then
    raise exception 'not_authenticated';
  end if;
  if cid is null or csecret is null then
    raise exception 'google_not_configured';
  end if;

  res := extensions.http_post(
    'https://oauth2.googleapis.com/token',
    'grant_type=authorization_code'
      || '&code=' || extensions.urlencode(code)
      || '&client_id=' || extensions.urlencode(cid)
      || '&client_secret=' || extensions.urlencode(csecret)
      || '&redirect_uri=' || extensions.urlencode(redirect_uri),
    'application/x-www-form-urlencoded'
  );
  if res.status <> 200 then
    raise exception 'google_token_error: %', res.content;
  end if;
  tok := res.content::jsonb;

  -- Google deja desmarcar permisos al aceptar: sin el de calendarios no sirve de nada.
  if position('calendar' in coalesce(tok ->> 'scope', '')) = 0 then
    raise exception 'google_missing_scope';
  end if;

  -- La cuenta (su email) sale del id_token que acompaña a los tokens.
  res := extensions.http_get(
    'https://oauth2.googleapis.com/tokeninfo?id_token=' || extensions.urlencode(tok ->> 'id_token')
  );
  if res.status <> 200 then
    raise exception 'google_tokeninfo_error: %', res.content;
  end if;
  info := res.content::jsonb;

  insert into public.google_accounts (user_id, email, needs_reauth)
  values (uid, info ->> 'email', false)
  on conflict (user_id, email) do update set needs_reauth = false
  returning id into acc;

  if tok ->> 'refresh_token' is null
     and not exists (select 1 from public.google_tokens where account_id = acc) then
    raise exception 'google_no_refresh_token';
  end if;

  insert into public.google_tokens (account_id, refresh_token, access_token, expires_at)
  values (
    acc,
    tok ->> 'refresh_token',
    tok ->> 'access_token',
    now() + make_interval(secs => (tok ->> 'expires_in')::int)
  )
  on conflict (account_id) do update set
    refresh_token = coalesce(excluded.refresh_token, public.google_tokens.refresh_token),
    access_token = excluded.access_token,
    expires_at = excluded.expires_at;

  return acc;
end;
$$;

create or replace function public.google_access_token(account uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tk public.google_tokens;
  res extensions.http_response;
  tok jsonb;
  new_expires timestamptz;
begin
  select t.* into tk
  from public.google_tokens t
  join public.google_accounts a on a.id = t.account_id
  where t.account_id = google_access_token.account and a.user_id = (select auth.uid());
  if not found then
    raise exception 'google_account_not_found';
  end if;

  if tk.access_token is not null and tk.expires_at > now() + interval '2 minutes' then
    return jsonb_build_object('access_token', tk.access_token, 'expires_at', tk.expires_at);
  end if;

  res := extensions.http_post(
    'https://oauth2.googleapis.com/token',
    'grant_type=refresh_token'
      || '&refresh_token=' || extensions.urlencode(tk.refresh_token)
      || '&client_id=' || extensions.urlencode(public.google_secret('google_client_id'))
      || '&client_secret=' || extensions.urlencode(public.google_secret('google_client_secret')),
    'application/x-www-form-urlencoded'
  );
  if res.status in (400, 401) then
    update public.google_accounts set needs_reauth = true where id = tk.account_id;
    return jsonb_build_object('error', 'reauth');
  end if;
  if res.status <> 200 then
    raise exception 'google_token_error: %', res.content;
  end if;
  tok := res.content::jsonb;
  new_expires := now() + make_interval(secs => (tok ->> 'expires_in')::int);

  update public.google_tokens set
    access_token = tok ->> 'access_token',
    expires_at = new_expires,
    refresh_token = coalesce(tok ->> 'refresh_token', refresh_token)
  where account_id = tk.account_id;
  update public.google_accounts set needs_reauth = false where id = tk.account_id and needs_reauth;

  return jsonb_build_object('access_token', tok ->> 'access_token', 'expires_at', new_expires);
end;
$$;

create or replace function public.google_disconnect(account uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  rt text;
begin
  select t.refresh_token into rt
  from public.google_tokens t
  join public.google_accounts a on a.id = t.account_id
  where t.account_id = google_disconnect.account and a.user_id = (select auth.uid());

  if rt is not null then
    begin
      perform extensions.http_post(
        'https://oauth2.googleapis.com/revoke',
        'token=' || extensions.urlencode(rt),
        'application/x-www-form-urlencoded'
      );
    exception when others then
      null; -- Si Google no responde, la cuenta se borra igual.
    end;
  end if;

  delete from public.google_accounts where id = google_disconnect.account and user_id = (select auth.uid());
end;
$$;

-- 4. Comprobaciones y limpieza del esquema donet.
do $$
declare
  r record;
begin
  for r in
    select a.tablename from donet_realtime_antes a
    where not exists (
      select 1 from pg_publication_tables p
      where p.pubname = 'supabase_realtime' and p.schemaname = 'public' and p.tablename = a.tablename
    )
  loop
    raise exception 'La tabla % ya no está en tiempo real', r.tablename;
  end loop;

  for r in
    select p.proname from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname in ('is_household_member', 'create_household', 'create_household_invite',
        'household_invite_info', 'join_household', 'leave_household', 'check_household_limit',
        'google_secret', 'google_client_id', 'google_connect', 'google_access_token', 'google_disconnect')
      and p.prosrc ~* '\mdonet\.'
  loop
    raise exception 'La función public.% sigue nombrando donet.', r.proname;
  end loop;

  -- Si `donet` ha quedado vacío, se borra (con sus permisos por defecto).
  if to_regnamespace('donet') is not null then
    if exists (select 1 from pg_class where relnamespace = 'donet'::regnamespace)
       or exists (select 1 from pg_proc where pronamespace = 'donet'::regnamespace)
       or exists (select 1 from pg_type where typnamespace = 'donet'::regnamespace) then
      raise notice 'El esquema donet no está vacío: se deja como está.';
    else
      alter default privileges for role postgres in schema donet revoke all on tables from anon, authenticated, service_role;
      alter default privileges for role postgres in schema donet revoke all on sequences from anon, authenticated, service_role;
      alter default privileges for role postgres in schema donet revoke all on functions from anon, authenticated, service_role;
      drop schema donet;
      raise notice 'Esquema donet borrado.';
    end if;
  end if;

  raise notice 'Vuelta atrás comprobada: doneT está otra vez en public.';
end;
$$;

notify pgrst, 'reload schema';

commit;
