-- 환생왕 기록이 비어 있을 때: (A) 왜 비는지 진단 + (B) 이미 서버에 올라온 저장으로 바로 채우기
-- 둘 다 Supabase SQL Editor 에서 실행. (A)는 읽기 전용, (B)는 rebirth_scores 에만 쓴다.

-- ===== (A) 진단: 이번 달 환생 정보가 들어 있는 저장 행과, 트리거가 계산했을 값 =====
select s.user_id,
       s.server_saved_at,
       s.data->>'missionMonth'                          as mission_month,      -- 이번 달(예: 2026-11)이어야 함
       to_char(now() at time zone 'Asia/Seoul','YYYY-MM') as server_month,
       s.data->>'missionRebirths'                       as claimed,            -- 게임이 보낸 환생 횟수
       public.bignum(s.data->>'totalEarned')            as season_total,       -- 시즌 누적 수입
       floor((sqrt(1 + 8 * (public.bignum(s.data->>'totalEarned') / 1e16)) - 1) / 2) as allowed_by_income,  -- 수입으로 인정되는 최대 횟수
       s.data->>'seasonRebirths'                        as season_rebirths,
       s.data->>'rebirthCount'                          as lifetime_rebirths
from public.saves s
where s.data ? 'missionRebirths'
order by s.server_saved_at desc
limit 10;
-- 해석: 결과가 0행 -> 서버에 환생 정보가 담긴 저장이 한 번도 안 올라온 것(게임이 서버에 못 올리는 중).
--       mission_month 가 server_month 와 다르면 -> 월 불일치로 기록 제외.
--       claimed 가 0 이거나 allowed_by_income 이 0 -> 횟수 0 또는 시즌 누적 수입 1경 미만이라 인정 안 됨.

-- ===== (B) 채우기: 위 조건을 통과하는 저장 행을 한 번에 rebirth_scores 에 기록 (여러 번 실행해도 안전) =====
insert into public.rebirth_scores (season, user_id, name, cnt, season_total, updated_at)
select sk, x.user_id, coalesce(x.nm, 'Player'), x.c, x.tot, x.saved
from (
  select to_char(now() at time zone 'Asia/Seoul','YYYY-MM') as sk,
         s.user_id,
         s.server_saved_at as saved,
         public.bignum(s.data->>'totalEarned') as tot,
         least((s.data->>'missionRebirths')::numeric,
               floor((sqrt(1 + 8 * (public.bignum(s.data->>'totalEarned') / 1e16)) - 1) / 2),
               1000)::int as c,
         (select e.name from public.leaderboard_entries e
           where e.user_id = s.user_id and e.name is not null
           order by e.updated_at desc nulls last limit 1) as nm,
         s.data->>'missionMonth' as mm
  from public.saves s
  where (s.data->>'missionRebirths') ~ '^[0-9]{1,4}$'
) x
where x.mm = x.sk and x.c > 0
on conflict (season, user_id) do update set
  name         = coalesce(excluded.name, rebirth_scores.name),
  updated_at   = case when excluded.cnt > rebirth_scores.cnt then excluded.updated_at else rebirth_scores.updated_at end,
  cnt          = greatest(rebirth_scores.cnt, excluded.cnt),
  season_total = greatest(rebirth_scores.season_total, excluded.season_total);

select season, name, cnt, season_total from public.rebirth_scores order by cnt desc, season_total desc limit 20;
