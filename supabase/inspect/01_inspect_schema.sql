-- ============================================================
-- フェーズ1: 既存スキーマ確認（読み取り専用）
-- SELECT のみ。データ・構造は一切変更しません。
-- Supabase ダッシュボード > SQL Editor で実行し、結果を共有してください。
-- ============================================================

-- 1. 列構成（型・NULL可否・既定値）
select table_name, ordinal_position, column_name, data_type, udt_name,
       is_nullable, column_default
from information_schema.columns
where table_schema = 'public'
  and table_name in ('groups','teams','players','matches','player_results')
order by table_name, ordinal_position;

-- 2. 制約（PK / FK / UNIQUE / CHECK）
select c.conrelid::regclass as table_name, c.conname, c.contype,
       pg_get_constraintdef(c.oid) as definition
from pg_constraint c
join pg_class t on t.oid = c.conrelid
join pg_namespace n on n.oid = t.relnamespace
where n.nspname = 'public'
  and t.relname in ('groups','teams','players','matches','player_results')
order by 1, 2;

-- 3. RLS の有効状態
select t.relname as table_name, t.relrowsecurity as rls_enabled,
       t.relforcerowsecurity as rls_forced
from pg_class t
join pg_namespace n on n.oid = t.relnamespace
where n.nspname = 'public'
  and t.relname in ('groups','teams','players','matches','player_results');

-- 4. RLS ポリシー
select tablename, policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname = 'public'
order by tablename, policyname;

-- 5. トリガー
select event_object_table, trigger_name, action_timing,
       event_manipulation, action_statement
from information_schema.triggers
where event_object_schema = 'public'
order by 1, 2;

-- 6. anon / authenticated への権限
select table_name, grantee, string_agg(privilege_type, ', ' order by privilege_type) as privileges
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in ('groups','teams','players','matches','player_results')
  and grantee in ('anon','authenticated')
group by 1, 2
order by 1, 2;

-- 7. インデックス
select tablename, indexname, indexdef
from pg_indexes
where schemaname = 'public'
  and tablename in ('groups','teams','players','matches','player_results')
order by 1, 2;

-- 8. 件数のみ（中身は表示しません）
select 'groups' as table_name, count(*) from public.groups
union all select 'teams', count(*) from public.teams
union all select 'players', count(*) from public.players
union all select 'matches', count(*) from public.matches
union all select 'player_results', count(*) from public.player_results;

-- 9. 既存の関数・ビュー・Postgres バージョン
select p.proname, pg_get_function_identity_arguments(p.oid) as args
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' order by 1;

select table_name from information_schema.views where table_schema = 'public' order by 1;

select version();
