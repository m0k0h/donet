-- Esquema de doneT. Ejecutar una vez en Supabase: SQL Editor → New query → Run.
--
-- Todo vive en el esquema propio `donet` (el proyecto de Supabase se comparte con
-- otras apps). Hay que añadir `donet` en Settings → API → Exposed schemas.

-- Una base de datos con doneT todavía en `public` se pasa antes con
-- supabase/migracion-donet/1-migrar.sql; si no, aquí se crearían tablas vacías al lado.
do $$
begin
  if to_regclass('public.tasks') is not null and to_regclass('donet.tasks') is null then
    raise exception 'doneT sigue en el esquema public: ejecuta antes supabase/migracion-donet/1-migrar.sql';
  end if;
end;
$$;

create schema if not exists donet;

-- Los mismos permisos que Supabase da en `public`: el acceso real lo deciden las
-- políticas de cada tabla (RLS).
grant usage on schema donet to anon, authenticated, service_role;
alter default privileges for role postgres in schema donet grant all on tables to anon, authenticated, service_role;
alter default privileges for role postgres in schema donet grant all on sequences to anon, authenticated, service_role;
alter default privileges for role postgres in schema donet grant all on functions to anon, authenticated, service_role;

create table if not exists donet.tasks (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  space text not null default 'personal' check (space in ('personal', 'work')),
  title text not null,
  done boolean not null default false,
  priority smallint not null default 4 check (priority between 1 and 4),
  due date,
  created_at timestamptz not null default now()
);

create index if not exists tasks_user_id_idx on donet.tasks (user_id);

-- Cada persona ve y modifica sus propias tareas y las de los proyectos compartidos
-- con ella. Las reglas están más abajo, en «Proyectos compartidos».
alter table donet.tasks enable row level security;

-- Proyectos: cada uno pertenece a una sección y puede estar dentro de otro proyecto.
-- Borrar un proyecto borra sus subproyectos y sus tareas.
create table if not exists donet.projects (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  space text not null default 'personal' check (space in ('personal', 'work')),
  parent_id uuid references donet.projects (id) on delete cascade,
  name text not null,
  color text not null default 'gray',
  created_at timestamptz not null default now()
);

create index if not exists projects_user_id_idx on donet.projects (user_id);

alter table donet.projects enable row level security;

-- Reglas: más abajo, en «Proyectos compartidos».

-- Tareas: proyecto (sin proyecto = Entrada), tarea madre (subtareas) y descripción.
alter table donet.tasks add column if not exists project_id uuid references donet.projects (id) on delete cascade;
alter table donet.tasks add column if not exists parent_id uuid references donet.tasks (id) on delete cascade;
alter table donet.tasks add column if not exists description text;

create index if not exists tasks_project_id_idx on donet.tasks (project_id);
create index if not exists tasks_parent_id_idx on donet.tasks (parent_id);

-- Hora de la tarea (opcional, solo tiene sentido con fecha).
alter table donet.tasks add column if not exists due_time time;

-- Comentarios de las tareas. Borrar una tarea borra sus comentarios.
create table if not exists donet.task_comments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  task_id uuid not null references donet.tasks (id) on delete cascade,
  body text not null,
  created_at timestamptz not null default now()
);

create index if not exists task_comments_task_id_idx on donet.task_comments (task_id);

alter table donet.task_comments enable row level security;

-- Reglas: más abajo, en «Proyectos compartidos».

-- Etiquetas: cada sección tiene las suyas y el nombre no se repite (sin distinguir mayúsculas).
create table if not exists donet.labels (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  space text not null default 'personal' check (space in ('personal', 'work')),
  name text not null,
  color text not null default 'gray',
  created_at timestamptz not null default now()
);

create unique index if not exists labels_user_space_name_idx on donet.labels (user_id, space, lower(name));

alter table donet.labels enable row level security;

drop policy if exists "labels_select_own" on donet.labels;
create policy "labels_select_own" on donet.labels
  for select to authenticated using ((select auth.uid()) = user_id);

drop policy if exists "labels_insert_own" on donet.labels;
create policy "labels_insert_own" on donet.labels
  for insert to authenticated with check ((select auth.uid()) = user_id);

drop policy if exists "labels_update_own" on donet.labels;
create policy "labels_update_own" on donet.labels
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "labels_delete_own" on donet.labels;
create policy "labels_delete_own" on donet.labels
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Qué etiquetas lleva cada tarea. Borrar la tarea o la etiqueta quita la relación.
create table if not exists donet.task_labels (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  task_id uuid not null references donet.tasks (id) on delete cascade,
  label_id uuid not null references donet.labels (id) on delete cascade,
  primary key (task_id, label_id)
);

create index if not exists task_labels_label_id_idx on donet.task_labels (label_id);

alter table donet.task_labels enable row level security;

drop policy if exists "task_labels_select_own" on donet.task_labels;
create policy "task_labels_select_own" on donet.task_labels
  for select to authenticated using ((select auth.uid()) = user_id);

drop policy if exists "task_labels_insert_own" on donet.task_labels;
create policy "task_labels_insert_own" on donet.task_labels
  for insert to authenticated with check ((select auth.uid()) = user_id);

drop policy if exists "task_labels_delete_own" on donet.task_labels;
create policy "task_labels_delete_own" on donet.task_labels
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Cuándo se completó cada tarea (para la vista Completadas y las estadísticas).
-- Las completadas antes de existir esta columna se quedan sin fecha.
alter table donet.tasks add column if not exists completed_at timestamptz;

-- Si una tarea muestra sus subtareas completadas (por defecto se ocultan; se elige en cada tarea).
-- Sustituye a hide_done_subtasks, que ya no se usa.
alter table donet.tasks add column if not exists show_done_subtasks boolean not null default false;

-- Si una tarea tiene sus subtareas plegadas en la lista (se elige en cada tarea).
alter table donet.tasks add column if not exists collapsed boolean not null default false;

-- ─── Compra compartida ──────────────────────────────────────────────────────
-- Un hogar agrupa a varias personas que comparten la lista de la compra.
-- Crear un hogar y unirse a uno se hace con funciones (más abajo), no con
-- inserts directos, para que nadie pueda meterse en un hogar ajeno.

create table if not exists donet.households (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  created_by uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists donet.household_members (
  household_id uuid not null references donet.households (id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  display_name text not null,
  joined_at timestamptz not null default now(),
  primary key (household_id, user_id)
);

create index if not exists household_members_user_id_idx on donet.household_members (user_id);

-- Invitaciones: un código que caduca a los 7 días y se comparte como enlace.
create table if not exists donet.household_invites (
  code text primary key,
  household_id uuid not null references donet.households (id) on delete cascade,
  created_by uuid not null default auth.uid() references auth.users (id) on delete cascade,
  expires_at timestamptz not null default now() + interval '7 days'
);

create table if not exists donet.shopping_items (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references donet.households (id) on delete cascade,
  name text not null,
  quantity text,
  note text,
  checked boolean not null default false,
  added_by uuid default auth.uid() references auth.users (id) on delete set null,
  checked_by uuid references auth.users (id) on delete set null,
  checked_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists shopping_items_household_id_idx on donet.shopping_items (household_id);

-- Sección del súper de cada artículo (src/lib/sections.ts). Vacía = sin clasificar («Otros»).
alter table donet.shopping_items add column if not exists section text;

-- Lo que cada hogar ha corregido a mano: «pienso» va en Mascotas. Manda sobre el diccionario.
create table if not exists donet.shopping_section_memory (
  household_id uuid not null references donet.households (id) on delete cascade,
  item_key text not null,
  section text not null,
  updated_at timestamptz not null default now(),
  primary key (household_id, item_key)
);

-- Historial: cada artículo que sale del carro con «Terminar compra». Sirve para
-- saber cuándo se compró algo por última vez y cada cuánto se suele comprar.
create table if not exists donet.shopping_purchases (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references donet.households (id) on delete cascade,
  item_key text not null,
  name text not null,
  bought_by uuid references auth.users (id) on delete set null,
  bought_at timestamptz not null default now()
);

create index if not exists shopping_purchases_item_idx
  on donet.shopping_purchases (household_id, item_key, bought_at desc);

-- ¿La persona conectada pertenece al hogar? Con security definer para que las
-- reglas de household_members no se llamen a sí mismas.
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

alter table donet.households enable row level security;
alter table donet.household_members enable row level security;
alter table donet.household_invites enable row level security;
alter table donet.shopping_items enable row level security;
alter table donet.shopping_section_memory enable row level security;
alter table donet.shopping_purchases enable row level security;

-- Hogares: los ven y renombran sus miembros.
drop policy if exists "households_select_member" on donet.households;
create policy "households_select_member" on donet.households
  for select to authenticated using (donet.is_household_member(id));

drop policy if exists "households_update_member" on donet.households;
create policy "households_update_member" on donet.households
  for update to authenticated
  using (donet.is_household_member(id))
  with check (donet.is_household_member(id));

-- Miembros: cada uno ve a los de sus hogares, cambia su nombre y puede salir.
drop policy if exists "household_members_select" on donet.household_members;
create policy "household_members_select" on donet.household_members
  for select to authenticated using (donet.is_household_member(household_id));

drop policy if exists "household_members_update_self" on donet.household_members;
create policy "household_members_update_self" on donet.household_members
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "household_members_delete_self" on donet.household_members;
create policy "household_members_delete_self" on donet.household_members
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Invitaciones: solo las ven los miembros (para unirse se usa una función).
drop policy if exists "household_invites_select_member" on donet.household_invites;
create policy "household_invites_select_member" on donet.household_invites
  for select to authenticated using (donet.is_household_member(household_id));

-- Artículos: todo el hogar los ve y los cambia.
drop policy if exists "shopping_items_select_member" on donet.shopping_items;
create policy "shopping_items_select_member" on donet.shopping_items
  for select to authenticated using (donet.is_household_member(household_id));

drop policy if exists "shopping_items_insert_member" on donet.shopping_items;
create policy "shopping_items_insert_member" on donet.shopping_items
  for insert to authenticated with check (donet.is_household_member(household_id));

drop policy if exists "shopping_items_update_member" on donet.shopping_items;
create policy "shopping_items_update_member" on donet.shopping_items
  for update to authenticated
  using (donet.is_household_member(household_id))
  with check (donet.is_household_member(household_id));

drop policy if exists "shopping_items_delete_member" on donet.shopping_items;
create policy "shopping_items_delete_member" on donet.shopping_items
  for delete to authenticated using (donet.is_household_member(household_id));

-- Memoria de secciones: la comparte todo el hogar.
drop policy if exists "shopping_section_memory_select_member" on donet.shopping_section_memory;
create policy "shopping_section_memory_select_member" on donet.shopping_section_memory
  for select to authenticated using (donet.is_household_member(household_id));

drop policy if exists "shopping_section_memory_insert_member" on donet.shopping_section_memory;
create policy "shopping_section_memory_insert_member" on donet.shopping_section_memory
  for insert to authenticated with check (donet.is_household_member(household_id));

drop policy if exists "shopping_section_memory_update_member" on donet.shopping_section_memory;
create policy "shopping_section_memory_update_member" on donet.shopping_section_memory
  for update to authenticated
  using (donet.is_household_member(household_id))
  with check (donet.is_household_member(household_id));

-- Historial de compras: lo ve y lo apunta todo el hogar.
drop policy if exists "shopping_purchases_select_member" on donet.shopping_purchases;
create policy "shopping_purchases_select_member" on donet.shopping_purchases
  for select to authenticated using (donet.is_household_member(household_id));

drop policy if exists "shopping_purchases_insert_member" on donet.shopping_purchases;
create policy "shopping_purchases_insert_member" on donet.shopping_purchases
  for insert to authenticated with check (donet.is_household_member(household_id));

-- Crea un hogar y mete dentro a quien lo crea.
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

-- Genera un código de invitación para un hogar del que se es miembro.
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

-- Nombre del hogar de una invitación válida, para enseñarlo antes de unirse.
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

-- Se une al hogar de una invitación válida. Si ya era miembro, no cambia nada.
-- Cuando una lista con el nombre por defecto («Mi lista», «Mi lista 2»…) pasa a
-- tener más de una persona, se llama «Compartida» (o «Compartida 2», «Compartida 3»…
-- si alguno de sus miembros ya tiene una lista con ese nombre).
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

-- Sale de una lista. Si no queda nadie, la lista y sus artículos se borran.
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

-- Como mucho 3 listas por persona, para que la pantalla no se desborde y evitar abusos.
-- Se comprueba al entrar en una lista (crearla o unirse); si ya se era miembro, no cuenta.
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

drop trigger if exists household_members_limit on donet.household_members;
create trigger household_members_limit
  before insert on donet.household_members
  for each row execute function donet.check_household_limit();

-- Las listas nuevas se llaman «Mi lista» si no se dice otra cosa.
alter table donet.households alter column name set default 'Mi lista';

-- Solo con sesión iniciada.
revoke execute on function donet.create_household(text, text) from public, anon;
revoke execute on function donet.create_household_invite(uuid) from public, anon;
revoke execute on function donet.household_invite_info(text) from public, anon;
revoke execute on function donet.join_household(text, text) from public, anon;
revoke execute on function donet.leave_household(uuid) from public, anon;
grant execute on function donet.create_household(text, text) to authenticated;
grant execute on function donet.create_household_invite(uuid) to authenticated;
grant execute on function donet.household_invite_info(text) to authenticated;
grant execute on function donet.join_household(text, text) to authenticated;
grant execute on function donet.leave_household(uuid) to authenticated;

-- Cambios en tiempo real de la lista para todos los miembros.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'donet' and tablename = 'shopping_items'
  ) then
    alter publication supabase_realtime add table donet.shopping_items;
  end if;
end;
$$;

-- ─── Proyectos compartidos ──────────────────────────────────────────────────
-- Los proyectos son privados. Quien crea un proyecto de primer nivel puede
-- compartirlo con un enlace (como las listas de la compra); al entrar, cada
-- persona ve el proyecto, sus subproyectos y todas sus tareas, y puede crear,
-- editar, completar y borrar tareas. Solo quien lo creó puede renombrarlo,
-- borrarlo, crear subproyectos o dejar de compartirlo.
--
-- Cada persona elige si el proyecto le sale en Personal o en Laboral
-- (project_members.space); en la app, las tareas de un proyecto van siempre en
-- la sección del proyecto, así que tasks.space no importa en ellas.
-- Las etiquetas siguen siendo de cada persona, también en tareas compartidas.

-- Personas de un proyecto compartido, incluida quien lo creó (para tener su nombre).
create table if not exists donet.project_members (
  project_id uuid not null references donet.projects (id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  display_name text not null,
  space text not null default 'personal' check (space in ('personal', 'work')),
  joined_at timestamptz not null default now(),
  primary key (project_id, user_id)
);

create index if not exists project_members_user_id_idx on donet.project_members (user_id);

-- Invitaciones: un código que caduca a los 7 días y se comparte como enlace.
create table if not exists donet.project_invites (
  code text primary key,
  project_id uuid not null references donet.projects (id) on delete cascade,
  created_by uuid not null default auth.uid() references auth.users (id) on delete cascade,
  expires_at timestamptz not null default now() + interval '7 days'
);

-- Proyecto de primer nivel del que cuelga un proyecto (él mismo si no tiene padre).
-- Las funciones de aquí son security definer para que las reglas no se llamen a sí mismas.
create or replace function donet.project_root(p uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  with recursive up as (
    select id, parent_id, 0 as depth from donet.projects where id = p
    union all
    select x.id, x.parent_id, up.depth + 1
    from donet.projects x join up on x.id = up.parent_id
    where up.depth < 50
  )
  select id from up where parent_id is null limit 1;
$$;

-- ¿El proyecto es de la persona conectada?
create or replace function donet.owns_project(p uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from donet.projects where id = p and user_id = (select auth.uid()));
$$;

-- ¿La persona conectada puede ver y usar el proyecto? Si es suyo o si está en el
-- proyecto de primer nivel del que cuelga.
create or replace function donet.can_access_project(p uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select donet.owns_project(p) or exists (
    select 1 from donet.project_members m
    where m.project_id = donet.project_root(p) and m.user_id = (select auth.uid())
  );
$$;

-- ¿El proyecto (o el de primer nivel del que cuelga) está compartido con alguien más?
create or replace function donet.project_is_shared(p uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from donet.project_members m
    join donet.projects r on r.id = m.project_id
    where r.id = donet.project_root(p) and m.user_id <> r.user_id
  );
$$;

-- ¿La persona conectada puede ver la tarea? Las de Entrada, solo quien las creó;
-- las de un proyecto, todo el proyecto.
create or replace function donet.can_access_task(t uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from donet.tasks x
    where x.id = t
      and case when x.project_id is null then x.user_id = (select auth.uid())
               else donet.can_access_project(x.project_id) end
  );
$$;

alter table donet.project_members enable row level security;
alter table donet.project_invites enable row level security;

-- Proyectos: los ven sus personas; solo quien los creó los cambia o los borra.
-- Un proyecto nuevo solo puede ir dentro de uno propio.
drop policy if exists "projects_select_own" on donet.projects;
drop policy if exists "projects_select_access" on donet.projects;
create policy "projects_select_access" on donet.projects
  for select to authenticated using (donet.can_access_project(id));

drop policy if exists "projects_insert_own" on donet.projects;
create policy "projects_insert_own" on donet.projects
  for insert to authenticated
  with check ((select auth.uid()) = user_id and (parent_id is null or donet.owns_project(parent_id)));

drop policy if exists "projects_update_own" on donet.projects;
create policy "projects_update_own" on donet.projects
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id and (parent_id is null or donet.owns_project(parent_id)));

drop policy if exists "projects_delete_own" on donet.projects;
create policy "projects_delete_own" on donet.projects
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Un proyecto compartido no se puede meter dentro de otro: el resto perdería el acceso.
create or replace function donet.keep_shared_projects_top()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.parent_id is not null and old.parent_id is null
     and exists (select 1 from donet.project_members where project_id = old.id) then
    raise exception 'shared_project';
  end if;
  return new;
end;
$$;

drop trigger if exists projects_keep_shared_top on donet.projects;
create trigger projects_keep_shared_top
  before update of parent_id on donet.projects
  for each row execute function donet.keep_shared_projects_top();

-- Tareas: las de Entrada, de quien las creó; las de un proyecto, de todo el proyecto.
drop policy if exists "tasks_select_own" on donet.tasks;
drop policy if exists "tasks_select_access" on donet.tasks;
create policy "tasks_select_access" on donet.tasks
  for select to authenticated
  using (case when project_id is null then (select auth.uid()) = user_id else donet.can_access_project(project_id) end);

drop policy if exists "tasks_insert_own" on donet.tasks;
create policy "tasks_insert_own" on donet.tasks
  for insert to authenticated
  with check ((select auth.uid()) = user_id and (project_id is null or donet.can_access_project(project_id)));

drop policy if exists "tasks_update_own" on donet.tasks;
drop policy if exists "tasks_update_access" on donet.tasks;
create policy "tasks_update_access" on donet.tasks
  for update to authenticated
  using (case when project_id is null then (select auth.uid()) = user_id else donet.can_access_project(project_id) end)
  with check (case when project_id is null then (select auth.uid()) = user_id else donet.can_access_project(project_id) end);

drop policy if exists "tasks_delete_own" on donet.tasks;
drop policy if exists "tasks_delete_access" on donet.tasks;
create policy "tasks_delete_access" on donet.tasks
  for delete to authenticated
  using (case when project_id is null then (select auth.uid()) = user_id else donet.can_access_project(project_id) end);

-- Una tarea que sale de un proyecto compartido (a la Entrada o a un proyecto
-- privado) pasa a ser de quien la mueve, y el resto deja de verla.
create or replace function donet.claim_moved_task()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is not null
     and new.project_id is distinct from old.project_id
     and (new.project_id is null or not donet.project_is_shared(new.project_id)) then
    new.user_id := (select auth.uid());
  end if;
  return new;
end;
$$;

drop trigger if exists tasks_claim_moved on donet.tasks;
create trigger tasks_claim_moved
  before update of project_id on donet.tasks
  for each row execute function donet.claim_moved_task();

-- Comentarios: los ve quien ve la tarea; cada uno borra solo los suyos.
drop policy if exists "task_comments_select_own" on donet.task_comments;
drop policy if exists "task_comments_select_access" on donet.task_comments;
create policy "task_comments_select_access" on donet.task_comments
  for select to authenticated using (donet.can_access_task(task_id));

drop policy if exists "task_comments_insert_own" on donet.task_comments;
create policy "task_comments_insert_own" on donet.task_comments
  for insert to authenticated
  with check ((select auth.uid()) = user_id and donet.can_access_task(task_id));

drop policy if exists "task_comments_delete_own" on donet.task_comments;
create policy "task_comments_delete_own" on donet.task_comments
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Personas: se ven entre ellas; cada una cambia su fila (nombre y sección) y puede
-- salir; quien creó el proyecto puede quitar a cualquiera. Entrar, con join_project.
drop policy if exists "project_members_select" on donet.project_members;
create policy "project_members_select" on donet.project_members
  for select to authenticated using (donet.can_access_project(project_id));

drop policy if exists "project_members_update_self" on donet.project_members;
create policy "project_members_update_self" on donet.project_members
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id and donet.can_access_project(project_id));

drop policy if exists "project_members_delete" on donet.project_members;
create policy "project_members_delete" on donet.project_members
  for delete to authenticated
  using ((select auth.uid()) = user_id or donet.owns_project(project_id));

-- Invitaciones: solo las ven las personas del proyecto (para unirse se usa una función).
drop policy if exists "project_invites_select" on donet.project_invites;
create policy "project_invites_select" on donet.project_invites
  for select to authenticated using (donet.can_access_project(project_id));

-- Genera un enlace para compartir un proyecto propio de primer nivel. La primera
-- vez apunta también a quien lo crea en project_members, con su nombre.
create or replace function donet.create_project_invite(p uuid, member_name text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  c text := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
  proj donet.projects;
begin
  select * into proj from donet.projects where id = p;
  if proj.id is null or proj.user_id is distinct from uid then raise exception 'not_owner'; end if;
  if proj.parent_id is not null then raise exception 'not_top_level'; end if;
  insert into donet.project_members (project_id, user_id, display_name, space)
  values (p, uid, trim(member_name), proj.space)
  on conflict (project_id, user_id) do update set display_name = excluded.display_name;
  insert into donet.project_invites (code, project_id, created_by) values (c, p, uid);
  return c;
end;
$$;

-- Proyecto de una invitación válida (nombre, quién invita y su id), para
-- enseñarlo antes de unirse.
create or replace function donet.project_invite_info(invite_code text)
returns table (project_id uuid, project_name text, owner_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.name, coalesce(m.display_name, '')
  from donet.project_invites i
  join donet.projects p on p.id = i.project_id
  left join donet.project_members m on m.project_id = p.id and m.user_id = p.user_id
  where i.code = upper(trim(invite_code)) and i.expires_at > now();
$$;

-- Se une al proyecto de una invitación válida, en la sección elegida. Si ya
-- estaba (o es quien lo creó), no cambia nada.
create or replace function donet.join_project(invite_code text, member_name text, member_space text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  p uuid;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  select project_id into p from donet.project_invites
  where code = upper(trim(invite_code)) and expires_at > now();
  if p is null then raise exception 'invalid_invite'; end if;
  if exists (select 1 from donet.projects where id = p and user_id = uid) then return p; end if;
  insert into donet.project_members (project_id, user_id, display_name, space)
  values (p, uid, trim(member_name), case when member_space = 'work' then 'work' else 'personal' end)
  on conflict (project_id, user_id) do nothing;
  return p;
end;
$$;

-- Deja de compartir: salen todas las personas y caducan los enlaces. Las tareas
-- que añadieron se quedan en el proyecto.
create or replace function donet.stop_sharing_project(p uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not donet.owns_project(p) then raise exception 'not_owner'; end if;
  delete from donet.project_members where project_id = p;
  delete from donet.project_invites where project_id = p;
end;
$$;

-- Solo con sesión iniciada.
revoke execute on function donet.create_project_invite(uuid, text) from public, anon;
revoke execute on function donet.project_invite_info(text) from public, anon;
revoke execute on function donet.join_project(text, text, text) from public, anon;
revoke execute on function donet.stop_sharing_project(uuid) from public, anon;
grant execute on function donet.create_project_invite(uuid, text) to authenticated;
grant execute on function donet.project_invite_info(text) to authenticated;
grant execute on function donet.join_project(text, text, text) to authenticated;
grant execute on function donet.stop_sharing_project(uuid) to authenticated;

-- Cambios en tiempo real para quien tiene proyectos compartidos.
do $$
declare
  t text;
begin
  foreach t in array array['tasks', 'projects', 'project_members'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'donet' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table donet.%I', t);
    end if;
  end loop;
end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Calendarios de Google (solo lectura).
--
-- doneT es una web estática: el intercambio de códigos y la renovación de los
-- permisos de Google se hacen aquí, en la base de datos, con la extensión http.
-- El secreto del cliente OAuth y los tokens de cada cuenta nunca llegan al
-- navegador: solo un token de acceso de una hora para leer los calendarios.
--
-- Configuración (una vez), en el SQL Editor, con los datos del cliente OAuth:
--   select vault.create_secret('<ID de cliente>', 'google_client_id');
--   select vault.create_secret('<secreto de cliente>', 'google_client_secret');
-- ─────────────────────────────────────────────────────────────────────────────

create extension if not exists http with schema extensions;

-- Cuentas de Google conectadas. needs_reauth: Google ha retirado el permiso y
-- hay que volver a conectarla.
create table if not exists donet.google_accounts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  email text not null,
  needs_reauth boolean not null default false,
  created_at timestamptz not null default now(),
  unique (user_id, email)
);

alter table donet.google_accounts enable row level security;

drop policy if exists "google_accounts_select_own" on donet.google_accounts;
create policy "google_accounts_select_own" on donet.google_accounts
  for select to authenticated using ((select auth.uid()) = user_id);

-- Las cuentas se crean y se quitan con google_connect y google_disconnect.

-- Tokens de cada cuenta: sin políticas, así que solo los leen las funciones de abajo.
create table if not exists donet.google_tokens (
  account_id uuid primary key references donet.google_accounts (id) on delete cascade,
  refresh_token text not null,
  access_token text,
  expires_at timestamptz
);

alter table donet.google_tokens enable row level security;
revoke all on donet.google_tokens from anon, authenticated;

-- Calendarios de cada cuenta y en qué secciones se ven sus eventos (vacío = en ninguna).
create table if not exists donet.google_calendars (
  account_id uuid not null references donet.google_accounts (id) on delete cascade,
  calendar_id text not null,
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name text not null,
  color text not null default '#8b919c',
  spaces text[] not null default '{}',
  primary key (account_id, calendar_id)
);

create index if not exists google_calendars_user_id_idx on donet.google_calendars (user_id);

alter table donet.google_calendars enable row level security;

drop policy if exists "google_calendars_select_own" on donet.google_calendars;
create policy "google_calendars_select_own" on donet.google_calendars
  for select to authenticated using ((select auth.uid()) = user_id);

drop policy if exists "google_calendars_insert_own" on donet.google_calendars;
create policy "google_calendars_insert_own" on donet.google_calendars
  for insert to authenticated with check (
    (select auth.uid()) = user_id
    and exists (select 1 from donet.google_accounts a where a.id = account_id and a.user_id = (select auth.uid()))
  );

drop policy if exists "google_calendars_update_own" on donet.google_calendars;
create policy "google_calendars_update_own" on donet.google_calendars
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "google_calendars_delete_own" on donet.google_calendars;
create policy "google_calendars_delete_own" on donet.google_calendars
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Un secreto guardado en Vault (o null si no está).
create or replace function donet.google_secret(secret_name text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select decrypted_secret from vault.decrypted_secrets where name = secret_name limit 1;
$$;

revoke execute on function donet.google_secret(text) from public, anon, authenticated;

-- El ID de cliente es público (va en la dirección de Google); null = sin configurar.
create or replace function donet.google_client_id()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select donet.google_secret('google_client_id');
$$;

-- Cambia el código que devuelve Google al conectar una cuenta por sus tokens y
-- guarda la cuenta. Devuelve su id.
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

-- Token de acceso (válido como mucho una hora) para leer los calendarios de una
-- cuenta desde el navegador. Lo renueva si va a caducar. Si Google ya no da
-- permiso, marca la cuenta y devuelve {"error": "reauth"}.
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

-- Quita una cuenta: retira el permiso en Google (si se puede) y borra la cuenta,
-- sus tokens y sus calendarios.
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

revoke execute on function donet.google_client_id() from public, anon;
revoke execute on function donet.google_connect(text, text) from public, anon;
revoke execute on function donet.google_access_token(uuid) from public, anon;
revoke execute on function donet.google_disconnect(uuid) from public, anon;
grant execute on function donet.google_client_id() to authenticated;
grant execute on function donet.google_connect(text, text) to authenticated;
grant execute on function donet.google_access_token(uuid) to authenticated;
grant execute on function donet.google_disconnect(uuid) to authenticated;
