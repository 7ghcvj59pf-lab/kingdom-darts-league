-- ============================================================
-- KINGDOM DARTS LEAGUE 拡張（ドラフト・未実行）
--
-- !!! フェーズ1（01_inspect_schema.sql）の結果を確認し、承認を得るまで実行禁止 !!!
--
-- 方針
--  * 追加のみ: CREATE / ADD COLUMN IF NOT EXISTS（NULL許可）/ CREATE POLICY / CREATE TRIGGER
--  * DROP / TRUNCATE / DELETE / 既存列の型変更は行わない
--  * 既存テーブルへ追加する列はすべて kdl_ 接頭辞で、既存列と衝突しない
--  * 既存の行・RLS・権限には手を加えない
--  * 匿名ユーザーには書き込み権限を一切付与しない（読み取りのみ）
--  * 書き込みは security definer の RPC 経由のみ（関数内で運営権限を確認）
--  * レーティング計算式は登録しない（rating_methods は空のまま）
--
-- 要確認（フェーズ1の結果で調整する箇所）は「要確認」と記載
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 0. 既存テーブルの ID 型をそのまま使うドメイン
--    teams.id / players.id / matches.id の型を自動検出（bigint / uuid など）
-- ------------------------------------------------------------
do $$
declare r record; v text;
begin
  for r in select * from (values ('teams','kdl_team_id'),('players','kdl_player_id'),('matches','kdl_match_id')) x(tbl, dom) loop
    select format_type(a.atttypid, a.atttypmod) into v
      from pg_attribute a
     where a.attrelid = format('public.%I', r.tbl)::regclass
       and a.attname = 'id' and not a.attisdropped;
    if v is null then
      raise exception 'public.%.id が見つかりません（要確認）', r.tbl;
    end if;
    if not exists (select 1 from pg_type t join pg_namespace n on n.oid = t.typnamespace
                    where n.nspname = 'public' and t.typname = r.dom) then
      execute format('create domain public.%I as %s', r.dom, v);
    end if;
  end loop;
end $$;

-- ------------------------------------------------------------
-- 1. 新規テーブル
-- ------------------------------------------------------------
create table if not exists public.kdl_settings (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);
-- 再認証の有効時間（秒）のみ初期値を入れる。勝ち点等のルールは入れない。
insert into public.kdl_settings(key, value) values ('reauth_seconds', '300') on conflict do nothing;

create table if not exists public.seasons (
  id               uuid primary key default gen_random_uuid(),
  name             text not null check (char_length(name) between 1 and 100),
  starts_on        date,
  ends_on          date,
  status           text not null default 'draft' check (status in ('draft','active','closed')),
  rating_locked_at timestamptz,
  rating_locked_by uuid,
  created_at       timestamptz not null default now()
);

create table if not exists public.game_types (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 50),
  description text check (char_length(description) <= 200),
  sort        integer not null default 0,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

create table if not exists public.match_formats (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 100),
  description text check (char_length(description) <= 300),
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

create table if not exists public.format_games (
  id               uuid primary key default gen_random_uuid(),
  format_id        uuid not null references public.match_formats(id),
  game_no          integer not null check (game_no between 1 and 50),
  label            text check (char_length(label) <= 50),
  game_type_id     uuid references public.game_types(id),
  players_per_side integer not null default 1 check (players_per_side between 1 and 8),
  points           integer not null default 1 check (points between 0 and 99),
  active           boolean not null default true,
  created_at       timestamptz not null default now()
);

-- 試合ごとに入力する成績項目（Stats / PPD / MPR 等）。項目は運営画面で定義。
create table if not exists public.stat_fields (
  key        text primary key check (key ~ '^[a-z][a-z0-9_]{0,30}$'),
  label      text not null check (char_length(label) between 1 and 30),
  sort       integer not null default 0,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- レーティング計算方式。初期データは入れない（計算式は未確定）。
create table if not exists public.rating_methods (
  key           text primary key check (key ~ '^[a-z][a-z0-9_]{0,30}$'),
  label         text not null,
  function_name text not null check (function_name ~ '^kdl_rating_[a-z0-9_]+$'),
  description   text,
  active        boolean not null default false,
  created_at    timestamptz not null default now()
);
create unique index if not exists rating_methods_one_active on public.rating_methods ((true)) where active;

create table if not exists public.audit_logs (
  id               bigint generated always as identity primary key,
  changed_at       timestamptz not null default now(),
  changed_by       uuid,
  changed_by_email text,
  table_name       text not null,
  record_id        text,
  action           text not null,
  kind             text not null default 'normal',
  reason           text,
  old_data         jsonb,
  new_data         jsonb
);
create index if not exists audit_logs_changed_at on public.audit_logs (changed_at desc);

-- 既存テーブルの ID 型に依存するテーブル
create table if not exists public.match_lineups (
  match_id  public.kdl_match_id  not null references public.matches(id),
  team_id   public.kdl_team_id   not null references public.teams(id),
  player_id public.kdl_player_id not null references public.players(id),
  side      text not null check (side in ('home','away')),
  primary key (match_id, player_id)
);

create table if not exists public.match_games (
  id               uuid primary key default gen_random_uuid(),
  match_id         public.kdl_match_id not null references public.matches(id),
  game_no          integer not null,
  label            text,
  game_type_name   text,
  players_per_side integer not null,
  points           integer not null,
  winner           text check (winner in ('home','away')),
  home_players     public.kdl_player_id[] not null default '{}',
  away_players     public.kdl_player_id[] not null default '{}',
  updated_at       timestamptz not null default now(),
  unique (match_id, game_no)
);

create table if not exists public.player_registered_ratings (
  id         uuid primary key default gen_random_uuid(),
  season_id  uuid not null references public.seasons(id),
  player_id  public.kdl_player_id not null references public.players(id),
  rating     numeric(8,2) not null check (rating >= 0),
  locked     boolean not null default false,
  updated_at timestamptz not null default now(),
  unique (season_id, player_id)
);

-- チーム代表者権限は 'team_rep' として予約（現時点では未使用）
create table if not exists public.user_roles (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id),
  role       text not null check (role in ('admin','team_rep')),
  team_id    public.kdl_team_id references public.teams(id),
  created_at timestamptz not null default now(),
  unique nulls not distinct (user_id, role, team_id)
);

-- ------------------------------------------------------------
-- 2. 既存テーブルへの列追加（すべて NULL 許可・kdl_ 接頭辞）
--    要確認: matches / player_results に既定値なしの NOT NULL 列があると
--            RPC からの INSERT が失敗するため、フェーズ1の結果で調整する。
-- ------------------------------------------------------------
alter table public.matches
  add column if not exists kdl_season_id       uuid references public.seasons(id),
  add column if not exists kdl_format_id       uuid references public.match_formats(id),
  add column if not exists kdl_format_snapshot jsonb,
  add column if not exists kdl_status          text check (kdl_status in ('in_progress','finalized')),
  add column if not exists kdl_home_team_id    public.kdl_team_id references public.teams(id),
  add column if not exists kdl_away_team_id    public.kdl_team_id references public.teams(id),
  add column if not exists kdl_home_score      integer,
  add column if not exists kdl_away_score      integer,
  add column if not exists kdl_started_at      timestamptz,
  add column if not exists kdl_finalized_at    timestamptz,
  add column if not exists kdl_finalized_by    uuid;

alter table public.player_results
  add column if not exists kdl_match_id     public.kdl_match_id references public.matches(id),
  add column if not exists kdl_player_id    public.kdl_player_id references public.players(id),
  add column if not exists kdl_team_id      public.kdl_team_id references public.teams(id),
  add column if not exists kdl_season_id    uuid references public.seasons(id),
  add column if not exists kdl_stats        jsonb,
  add column if not exists kdl_rating_value numeric(10,4),
  add column if not exists kdl_updated_at   timestamptz;

create index if not exists matches_kdl_season on public.matches (kdl_season_id) where kdl_status is not null;
create index if not exists player_results_kdl_match on public.player_results (kdl_match_id) where kdl_match_id is not null;
create index if not exists player_results_kdl_player on public.player_results (kdl_player_id, kdl_season_id) where kdl_match_id is not null;
create index if not exists match_games_match on public.match_games (match_id);
create index if not exists format_games_format on public.format_games (format_id);

-- ------------------------------------------------------------
-- 3. 公開用ビュー（フロントはこのビューと RPC だけを使う）
--    要確認: teams.group_id / teams.name / players.name / players.team_id の列名
-- ------------------------------------------------------------
create or replace view public.kdl_teams_v as
  select t.id, t.name::text as name, g.name::text as group_name
    from public.teams t
    left join public.groups g on g.id = t.group_id;

create or replace view public.kdl_players_v as
  select p.id, p.name::text as name, p.team_id
    from public.players p;

create or replace view public.kdl_matches_v as
  select m.id, m.kdl_season_id as season_id, m.kdl_format_id as format_id,
         m.kdl_format_snapshot->>'name' as format_name, m.kdl_status as status,
         m.kdl_home_team_id as home_team_id, m.kdl_away_team_id as away_team_id,
         m.kdl_home_score as home_score, m.kdl_away_score as away_score,
         m.kdl_started_at as started_at, m.kdl_finalized_at as finalized_at
    from public.matches m
   where m.kdl_status is not null;

create or replace view public.kdl_player_results_v as
  select r.kdl_match_id as match_id, r.kdl_player_id as player_id, r.kdl_team_id as team_id,
         r.kdl_season_id as season_id, r.kdl_stats as stats, r.kdl_rating_value as rating_value
    from public.player_results r
   where r.kdl_match_id is not null;

-- 確定済み試合のみで集計（勝ち点はフロント側で既存ルールのまま表示）
create or replace view public.kdl_standings_v as
  select m.kdl_season_id as season_id, x.team_id,
         count(*) filter (where x.res = 'W') as w,
         count(*) filter (where x.res = 'L') as l,
         count(*) filter (where x.res = 'D') as d,
         sum(x.gf) as games_for, sum(x.ga) as games_against
    from public.matches m
   cross join lateral (values
     (m.kdl_home_team_id, case when m.kdl_home_score > m.kdl_away_score then 'W' when m.kdl_home_score < m.kdl_away_score then 'L' else 'D' end, m.kdl_home_score, m.kdl_away_score),
     (m.kdl_away_team_id, case when m.kdl_away_score > m.kdl_home_score then 'W' when m.kdl_away_score < m.kdl_home_score then 'L' else 'D' end, m.kdl_away_score, m.kdl_home_score)
   ) x(team_id, res, gf, ga)
   where m.kdl_status = 'finalized'
   group by 1, 2;

-- 試合ごとのレーティング値と当日平均（値は計算方式が設定されるまで NULL）
create or replace view public.kdl_rating_history_v as
  select r.kdl_season_id as season_id, r.kdl_player_id as player_id, r.kdl_match_id as match_id,
         (m.kdl_finalized_at at time zone 'Asia/Tokyo')::date as match_day,
         r.kdl_rating_value as rating_value,
         avg(r.kdl_rating_value) over (
           partition by r.kdl_season_id, r.kdl_player_id, (m.kdl_finalized_at at time zone 'Asia/Tokyo')::date
         ) as day_avg
    from public.player_results r
    join public.matches m on m.id = r.kdl_match_id
   where m.kdl_status = 'finalized';

-- 登録レーティングと通算（シーズン内平均）。要確認: 通算の定義
create or replace view public.kdl_player_ratings_v as
  with res as (
    select r.kdl_season_id as season_id, r.kdl_player_id as player_id,
           avg(r.kdl_rating_value) as cumulative,
           count(r.kdl_rating_value) as rated_matches,
           count(*) as matches
      from public.player_results r
      join public.matches m on m.id = r.kdl_match_id and m.kdl_status = 'finalized'
     group by 1, 2
  )
  select coalesce(g.season_id, res.season_id) as season_id,
         coalesce(g.player_id, res.player_id) as player_id,
         g.rating as registered, coalesce(g.locked, false) as locked,
         res.cumulative, coalesce(res.rated_matches, 0) as rated_matches,
         coalesce(res.matches, 0) as matches
    from public.player_registered_ratings g
    full join res on res.season_id = g.season_id and res.player_id = g.player_id;

-- ------------------------------------------------------------
-- 4. 内部関数
-- ------------------------------------------------------------
create or replace function public.kdl_is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.user_roles where user_id = auth.uid() and role = 'admin');
$$;

create or replace function public.kdl_require_admin() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.kdl_is_admin() then
    raise exception '運営権限がありません' using errcode = '42501';
  end if;
end $$;

create or replace function public.kdl_setting_int(p_key text, p_default integer) returns integer
language sql stable security definer set search_path = public as $$
  select coalesce((select (value #>> '{}')::integer from public.kdl_settings where key = p_key), p_default);
$$;

-- JWT の amr に記録されたパスワード認証時刻が有効時間内か（トークン更新では更新されない）
create or replace function public.kdl_require_reauth() returns void
language plpgsql stable security definer set search_path = public as $$
declare v_limit integer := public.kdl_setting_int('reauth_seconds', 300); v_ok boolean;
begin
  select exists (
    select 1 from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt()->'amr') = 'array' then auth.jwt()->'amr' else '[]'::jsonb end) e
     where e->>'method' = 'password'
       and (e->>'timestamp')::bigint >= extract(epoch from now())::bigint - v_limit
  ) into v_ok;
  if not v_ok then
    raise exception 'パスワードの再認証が必要です（有効時間 % 秒）', v_limit using errcode = '42501';
  end if;
end $$;

create or replace function public.kdl_require_reason(p_reason text) returns text
language plpgsql immutable as $$
declare v text := trim(coalesce(p_reason, ''));
begin
  if char_length(v) = 0 then raise exception '変更理由を入力してください'; end if;
  if char_length(v) > 500 then raise exception '変更理由は500文字以内にしてください'; end if;
  return v;
end $$;

-- 監査トリガーへ理由・種別・ロック解除フラグを渡す（同一トランザクション内のみ有効）
create or replace function public.kdl_begin_change(p_reason text, p_kind text, p_allow_locked boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform set_config('kdl.change_reason', coalesce(p_reason, ''), true);
  perform set_config('kdl.change_kind', coalesce(p_kind, 'normal'), true);
  perform set_config('kdl.allow_locked_edit', case when p_allow_locked then 'on' else 'off' end, true);
end $$;

create or replace function public.kdl_clean_stats(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v jsonb := '{}'::jsonb; f record; s text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then return v; end if;
  for f in select key from public.stat_fields where active loop
    s := nullif(trim(p->>f.key), '');
    if s is not null then
      if s !~ '^-?[0-9]{1,6}(\.[0-9]{1,4})?$' then
        raise exception '成績項目 % の値が不正です', f.key;
      end if;
      v := v || jsonb_build_object(f.key, s::numeric);
    end if;
  end loop;
  return v;
end $$;

-- 計算方式が未設定なら NULL を返す（勝手に計算しない）
create or replace function public.kdl_compute_rating(p_stats jsonb) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v_fn text; v numeric;
begin
  select function_name into v_fn from public.rating_methods where active limit 1;
  if v_fn is null then return null; end if;
  execute format('select public.%I($1)', v_fn) into v using p_stats;
  return v;
end $$;

create or replace function public.kdl_tally(p_match public.kdl_match_id) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.matches m
     set kdl_home_score = coalesce((select sum(points) from public.match_games g where g.match_id = m.id and g.winner = 'home'), 0),
         kdl_away_score = coalesce((select sum(points) from public.match_games g where g.match_id = m.id and g.winner = 'away'), 0)
   where m.id = p_match;
end $$;

create or replace function public.kdl_validate_players(p_match public.kdl_match_id, p_side text, p_players public.kdl_player_id[], p_max integer) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if coalesce(array_length(p_players, 1), 0) > p_max then
    raise exception '選手は % 人までです', p_max;
  end if;
  if exists (select 1 from unnest(p_players) x group by x having count(*) > 1) then
    raise exception '同じ選手が重複しています';
  end if;
  if exists (select 1 from unnest(p_players) x
              where not exists (select 1 from public.match_lineups l
                                 where l.match_id = p_match and l.player_id = x and l.side = p_side)) then
    raise exception '出場登録されていない選手が含まれています';
  end if;
end $$;

create or replace function public.kdl_upsert_result(p_match public.kdl_match_id, p_player public.kdl_player_id, p_stats jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.player_results where kdl_match_id = p_match and kdl_player_id = p_player) then
    update public.player_results
       set kdl_stats = p_stats, kdl_updated_at = now()
     where kdl_match_id = p_match and kdl_player_id = p_player
       and kdl_stats is distinct from p_stats;
  else
    insert into public.player_results (kdl_match_id, kdl_player_id, kdl_team_id, kdl_season_id, kdl_stats, kdl_updated_at)
    select p_match, p_player, l.team_id, m.kdl_season_id, p_stats, now()
      from public.match_lineups l join public.matches m on m.id = l.match_id
     where l.match_id = p_match and l.player_id = p_player;
  end if;
end $$;

-- ------------------------------------------------------------
-- 5. ロック・監査トリガー
-- ------------------------------------------------------------
create or replace function public.kdl_guard_match() returns trigger
language plpgsql as $$
begin
  if old.kdl_status = 'finalized'
     and coalesce(current_setting('kdl.allow_locked_edit', true), 'off') <> 'on' then
    raise exception '確定済みの試合は編集できません' using errcode = '42501';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create or replace function public.kdl_guard_child() returns trigger
language plpgsql as $$
begin
  if coalesce(current_setting('kdl.allow_locked_edit', true), 'off') <> 'on'
     and exists (select 1 from public.matches m
                  where m.kdl_status = 'finalized'
                    and m.id::text in (to_jsonb(old)->>tg_argv[0], to_jsonb(new)->>tg_argv[0])) then
    raise exception '確定済みの試合は編集できません' using errcode = '42501';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create or replace function public.kdl_guard_rating() returns trigger
language plpgsql as $$
begin
  if tg_op = 'UPDATE' and old.locked and not new.locked then
    raise exception '固定済みの登録レーティングは固定解除できません' using errcode = '42501';
  end if;
  if coalesce(current_setting('kdl.allow_locked_edit', true), 'off') <> 'on' then
    if tg_op in ('UPDATE','DELETE') and old.locked then
      raise exception '固定済みの登録レーティングは変更できません' using errcode = '42501';
    end if;
    if tg_op = 'INSERT' and exists (select 1 from public.seasons where id = new.season_id and rating_locked_at is not null) then
      raise exception '固定済みシーズンへの登録は運営の修正手続きが必要です' using errcode = '42501';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;

create or replace function public.kdl_audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE','DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT','UPDATE') then to_jsonb(new) end;
begin
  if tg_op = 'UPDATE' and v_old = v_new then return null; end if;
  insert into public.audit_logs (table_name, record_id, action, kind, reason, old_data, new_data, changed_by, changed_by_email)
  values (tg_table_name,
          coalesce(v_new->>'id', v_old->>'id', v_new->>'key', v_old->>'key'),
          tg_op,
          coalesce(nullif(current_setting('kdl.change_kind', true), ''), 'normal'),
          nullif(current_setting('kdl.change_reason', true), ''),
          v_old, v_new, auth.uid(), auth.jwt()->>'email');
  return null;
end $$;

create or replace function public.kdl_audit_immutable() returns trigger
language plpgsql as $$
begin
  raise exception '変更履歴は編集・削除できません' using errcode = '42501';
end $$;

create or replace trigger kdl_guard before update or delete on public.matches
  for each row execute function public.kdl_guard_match();

create or replace trigger kdl_guard before insert or update or delete on public.match_games
  for each row execute function public.kdl_guard_child('match_id');

create or replace trigger kdl_guard before insert or update or delete on public.match_lineups
  for each row execute function public.kdl_guard_child('match_id');

create or replace trigger kdl_guard before insert or update or delete on public.player_results
  for each row execute function public.kdl_guard_child('kdl_match_id');

create or replace trigger kdl_guard before insert or update or delete on public.player_registered_ratings
  for each row execute function public.kdl_guard_rating();

do $$
declare t text;
begin
  foreach t in array array['matches','player_results','match_games','match_lineups','player_registered_ratings',
                           'seasons','match_formats','format_games','game_types','stat_fields','rating_methods',
                           'user_roles','kdl_settings'] loop
    execute format('create or replace trigger kdl_audit after insert or update or delete on public.%I for each row execute function public.kdl_audit()', t);
  end loop;
end $$;

create or replace trigger kdl_immutable before update or delete on public.audit_logs
  for each row execute function public.kdl_audit_immutable();
create or replace trigger kdl_immutable_truncate before truncate on public.audit_logs
  for each statement execute function public.kdl_audit_immutable();

-- ------------------------------------------------------------
-- 6. RPC（すべて運営権限をサーバー側で確認）
-- ------------------------------------------------------------
create or replace function public.kdl_save_season(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v_name text := trim(coalesce(p->>'name', '')); v_status text := coalesce(nullif(p->>'status', ''), 'draft');
begin
  perform public.kdl_require_admin();
  if char_length(v_name) not between 1 and 100 then raise exception 'シーズン名を入力してください'; end if;
  if v_status not in ('draft','active','closed') then raise exception '状態が不正です'; end if;
  perform public.kdl_begin_change('シーズン設定', 'normal', false);
  if v_id is null then
    insert into public.seasons (name, starts_on, ends_on, status)
    values (v_name, nullif(p->>'starts_on', '')::date, nullif(p->>'ends_on', '')::date, v_status)
    returning id into v_id;
  else
    update public.seasons set name = v_name, starts_on = nullif(p->>'starts_on', '')::date,
           ends_on = nullif(p->>'ends_on', '')::date, status = v_status
     where id = v_id;
    if not found then raise exception 'シーズンが見つかりません'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.kdl_lock_season_ratings(p_season uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.kdl_require_admin();
  if not exists (select 1 from public.seasons where id = p_season) then raise exception 'シーズンが見つかりません'; end if;
  if exists (select 1 from public.seasons where id = p_season and rating_locked_at is not null) then
    raise exception '既に固定済みです';
  end if;
  perform public.kdl_begin_change('シーズン開始・登録レーティング固定', 'normal', false);
  update public.player_registered_ratings set locked = true, updated_at = now() where season_id = p_season;
  update public.seasons
     set rating_locked_at = now(), rating_locked_by = auth.uid(),
         status = case when status = 'draft' then 'active' else status end
   where id = p_season;
end $$;

create or replace function public.kdl_set_registered_rating(p_season uuid, p_player public.kdl_player_id, p_rating numeric, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_locked boolean;
begin
  perform public.kdl_require_admin();
  select rating_locked_at is not null into v_locked from public.seasons where id = p_season;
  if v_locked is null then raise exception 'シーズンが見つかりません'; end if;
  if p_rating is null or p_rating < 0 or p_rating >= 1000000 then raise exception 'レーティングの値が不正です'; end if;
  if not exists (select 1 from public.kdl_players_v where id = p_player) then raise exception '選手が見つかりません'; end if;
  if v_locked then
    perform public.kdl_require_reauth();
    perform public.kdl_begin_change(public.kdl_require_reason(p_reason), 'correction', true);
  else
    perform public.kdl_begin_change(coalesce(nullif(trim(p_reason), ''), '登録レーティング設定（固定前）'), 'normal', false);
  end if;
  insert into public.player_registered_ratings (season_id, player_id, rating, locked, updated_at)
  values (p_season, p_player, p_rating, v_locked, now())
  on conflict (season_id, player_id) do update set rating = excluded.rating, updated_at = now()
   where public.player_registered_ratings.rating is distinct from excluded.rating;
  perform public.kdl_begin_change('', 'normal', false);
end $$;

create or replace function public.kdl_save_game_type(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v_name text := trim(coalesce(p->>'name', ''));
begin
  perform public.kdl_require_admin();
  if char_length(v_name) not between 1 and 50 then raise exception '種目名を入力してください'; end if;
  perform public.kdl_begin_change('種目設定', 'normal', false);
  if v_id is null then
    insert into public.game_types (name, description, sort, active)
    values (v_name, nullif(trim(p->>'description'), ''), coalesce((p->>'sort')::integer, 0), coalesce((p->>'active')::boolean, true))
    returning id into v_id;
  else
    update public.game_types set name = v_name, description = nullif(trim(p->>'description'), ''),
           sort = coalesce((p->>'sort')::integer, 0), active = coalesce((p->>'active')::boolean, true)
     where id = v_id;
    if not found then raise exception '種目が見つかりません'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.kdl_save_stat_field(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_key text := lower(trim(coalesce(p->>'key', ''))); v_label text := trim(coalesce(p->>'label', ''));
begin
  perform public.kdl_require_admin();
  if v_key !~ '^[a-z][a-z0-9_]{0,30}$' then raise exception 'キーは半角英小文字・数字・_ で入力してください'; end if;
  if char_length(v_label) not between 1 and 30 then raise exception '表示名を入力してください'; end if;
  perform public.kdl_begin_change('成績項目設定', 'normal', false);
  insert into public.stat_fields (key, label, sort, active)
  values (v_key, v_label, coalesce((p->>'sort')::integer, 0), coalesce((p->>'active')::boolean, true))
  on conflict (key) do update set label = excluded.label, sort = excluded.sort, active = excluded.active;
end $$;

-- 削除したゲームは無効化（active=false）として保持。開始済み試合はスナップショットで保護。
create or replace function public.kdl_save_format(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := nullif(p->>'id', '')::uuid; v_name text := trim(coalesce(p->>'name', ''));
  g jsonb; n integer := 0; v_gid uuid; v_keep uuid[] := '{}'; v_pps integer; v_pts integer;
begin
  perform public.kdl_require_admin();
  if char_length(v_name) not between 1 and 100 then raise exception '形式名を入力してください'; end if;
  if jsonb_typeof(p->'games') <> 'array' then raise exception 'ゲームの定義が不正です'; end if;
  if jsonb_array_length(p->'games') > 50 then raise exception 'ゲーム数は50までです'; end if;
  perform public.kdl_begin_change('試合形式設定', 'normal', false);
  if v_id is null then
    insert into public.match_formats (name, description, active)
    values (v_name, nullif(trim(p->>'description'), ''), coalesce((p->>'active')::boolean, true))
    returning id into v_id;
  else
    update public.match_formats set name = v_name, description = nullif(trim(p->>'description'), ''),
           active = coalesce((p->>'active')::boolean, true)
     where id = v_id;
    if not found then raise exception '試合形式が見つかりません'; end if;
  end if;
  for g in select * from jsonb_array_elements(p->'games') loop
    n := n + 1;
    v_pps := coalesce((g->>'players_per_side')::integer, 1);
    v_pts := coalesce((g->>'points')::integer, 1);
    if v_pps not between 1 and 8 then raise exception 'ゲーム % の人数が不正です', n; end if;
    if v_pts not between 0 and 99 then raise exception 'ゲーム % の点数が不正です', n; end if;
    if char_length(coalesce(g->>'label', '')) > 50 then raise exception 'ゲーム % の名称が長すぎます', n; end if;
    v_gid := nullif(g->>'id', '')::uuid;
    if v_gid is not null and exists (select 1 from public.format_games where id = v_gid and format_id = v_id) then
      update public.format_games
         set game_no = n, label = nullif(trim(g->>'label'), ''), game_type_id = nullif(g->>'game_type_id', '')::uuid,
             players_per_side = v_pps, points = v_pts, active = true
       where id = v_gid;
    else
      insert into public.format_games (format_id, game_no, label, game_type_id, players_per_side, points)
      values (v_id, n, nullif(trim(g->>'label'), ''), nullif(g->>'game_type_id', '')::uuid, v_pps, v_pts)
      returning id into v_gid;
    end if;
    v_keep := v_keep || v_gid;
  end loop;
  update public.format_games set active = false where format_id = v_id and active and not (id = any (v_keep));
  return v_id;
end $$;

create or replace function public.kdl_start_match(
  p_season uuid, p_format uuid, p_home public.kdl_team_id, p_away public.kdl_team_id,
  p_home_players public.kdl_player_id[], p_away_players public.kdl_player_id[]
) returns public.kdl_match_id
language plpgsql security definer set search_path = public as $$
declare v_id public.kdl_match_id; v_snap jsonb;
begin
  perform public.kdl_require_admin();
  if p_home is null or p_away is null or p_home = p_away then raise exception '対戦チームが不正です'; end if;
  if not exists (select 1 from public.seasons where id = p_season and status <> 'closed') then
    raise exception 'シーズンが存在しないか終了しています';
  end if;
  if coalesce(array_length(p_home_players, 1), 0) = 0 or coalesce(array_length(p_away_players, 1), 0) = 0 then
    raise exception '両チームの出場選手を選択してください';
  end if;
  if exists (select 1 from unnest(p_home_players) x where not exists (select 1 from public.kdl_players_v v where v.id = x and v.team_id = p_home))
     or exists (select 1 from unnest(p_away_players) x where not exists (select 1 from public.kdl_players_v v where v.id = x and v.team_id = p_away)) then
    raise exception '他チームの選手が含まれています';
  end if;
  if exists (select 1 from public.matches where kdl_season_id = p_season and kdl_status is not null
              and ((kdl_home_team_id = p_home and kdl_away_team_id = p_away) or (kdl_home_team_id = p_away and kdl_away_team_id = p_home))) then
    raise exception 'この対戦カードは既に開始済みです';
  end if;
  select jsonb_build_object('format_id', f.id, 'name', f.name, 'games', coalesce((
           select jsonb_agg(jsonb_build_object('label', g.label, 'game_type_id', g.game_type_id, 'game_type_name', gt.name,
                                               'players_per_side', g.players_per_side, 'points', g.points) order by g.game_no)
             from public.format_games g left join public.game_types gt on gt.id = g.game_type_id
            where g.format_id = f.id and g.active), '[]'::jsonb))
    into v_snap
    from public.match_formats f where f.id = p_format and f.active;
  if v_snap is null or jsonb_array_length(v_snap->'games') = 0 then
    raise exception '試合形式が無効か、ゲームが登録されていません';
  end if;
  perform public.kdl_begin_change('試合開始', 'normal', false);
  insert into public.matches (kdl_season_id, kdl_format_id, kdl_format_snapshot, kdl_status,
                              kdl_home_team_id, kdl_away_team_id, kdl_home_score, kdl_away_score, kdl_started_at)
  values (p_season, p_format, v_snap, 'in_progress', p_home, p_away, 0, 0, now())
  returning id into v_id;
  insert into public.match_lineups (match_id, team_id, player_id, side)
  select v_id, p_home, x, 'home' from unnest(p_home_players) x
  union all
  select v_id, p_away, x, 'away' from unnest(p_away_players) x;
  insert into public.match_games (match_id, game_no, label, game_type_name, players_per_side, points)
  select v_id, e.ord, e.val->>'label', e.val->>'game_type_name', (e.val->>'players_per_side')::integer, (e.val->>'points')::integer
    from jsonb_array_elements(v_snap->'games') with ordinality e(val, ord);
  return v_id;
end $$;

create or replace function public.kdl_save_game(
  p_match public.kdl_match_id, p_game_no integer, p_winner text,
  p_home_players public.kdl_player_id[], p_away_players public.kdl_player_id[]
) returns void
language plpgsql security definer set search_path = public as $$
declare v_pps integer;
begin
  perform public.kdl_require_admin();
  if not exists (select 1 from public.matches where id = p_match and kdl_status = 'in_progress') then
    raise exception '進行中の試合ではありません';
  end if;
  if p_winner is not null and p_winner not in ('home','away') then raise exception '勝者の指定が不正です'; end if;
  select players_per_side into v_pps from public.match_games where match_id = p_match and game_no = p_game_no;
  if v_pps is null then raise exception 'ゲームが見つかりません'; end if;
  perform public.kdl_validate_players(p_match, 'home', coalesce(p_home_players, '{}'), v_pps);
  perform public.kdl_validate_players(p_match, 'away', coalesce(p_away_players, '{}'), v_pps);
  perform public.kdl_begin_change('試合入力', 'normal', false);
  update public.match_games
     set winner = p_winner, home_players = coalesce(p_home_players, '{}'), away_players = coalesce(p_away_players, '{}'), updated_at = now()
   where match_id = p_match and game_no = p_game_no;
  perform public.kdl_tally(p_match);
end $$;

create or replace function public.kdl_save_player_stats(p_match public.kdl_match_id, p_player public.kdl_player_id, p_stats jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.kdl_require_admin();
  if not exists (select 1 from public.matches where id = p_match and kdl_status = 'in_progress') then
    raise exception '進行中の試合ではありません';
  end if;
  if not exists (select 1 from public.match_lineups where match_id = p_match and player_id = p_player) then
    raise exception '出場登録されていない選手です';
  end if;
  perform public.kdl_begin_change('成績入力', 'normal', false);
  perform public.kdl_upsert_result(p_match, p_player, public.kdl_clean_stats(p_stats));
end $$;

create or replace function public.kdl_finalize_match(p_match public.kdl_match_id) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.kdl_require_admin();
  if not exists (select 1 from public.matches where id = p_match and kdl_status = 'in_progress') then
    raise exception '進行中の試合ではありません';
  end if;
  if exists (select 1 from public.match_games where match_id = p_match and winner is null) then
    raise exception '勝敗が未入力のゲームがあります';
  end if;
  perform public.kdl_begin_change('試合終了・確定', 'normal', false);
  insert into public.player_results (kdl_match_id, kdl_player_id, kdl_team_id, kdl_season_id, kdl_stats, kdl_updated_at)
  select l.match_id, l.player_id, l.team_id, m.kdl_season_id, '{}'::jsonb, now()
    from public.match_lineups l join public.matches m on m.id = l.match_id
   where l.match_id = p_match
     and not exists (select 1 from public.player_results r where r.kdl_match_id = p_match and r.kdl_player_id = l.player_id);
  update public.player_results set kdl_rating_value = public.kdl_compute_rating(kdl_stats)
   where kdl_match_id = p_match and kdl_rating_value is distinct from public.kdl_compute_rating(kdl_stats);
  perform public.kdl_tally(p_match);
  update public.matches set kdl_status = 'finalized', kdl_finalized_at = now(), kdl_finalized_by = auth.uid()
   where id = p_match;
end $$;

-- 確定済み試合の修正（運営・再認証・理由必須）
create or replace function public.kdl_admin_correct_match(p_match public.kdl_match_id, p_games jsonb, p_stats jsonb, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare g jsonb; s jsonb; v_pps integer; v_no integer; v_h public.kdl_player_id[]; v_a public.kdl_player_id[]; v_p public.kdl_player_id; v_reason text;
begin
  perform public.kdl_require_admin();
  perform public.kdl_require_reauth();
  v_reason := public.kdl_require_reason(p_reason);
  if not exists (select 1 from public.matches where id = p_match and kdl_status = 'finalized') then
    raise exception '確定済みの試合ではありません';
  end if;
  perform public.kdl_begin_change(v_reason, 'correction', true);
  for g in select * from jsonb_array_elements(coalesce(p_games, '[]'::jsonb)) loop
    v_no := (g->>'game_no')::integer;
    select players_per_side into v_pps from public.match_games where match_id = p_match and game_no = v_no;
    if v_pps is null then raise exception 'ゲーム % が見つかりません', v_no; end if;
    if coalesce(g->>'winner', '') not in ('home','away') then raise exception '確定済み試合の勝敗は空にできません'; end if;
    select coalesce(array_agg((e #>> '{}')::public.kdl_player_id), '{}') into v_h from jsonb_array_elements(coalesce(g->'home_players', '[]'::jsonb)) e;
    select coalesce(array_agg((e #>> '{}')::public.kdl_player_id), '{}') into v_a from jsonb_array_elements(coalesce(g->'away_players', '[]'::jsonb)) e;
    perform public.kdl_validate_players(p_match, 'home', v_h, v_pps);
    perform public.kdl_validate_players(p_match, 'away', v_a, v_pps);
    update public.match_games set winner = g->>'winner', home_players = v_h, away_players = v_a, updated_at = now()
     where match_id = p_match and game_no = v_no
       and (winner, home_players, away_players) is distinct from (g->>'winner', v_h, v_a);
  end loop;
  for s in select * from jsonb_array_elements(coalesce(p_stats, '[]'::jsonb)) loop
    v_p := (s->>'player_id')::public.kdl_player_id;
    if not exists (select 1 from public.match_lineups where match_id = p_match and player_id = v_p) then
      raise exception '出場登録されていない選手です';
    end if;
    perform public.kdl_upsert_result(p_match, v_p, public.kdl_clean_stats(s->'stats'));
  end loop;
  update public.player_results set kdl_rating_value = public.kdl_compute_rating(kdl_stats)
   where kdl_match_id = p_match and kdl_rating_value is distinct from public.kdl_compute_rating(kdl_stats);
  perform public.kdl_tally(p_match);
  perform public.kdl_begin_change('', 'normal', false);
end $$;

-- 計算方式を設定・変更した後の一括再計算（運営・再認証・理由必須）
create or replace function public.kdl_recompute_ratings(p_season uuid, p_reason text) returns integer
language plpgsql security definer set search_path = public as $$
declare v_count integer;
begin
  perform public.kdl_require_admin();
  perform public.kdl_require_reauth();
  perform public.kdl_begin_change(public.kdl_require_reason(p_reason), 'correction', true);
  update public.player_results set kdl_rating_value = public.kdl_compute_rating(kdl_stats)
   where kdl_season_id = p_season and kdl_match_id is not null
     and kdl_rating_value is distinct from public.kdl_compute_rating(kdl_stats);
  get diagnostics v_count = row_count;
  perform public.kdl_begin_change('', 'normal', false);
  return v_count;
end $$;

-- ------------------------------------------------------------
-- 7. RLS・権限（新規オブジェクトのみ。既存テーブルの RLS/権限は変更しない）
-- ------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['kdl_settings','seasons','game_types','match_formats','format_games','stat_fields',
                           'rating_methods','match_lineups','match_games','player_registered_ratings',
                           'user_roles','audit_logs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke insert, update, delete, truncate on public.%I from anon, authenticated', t);
  end loop;
  foreach t in array array['kdl_settings','seasons','game_types','match_formats','format_games','stat_fields',
                           'rating_methods','match_lineups','match_games','player_registered_ratings'] loop
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'kdl public read') then
      execute format('create policy "kdl public read" on public.%I for select to anon, authenticated using (true)', t);
    end if;
    execute format('grant select on public.%I to anon, authenticated', t);
  end loop;
end $$;

revoke all on public.audit_logs from anon, authenticated;
grant select on public.audit_logs to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'audit_logs' and policyname = 'kdl admin read') then
    create policy "kdl admin read" on public.audit_logs for select to authenticated using (public.kdl_is_admin());
  end if;
end $$;

revoke all on public.user_roles from anon;
grant select on public.user_roles to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'user_roles' and policyname = 'kdl own or admin read') then
    create policy "kdl own or admin read" on public.user_roles for select to authenticated
      using (user_id = auth.uid() or public.kdl_is_admin());
  end if;
end $$;

grant select on public.kdl_teams_v, public.kdl_players_v, public.kdl_matches_v, public.kdl_player_results_v,
                 public.kdl_standings_v, public.kdl_rating_history_v, public.kdl_player_ratings_v
  to anon, authenticated;

-- 関数の実行権限: 内部関数は外部から呼べないようにし、RPC のみ authenticated に許可
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname like 'kdl\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname = any (array['kdl_is_admin','kdl_save_season','kdl_lock_season_ratings','kdl_set_registered_rating',
                              'kdl_save_game_type','kdl_save_stat_field','kdl_save_format','kdl_start_match',
                              'kdl_save_game','kdl_save_player_stats','kdl_finalize_match',
                              'kdl_admin_correct_match','kdl_recompute_ratings']) then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;

commit;
