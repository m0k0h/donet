-- ════════════════════════════════════════════════════════════════════════════
-- doneT: COMPROBACIÓN. Solo lee. Ejecutar ANTES y DESPUÉS de migrar (y después
-- de una vuelta atrás) y comparar: las filas de cada tabla y el número de
-- políticas, índices y demás tienen que coincidir; solo cambia el esquema
-- (public → donet).
-- ════════════════════════════════════════════════════════════════════════════

with tablas as (
  select n.nspname as esquema, c.relname as tabla, c.oid
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'donet') and c.relkind in ('r', 'p')
    and c.relname in ('tasks', 'projects', 'task_comments', 'labels', 'task_labels',
      'households', 'household_members', 'household_invites', 'shopping_items',
      'shopping_section_memory', 'shopping_purchases',
      'google_accounts', 'google_tokens', 'google_calendars')
)
-- 1. Filas de cada tabla de doneT, esté donde esté
select '1 filas' as que, esquema, tabla as objeto,
  (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from %I.%I', esquema, tabla), false, true, '')))[1]::text::bigint as cuantos
from tablas

union all
-- 2. Políticas por tabla
select '2 políticas', schemaname, tablename, count(*)
from pg_policies where schemaname in ('public', 'donet') group by schemaname, tablename

union all
-- 3. Índices, disparadores y claves por tabla
select '3 índices', t.esquema, t.tabla, (select count(*) from pg_index i where i.indrelid = t.oid) from tablas t
union all
select '3 disparadores', t.esquema, t.tabla, (select count(*) from pg_trigger g where g.tgrelid = t.oid and not g.tgisinternal) from tablas t
union all
select '3 restricciones', t.esquema, t.tabla, (select count(*) from pg_constraint k where k.conrelid = t.oid) from tablas t
union all
select '3 permisos', t.esquema, t.tabla,
  (select count(*) from information_schema.role_table_grants g where g.table_schema = t.esquema and g.table_name = t.tabla
     and g.grantee in ('anon', 'authenticated', 'service_role'))
from tablas t

union all
-- 4. Objetos por esquema (sin contar los de extensiones)
select '4 objetos', n.nspname,
  case c.relkind when 'r' then 'tablas' when 'p' then 'tablas' when 'v' then 'vistas' when 'm' then 'vistas materializadas'
    when 'S' then 'secuencias' when 'i' then 'índices' when 'f' then 'tablas externas' else c.relkind::text end,
  count(*)
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname in ('public', 'donet') and c.relkind in ('r', 'p', 'v', 'm', 'S', 'i', 'f')
  and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e')
group by n.nspname, 3
union all
select '4 objetos', n.nspname, 'funciones', count(*)
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname in ('public', 'donet')
  and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
group by n.nspname
union all
select '4 objetos', n.nspname, 'funciones que nombran public.', count(*)
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'donet' and p.prosrc ~* '\mpublic\.'
group by n.nspname

union all
-- 5. Tiempo real
select '5 tiempo real', schemaname, tablename, 1
from pg_publication_tables where pubname = 'supabase_realtime' and schemaname in ('public', 'donet')

union all
-- 6. Permiso de uso del esquema para los roles de la API (1 = sí)
select '6 uso del esquema', s.nspname, r.rolname, has_schema_privilege(r.rolname, s.nspname, 'usage')::int
from (values ('public'), ('donet')) s(nspname)
cross join (values ('anon'), ('authenticated'), ('service_role')) r(rolname)
where to_regnamespace(s.nspname) is not null

union all
-- 7. Permisos por defecto de cada esquema (lo que recibirán las tablas nuevas)
select '7 permisos por defecto', n.nspname, pg_get_userbyid(da.defaclrole) || ' → ' ||
  case da.defaclobjtype when 'r' then 'tablas' when 'S' then 'secuencias' when 'f' then 'funciones' when 'T' then 'tipos' else da.defaclobjtype::text end,
  cardinality(da.defaclacl)
from pg_default_acl da join pg_namespace n on n.oid = da.defaclnamespace
where n.nspname in ('public', 'donet')

order by 1, 2, 3;
