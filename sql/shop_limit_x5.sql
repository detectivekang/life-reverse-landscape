-- 루비 상점: 주간/시즌 구매 한도를 지금의 5배로
-- 적용: Supabase SQL Editor 에 통째로 붙여 넣고 Run.
--
-- 안전장치: 처음 실행할 때 원래 한도를 shop_limit_backup 에 저장해 두고, 항상 "원래 값 x 5" 로 맞춘다.
--           그래서 여러 번 실행해도 25배, 125배로 불어나지 않는다.
--           (한도 없음(null)인 상품은 그대로 무제한)
-- 되돌리기: 맨 아래 주석의 "되돌리기" 쿼리 실행.

create table if not exists public.shop_limit_backup (
  item_id      text primary key,
  weekly_limit int,
  season_limit int,
  saved_at     timestamptz not null default now()
);
alter table public.shop_limit_backup enable row level security;
revoke all on public.shop_limit_backup from anon, authenticated;

-- 1) 원래 한도 저장 (이미 저장돼 있으면 건드리지 않음)
insert into public.shop_limit_backup (item_id, weekly_limit, season_limit)
select id, weekly_limit, season_limit
  from public.shop_items
 where weekly_limit is not null or season_limit is not null
on conflict (item_id) do nothing;

-- 2) 원래 값 x 5 로 설정
update public.shop_items s
   set weekly_limit = case when b.weekly_limit is null then null else b.weekly_limit * 5 end,
       season_limit = case when b.season_limit is null then null else b.season_limit * 5 end
  from public.shop_limit_backup b
 where b.item_id = s.id;

-- 확인: 이전(원래) 한도 -> 지금 한도
select s.sort, s.id, s.name,
       b.weekly_limit as weekly_before, s.weekly_limit as weekly_now,
       b.season_limit as season_before, s.season_limit as season_now
  from public.shop_items s
  join public.shop_limit_backup b on b.item_id = s.id
 order by s.sort;

-- ─ 참고 ─────────────────────────────────────────────
-- · 스타터 패키지처럼 "시즌 1회" 한정 상품도 같이 5회가 됩니다.
--   패키지(category = 'pack')만 빼고 싶으면, 위 1) 을 실행한 직후 2) 를 실행하기 전에 아래 한 줄을 먼저 실행하세요.
--     delete from public.shop_limit_backup where item_id in (select id from public.shop_items where category = 'pack');
--   (이미 5배로 만든 뒤라면 아래 "되돌리기" 에 and s.category = 'pack' 을 붙여서 패키지만 되돌리세요.)
-- · supabase_shop_starter_pack.sql 같은 상품 설정 SQL 을 나중에 다시 실행하면 한도가 원래대로 덮어써집니다.
--   그때는 이 파일을 다시 실행하세요(백업된 원래 값 x 5 로 다시 맞춰요).
-- · 네온 호드의 "오늘의 상점(차원 조각)" 하루 구매 한도는 별도 시스템이라 이 SQL 로는 바뀌지 않습니다.
--
-- 되돌리기(원래 한도로):
--   update public.shop_items s set weekly_limit = b.weekly_limit, season_limit = b.season_limit
--     from public.shop_limit_backup b where b.item_id = s.id;
