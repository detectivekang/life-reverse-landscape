-- 기존에 환생한 기록을 환생왕 랭킹에 보정하기 (관리자용)
-- 왜 필요한가: 저장이 서버에서 거부되던 동안의 환생은 서버에 흔적이 없어서, 게임이 다시 올리기 전까지 랭킹에 안 보인다.
-- 순서: (0) 누가 비어 있는지 확인 -> (1) 이름으로 대상이 맞는지 미리보기 -> (2) 횟수를 넣어 반영
-- 모두 Supabase SQL Editor 에서 실행. 반영은 rebirth_scores 에만 쓰고, 이미 있는 값보다 큰 값으로만 올린다(내려가지 않음).

-- ===== (0) 환생 이력이 있는데 이번 시즌 환생왕 기록이 없는 사람 찾기 =====
-- rebirth_lifetime 은 '평생' 환생 횟수라서(월 시즌 정산 환생·지난달 환생 포함) 이번 시즌 횟수보다 크거나 같다. 참고용이다.
select coalesce(n.name, '(이름 없음)') as name,
       s.user_id,
       s.data->>'rebirthCount'    as rebirth_lifetime,
       s.data->>'seasonRebirths'  as season_rebirths,   -- 게임이 기억하는 이번 시즌 횟수(복구분 포함)
       s.data->>'missionRebirths' as mission_rebirths,  -- 업데이트 이후 직접 환생한 횟수
       s.data->>'missionMonth'    as mission_month,
       s.server_saved_at
from public.saves s
left join lateral (select e.name from public.leaderboard_entries e
                    where e.user_id = s.user_id and e.name is not null
                    order by e.updated_at desc nulls last limit 1) n on true
where coalesce((s.data->>'rebirthCount')::numeric, 0) > 0
  and not exists (select 1 from public.rebirth_scores r
                   where r.user_id = s.user_id
                     and r.season = to_char(now() at time zone 'Asia/Seoul','YYYY-MM'))
order by s.server_saved_at desc
limit 50;

-- ===== (1) 미리보기: 아래 목록의 이름과 횟수를 고쳐서 실행 -> 같은 이름이 여러 명이면 user_id 를 확인하세요 =====
with fix(name, cnt) as (values
  ('미나미', 12),      -- <- 이름, 이번 시즌 환생 횟수
  ('제이', 8)
)
select f.name as 입력이름, f.cnt as 넣을횟수, e.user_id, e.name as 실제이름,
       r.cnt as 현재기록
from fix f
left join lateral (select x.user_id, x.name from public.leaderboard_entries x
                    where x.name = f.name order by x.updated_at desc nulls last limit 5) e on true
left join public.rebirth_scores r
       on r.user_id = e.user_id and r.season = to_char(now() at time zone 'Asia/Seoul','YYYY-MM');

-- ===== (2) 반영: (1)과 같은 목록으로 실행. 이름 대신 user_id 를 쓰고 싶으면 아래 fix 의 name 열 대신 uid 를 넣으세요 =====
with fix(name, cnt) as (values
  ('미나미', 12),
  ('제이', 8)
),
target as (
  select distinct on (f.name) f.cnt, e.user_id, e.name as real_name
  from fix f
  join public.leaderboard_entries e on e.name = f.name
  order by f.name, e.updated_at desc nulls last
)
insert into public.rebirth_scores (season, user_id, name, cnt, season_total, updated_at)
select to_char(now() at time zone 'Asia/Seoul','YYYY-MM'), t.user_id, t.real_name, t.cnt,
       (t.cnt * (t.cnt + 1) / 2) * 1e16,      -- N회 환생에 필요한 최소 시즌 누적 수입(동점 정렬용 기본값)
       now()
from target t
on conflict (season, user_id) do update set
  name         = coalesce(excluded.name, rebirth_scores.name),
  updated_at   = case when excluded.cnt > rebirth_scores.cnt then now() else rebirth_scores.updated_at end,
  cnt          = greatest(rebirth_scores.cnt, excluded.cnt),
  season_total = greatest(rebirth_scores.season_total, excluded.season_total);

select season, name, cnt, season_total from public.rebirth_scores order by cnt desc, season_total desc limit 20;

-- ===== 잘못 넣었을 때: 횟수를 정확한 값으로 되돌리기 (위 반영은 큰 값만 올리므로 낮추려면 이걸 쓰세요) =====
-- update public.rebirth_scores set cnt = 5
--  where season = to_char(now() at time zone 'Asia/Seoul','YYYY-MM') and name = '미나미';
-- 참고: 그 유저가 게임에서 다시 저장하면, 게임이 알고 있는 횟수(수입으로 인정되는 범위 안)가 더 크면 그 값으로 다시 올라갑니다.
