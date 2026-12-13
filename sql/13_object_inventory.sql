-- =============================================================================
-- 13_object_inventory.sql - counts of every kind of database object that the
-- build created (written to output/object_inventory.txt by build_database.sh)
-- =============================================================================
SELECT object_type, count FROM (
  SELECT 1 o, 'Tables' object_type, count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='academic' AND c.relkind='r'
  UNION ALL SELECT 2, 'Views', count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='academic' AND c.relkind='v'
  UNION ALL SELECT 3, 'Materialized views', count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='academic' AND c.relkind='m'
  UNION ALL SELECT 4, 'Domains', count(*) FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace WHERE n.nspname='academic' AND t.typtype='d'
  UNION ALL SELECT 5, 'Functions', count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='academic' AND p.prokind='f' AND p.prorettype <> 'trigger'::regtype
  UNION ALL SELECT 6, 'Trigger functions', count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='academic' AND p.prorettype = 'trigger'::regtype
  UNION ALL SELECT 7, 'Stored procedures', count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='academic' AND p.prokind='p'
  UNION ALL SELECT 8, 'Triggers', count(*) FROM pg_trigger tg JOIN pg_class c ON c.oid=tg.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='academic' AND NOT tg.tgisinternal
  UNION ALL SELECT 9, 'Primary keys', count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid=k.connamespace WHERE n.nspname='academic' AND contype='p'
  UNION ALL SELECT 10, 'Foreign keys', count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid=k.connamespace WHERE n.nspname='academic' AND contype='f'
  UNION ALL SELECT 11, 'Unique constraints', count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid=k.connamespace WHERE n.nspname='academic' AND contype='u'
  UNION ALL SELECT 12, 'Check constraints (tables + domains)', count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid=k.connamespace WHERE n.nspname='academic' AND contype='c'
  UNION ALL SELECT 13, 'Exclusion constraints', count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid=k.connamespace WHERE n.nspname='academic' AND contype='x'
  UNION ALL SELECT 14, 'Indexes (all)', count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='academic' AND c.relkind='i'
  UNION ALL SELECT 15, 'Row-level security policies', count(*) FROM pg_policies WHERE schemaname='academic'
  UNION ALL SELECT 16, 'Tables with RLS enabled', count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='academic' AND c.relrowsecurity
  UNION ALL SELECT 17, 'Group roles (ur_*)', count(*) FROM pg_roles WHERE rolname LIKE 'ur\_%'
  UNION ALL SELECT 18, 'Demo roles (demo_*)', count(*) FROM pg_roles WHERE rolname LIKE 'demo\_%'
) x ORDER BY o;
