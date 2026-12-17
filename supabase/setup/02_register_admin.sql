-- ============================================================
-- 運営者アカウントの登録（DRAFT_0001 適用後・承認後に実行）
--
-- 1. Supabase ダッシュボード > Authentication > Users > Add user で
--    運営者のメールアドレスとパスワードを作成（パスワードはここに書かない）
-- 2. 下の 'admin@example.com' を実際のメールアドレスに置き換えて実行
-- ============================================================
insert into public.user_roles (user_id, role)
select id, 'admin' from auth.users where email = 'admin@example.com'
on conflict do nothing;
