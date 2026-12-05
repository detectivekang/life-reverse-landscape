-- 로또 실제 판매 현황 보기 (읽기 전용: 아무것도 바꾸지 않음) — Supabase SQL Editor 에서 실행
-- 구매 한도(100장)를 늘릴지 판단하는 데 필요한 숫자만 뽑는다.

-- 1) 최근 회차별: 총 판매 장수 / 구매자 수 / 한도(100장)까지 채운 사람 수 / 1인 평균·최대
with per as (
  select round_date, user_id, count(*) as c
  from public.lotto_tickets
  group by round_date, user_id
)
select round_date,
       count(*)                          as buyers,        -- 산 사람 수
       sum(c)                            as tickets,       -- 총 판매 장수
       count(*) filter (where c >= 100)  as at_cap,        -- 100장 꽉 채운 사람 수
       round(avg(c), 1)                  as avg_per_buyer, -- 산 사람 1인 평균
       max(c)                            as max_per_buyer
from per
group by round_date
order by round_date desc
limit 21;

-- 2) 최근 추첨 결과: 1등/2등 몇 장 나왔는지, 이월금(경 단위), 며칠째 이월인지
select round_date,
       sold,
       counts->>'1'                      as first_cnt,
       counts->>'2'                      as second_cnt,
       carry_days,
       round(carry_out / 1e16, 1)        as carry_out_gyeong,
       season_end
from public.lotto_rounds
order by round_date desc
limit 21;

-- 3) 한 줄 요약: 최근 14회차 평균 하루 판매량 -> 이 숫자로 1등 확률을 계산합니다
select round(avg(sold), 0)                                         as avg_tickets_per_day,
       round(100 * (1 - power(1 - 1.0/38760, avg(sold))), 2)       as first_prize_chance_per_day_pct,
       round(1 / nullif(1 - power(1 - 1.0/38760, avg(sold)), 0), 1) as avg_days_between_first_prize
from (select sold from public.lotto_rounds order by round_date desc limit 14) r;
