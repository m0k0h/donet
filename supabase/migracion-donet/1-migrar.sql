-- ════════════════════════════════════════════════════════════════════════════
-- doneT: pasar todo del esquema `public` al esquema `donet`.
--
-- Se ejecuta entero en el SQL Editor de Supabase (New query → pegar → Run).
-- Va en una sola transacción: si algo falla, no cambia nada.
-- Se puede repetir: lo que ya esté en `donet` se deja como está.
--
-- Mueve los objetos con `alter ... set schema`, sin copiar: los datos, índices,
-- claves, políticas, permisos, disparadores y el tiempo real se quedan tal cual.
-- No toca `auth`, `storage`, `extensions`, `vault`, `coop` ni el propio `public`.
-- ════════════════════════════════════════════════════════════════════════════

begin;

-- 0. Que haya algo que mover (o que ya esté movido).
do $$
begin
  if to_regclass('public.tasks') is null and to_regclass('donet.tasks') is null then
    raise exception 'No encuentro las tablas de doneT ni en public ni en donet';
  end if;
end;
$$;

-- Tablas que hoy están en tiempo real, para comprobarlas al final.
create temp table donet_realtime_antes on commit drop as
  select tablename from pg_publication_tables
  where pubname = 'supabase_realtime' and schemaname in ('public', 'donet')
    and tablename in ('tasks', 'projects', 'task_comments', 'labels', 'task_labels',
      'households', 'household_members', 'household_invites', 'shopping_items',
      'shopping_section_memory', 'shopping_purchases',
      'google_accounts', 'google_tokens', 'google_calendars');

-- 1. Esquema nuevo con los mismos permisos que Supabase da en `public`.
create schema if not exists donet;

grant usage on schema donet to anon, authenticated, service_role;
alter default privileges for role postgres in schema donet grant all on tables to anon, authenticated, service_role;
alter default privileges for role postgres in schema donet grant all on sequences to anon, authenticated, service_role;
alter default privileges for role postgres in schema donet grant all on functions to anon, authenticated, service_role;

-- 2. Tablas (con ellas van sus índices, claves, políticas, permisos, disparadores
--    y su pertenencia a la publicación de tiempo real).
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
    if to_regclass(format('public.%I', t)) is not null then
      if to_regclass(format('donet.%I', t)) is not null then
        raise exception 'La tabla % está a la vez en public y en donet: revisar a mano', t;
      end if;
      execute format('alter table public.%I set schema donet', t);
      raise notice 'Tabla movida: %', t;
    end if;
  end loop;
end;
$$;

-- 3. Funciones (conservan sus permisos; las políticas y el disparador que las
--    usan las siguen encontrando porque apuntan a la función, no a su nombre).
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
    if to_regprocedure('public.' || f) is not null then
      if to_regprocedure('donet.' || f) is not null then
        raise exception 'La función % está a la vez en public y en donet: revisar a mano', f;
      end if;
      execute 'alter function public.' || f || ' set schema donet';
      raise notice 'Función movida: %', f;
    end if;
  end loop;
end;
$$;

-- 4. Las funciones tienen `search_path` vacío y nombran las tablas como
--    `public.tabla` dentro del código: se vuelven a escribir con `donet.tabla`.
--    `create or replace` sobre la función ya movida conserva sus permisos.

create or replace function donet.is_household_member(h uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from donet.household_members m
    where m.household_id = h and m.user_id = (select auth.uid())
  );
$$;

create or replace function donet.create_household(household_name text, member_name text)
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
  insert into donet.households (name, created_by) values (trim(household_name), uid) returning id into h;
  insert into donet.household_members (household_id, user_id, display_name) values (h, uid, trim(member_name));
  return h;
end;
$$;

create or replace function donet.create_household_invite(h uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  c text := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
begin
  if not donet.is_household_member(h) then raise exception 'not_member'; end if;
  insert into donet.household_invites (code, household_id, created_by) values (c, h, (select auth.uid()));
  return c;
end;
$$;

create or replace function donet.household_invite_info(invite_code text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select h.name from donet.household_invites i
  join donet.households h on h.id = i.household_id
  where i.code = upper(trim(invite_code)) and i.expires_at > now();
$$;

create or replace function donet.join_household(invite_code text, member_name text)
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
  select household_id into h from donet.household_invites
  where code = upper(trim(invite_code)) and expires_at > now();
  if h is null then raise exception 'invalid_invite'; end if;
  insert into donet.household_members (household_id, user_id, display_name)
  values (h, uid, trim(member_name))
  on conflict (household_id, user_id) do nothing;

  if (select count(*) from donet.household_members where household_id = h) > 1
     and (select name from donet.households where id = h) ~ '^Mi lista( [0-9]+)?$' then
    loop
      candidate := case when n = 1 then 'Compartida' else 'Compartida ' || n end;
      exit when not exists (
        select 1 from donet.households x
        join donet.household_members m on m.household_id = x.id
        where x.id <> h and x.name = candidate
          and m.user_id in (select user_id from donet.household_members where household_id = h)
      );
      n := n + 1;
    end loop;
    update donet.households set name = candidate where id = h;
  end if;
  return h;
end;
$$;

create or replace function donet.leave_household(h uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from donet.household_members where household_id = h and user_id = (select auth.uid());
  if not exists (select 1 from donet.household_members where household_id = h) then
    delete from donet.households where id = h;
  end if;
end;
$$;

create or replace function donet.check_household_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from donet.household_members
    where household_id = new.household_id and user_id = new.user_id
  ) then
    return new;
  end if;
  if (select count(*) from donet.household_members where user_id = new.user_id) >= 3 then
    raise exception 'list_limit';
  end if;
  return new;
end;
$$;

create or replace function donet.google_secret(secret_name text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select decrypted_secret from vault.decrypted_secrets where name = secret_name limit 1;
$$;

create or replace function donet.google_client_id()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select donet.google_secret('google_client_id');
$$;

create or replace function donet.google_connect(code text, redirect_uri text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  cid text := donet.google_secret('google_client_id');
  csecret text := donet.google_secret('google_client_secret');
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

  insert into donet.google_accounts (user_id, email, needs_reauth)
  values (uid, info ->> 'email', false)
  on conflict (user_id, email) do update set needs_reauth = false
  returning id into acc;

  if tok ->> 'refresh_token' is null
     and not exists (select 1 from donet.google_tokens where account_id = acc) then
    raise exception 'google_no_refresh_token';
  end if;

  insert into donet.google_tokens (account_id, refresh_token, access_token, expires_at)
  values (
    acc,
    tok ->> 'refresh_token',
    tok ->> 'access_token',
    now() + make_interval(secs => (tok ->> 'expires_in')::int)
  )
  on conflict (account_id) do update set
    refresh_token = coalesce(excluded.refresh_token, donet.google_tokens.refresh_token),
    access_token = excluded.access_token,
    expires_at = excluded.expires_at;

  return acc;
end;
$$;

create or replace function donet.google_access_token(account uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tk donet.google_tokens;
  res extensions.http_response;
  tok jsonb;
  new_expires timestamptz;
begin
  select t.* into tk
  from donet.google_tokens t
  join donet.google_accounts a on a.id = t.account_id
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
      || '&client_id=' || extensions.urlencode(donet.google_secret('google_client_id'))
      || '&client_secret=' || extensions.urlencode(donet.google_secret('google_client_secret')),
    'application/x-www-form-urlencoded'
  );
  if res.status in (400, 401) then
    update donet.google_accounts set needs_reauth = true where id = tk.account_id;
    return jsonb_build_object('error', 'reauth');
  end if;
  if res.status <> 200 then
    raise exception 'google_token_error: %', res.content;
  end if;
  tok := res.content::jsonb;
  new_expires := now() + make_interval(secs => (tok ->> 'expires_in')::int);

  update donet.google_tokens set
    access_token = tok ->> 'access_token',
    expires_at = new_expires,
    refresh_token = coalesce(tok ->> 'refresh_token', refresh_token)
  where account_id = tk.account_id;
  update donet.google_accounts set needs_reauth = false where id = tk.account_id and needs_reauth;

  return jsonb_build_object('access_token', tok ->> 'access_token', 'expires_at', new_expires);
end;
$$;

create or replace function donet.google_disconnect(account uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  rt text;
begin
  select t.refresh_token into rt
  from donet.google_tokens t
  join donet.google_accounts a on a.id = t.account_id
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

  delete from donet.google_accounts where id = google_disconnect.account and user_id = (select auth.uid());
end;
$$;

-- 5. Comprobaciones. Si alguna falla, se deshace todo.
do $$
declare
  r record;
  quedan text;
begin
  -- Ninguna función de donet puede seguir nombrando `public.`.
  for r in
    select p.proname from pg_proc p
    where p.pronamespace = 'donet'::regnamespace and p.prosrc ~* '\mpublic\.'
  loop
    raise exception 'La función donet.% sigue nombrando public.', r.proname;
  end loop;

  -- Ni ninguna política de donet.
  for r in
    select tablename, policyname from pg_policies
    where schemaname = 'donet'
      and (coalesce(qual, '') ~* '\mpublic\.' or coalesce(with_check, '') ~* '\mpublic\.')
  loop
    raise exception 'La política % de donet.% sigue nombrando public.', r.policyname, r.tablename;
  end loop;

  -- Las tablas que estaban en tiempo real lo siguen estando, ahora en donet.
  for r in
    select a.tablename from donet_realtime_antes a
    where not exists (
      select 1 from pg_publication_tables p
      where p.pubname = 'supabase_realtime' and p.schemaname = 'donet' and p.tablename = a.tablename
    )
  loop
    raise exception 'La tabla % ya no está en tiempo real', r.tablename;
  end loop;

  -- La lista de la compra tiene que estar en tiempo real.
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'donet' and tablename = 'shopping_items'
     ) then
    raise exception 'donet.shopping_items no está en la publicación supabase_realtime';
  end if;

  -- `public` tiene que quedar vacío (sin contar lo que es de extensiones).
  select string_agg(objeto, ', ') into quedan from (
    select c.relname::text || ' (' || c.relkind::text || ')' as objeto
    from pg_class c
    where c.relnamespace = 'public'::regnamespace
      and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
      and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e')
    union all
    select p.proname::text || '()'
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
    union all
    select t.typname::text || ' (tipo)'
    from pg_type t
    where t.typnamespace = 'public'::regnamespace
      and t.typtype in ('e', 'd', 'c')
      and (t.typtype <> 'c' or (select relkind from pg_class where oid = t.typrelid) = 'c')
      and not exists (select 1 from pg_depend d where d.classid = 'pg_type'::regclass and d.objid = t.oid and d.deptype = 'e')
  ) x;
  if quedan is not null then
    raise exception 'Quedan objetos en public que esta migración no conoce: %. No se ha cambiado nada; pásaselos a Claude.', quedan;
  end if;

  raise notice 'Migración comprobada: todo doneT está en donet y public ha quedado vacío.';
end;
$$;

-- Que la API vea ya el esquema nuevo (además hay que añadirlo en Exposed schemas).
notify pgrst, 'reload schema';

commit;
