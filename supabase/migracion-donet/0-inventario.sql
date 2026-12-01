-- ════════════════════════════════════════════════════════════════════════════
-- doneT: INVENTARIO de lo que hay en `public` y de lo que depende de él.
-- Solo lee. Ejecutar ANTES de migrar y pasar el resultado a Claude: sirve para
-- confirmar que la migración conoce todos los objetos (si en la base de datos
-- hay algo que no está en supabase/schema.sql, la migración se para sola).
--
-- Si en Database → Extensions está activado pg_cron, ejecuta también esto aparte
-- (si no lo está, da error «relation cron.job does not exist» y no hace falta):
--   select jobid, jobname, schedule, command from cron.job where command ~* 'public\.|\mtasks\M|household|shopping|google_';
-- ════════════════════════════════════════════════════════════════════════════

with ext as (
  select classid, objid from pg_depend where deptype = 'e'
)
-- Tablas, vistas, secuencias… de public
select 'relación' as tipo, n.nspname as esquema, c.relname as nombre,
  case c.relkind when 'r' then 'tabla' when 'p' then 'tabla particionada' when 'v' then 'vista'
    when 'm' then 'vista materializada' when 'S' then 'secuencia' when 'f' then 'tabla externa' end
  || case when c.relrowsecurity then ', RLS activo' else '' end as detalle
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
  and (('pg_class'::regclass, c.oid) not in (select * from ext))

union all
-- Funciones de public (con su search_path y si nombran public. por dentro)
select 'función', n.nspname, p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')',
  case when p.prosecdef then 'security definer' else 'security invoker' end
  || ', ' || coalesce(array_to_string(p.proconfig, ' '), 'search_path sin fijar')
  || case when p.prosrc ~* '\mpublic\.' then ', nombra public. en el código' else '' end
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and (('pg_proc'::regclass, p.oid) not in (select * from ext))

union all
-- Tipos propios de public (enum, dominio, compuesto suelto)
select 'tipo', n.nspname, t.typname,
  case t.typtype when 'e' then 'enum' when 'd' then 'dominio' else 'compuesto' end
from pg_type t join pg_namespace n on n.oid = t.typnamespace
where n.nspname = 'public' and t.typtype in ('e', 'd', 'c')
  and (t.typtype <> 'c' or (select relkind from pg_class where oid = t.typrelid) = 'c')
  and (('pg_type'::regclass, t.oid) not in (select * from ext))

union all
-- Disparadores sobre tablas de public
select 'disparador', n.nspname, c.relname || '.' || tg.tgname,
  'llama a ' || tg.tgfoid::regprocedure::text
from pg_trigger tg join pg_class c on c.oid = tg.tgrelid join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and not tg.tgisinternal

union all
-- Políticas RLS de public
select 'política', schemaname, tablename || '.' || policyname,
  cmd || ' para ' || array_to_string(roles, ',')
from pg_policies where schemaname = 'public'

union all
-- Tablas en tiempo real (de cualquier esquema, para ver también coop)
select 'tiempo real', schemaname, tablename, pubname
from pg_publication_tables where pubname = 'supabase_realtime'

union all
-- Disparadores de OTROS esquemas (auth, storage, coop…) que llaman a funciones de public
select 'dependencia externa', n.nspname, c.relname || '.' || tg.tgname,
  'disparador que llama a ' || tg.tgfoid::regprocedure::text
from pg_trigger tg join pg_class c on c.oid = tg.tgrelid join pg_namespace n on n.oid = c.relnamespace
join pg_proc p on p.oid = tg.tgfoid
where n.nspname <> 'public' and p.pronamespace = 'public'::regnamespace and not tg.tgisinternal

union all
-- Funciones de OTROS esquemas que nombran public. (sin contar las de Supabase y extensiones)
select 'dependencia externa', n.nspname, p.proname, 'función que nombra public. en el código'
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname not in ('public', 'pg_catalog', 'information_schema', 'auth', 'storage', 'extensions',
    'graphql', 'graphql_public', 'realtime', 'supabase_functions', 'vault', 'pgsodium', 'pgsodium_masks',
    'net', 'cron', 'pgbouncer', 'supabase_migrations', '_realtime', '_analytics')
  and p.prosrc ~* '\mpublic\.'
  and (('pg_proc'::regclass, p.oid) not in (select * from ext))

union all
-- Vistas de OTROS esquemas que leen tablas de public
select distinct 'dependencia externa', vn.nspname, v.relname, 'vista que usa public.' || t.relname
from pg_depend d
join pg_rewrite rw on rw.oid = d.objid and d.classid = 'pg_rewrite'::regclass
join pg_class v on v.oid = rw.ev_class join pg_namespace vn on vn.oid = v.relnamespace
join pg_class t on t.oid = d.refobjid and d.refclassid = 'pg_class'::regclass
where t.relnamespace = 'public'::regnamespace and vn.nspname <> 'public'

union all
-- Claves foráneas de OTROS esquemas que apuntan a public
select 'dependencia externa', n.nspname, c.relname || '.' || co.conname,
  'clave foránea hacia ' || co.confrelid::regclass::text
from pg_constraint co join pg_class c on c.oid = co.conrelid join pg_namespace n on n.oid = c.relnamespace
where co.contype = 'f' and n.nspname <> 'public'
  and (select relnamespace from pg_class where oid = co.confrelid) = 'public'::regnamespace

union all
-- Webhooks de base de datos (Database → Webhooks) sobre tablas de public
select 'webhook', n.nspname, c.relname || '.' || tg.tgname, 'webhook de Supabase'
from pg_trigger tg join pg_class c on c.oid = tg.tgrelid join pg_namespace n on n.oid = c.relnamespace
join pg_proc p on p.oid = tg.tgfoid
where p.pronamespace = to_regnamespace('supabase_functions') and not tg.tgisinternal

union all
-- Esquemas que ve la API hoy (lo que ponga Exposed schemas)
select 'api', 'authenticator', 'pgrst.db_schemas', coalesce(
  (select string_agg(cfg, ' ') from pg_db_role_setting s, unnest(s.setconfig) cfg
   where s.setrole = to_regrole('authenticator') and cfg like 'pgrst.db_schemas=%'),
  '(no fijado por SQL; míralo en Settings → API)')

order by 1, 2, 3;
