-- 로또 1인 회차당 구매 한도 200장 -> 300장
-- 적용: Supabase SQL Editor 에 통째로 붙여 넣고 Run. 여러 번 실행해도 안전.
--
-- 서버에 실제로 걸려 있는 함수를 읽어서 "한도 숫자"만 바꿔 다시 등록한다(함수 나머지 로직은 그대로).
--  1) lotto_buy        : 구매 검사의 c_max (회차당 최대 장수)
--  2) lotto_get_state  : 화면에 내려주는 cfg.max (게임 화면은 이 값을 읽어서 표시/제한한다)
-- 두 함수에서 해당 줄을 정확히 1곳씩 찾지 못하면, 아무것도 바꾸지 않고 오류로 멈춘다(함수가 이미 달라졌을 때 안전장치).
do $$
declare
  c_new constant int := 300;      -- <- 한도를 바꾸고 싶으면 이 숫자만 고치세요
  d_buy text; d_state text; n1 int; n2 int;
begin
  select pg_get_functiondef('public.lotto_buy(jsonb,text)'::regprocedure) into d_buy;
  select pg_get_functiondef('public.lotto_get_state(integer)'::regprocedure) into d_state;

  select count(*) into n1 from regexp_matches(d_buy,   'c_max constant int := \d+;', 'g');
  select count(*) into n2 from regexp_matches(d_state, '''max'', \d+\)', 'g');
  if n1 <> 1 or n2 <> 1 then
    raise exception '한도 줄을 정확히 1곳씩 찾지 못했습니다 (lotto_buy: %곳, lotto_get_state: %곳). 아무것도 바꾸지 않았습니다.', n1, n2;
  end if;

  d_buy   := regexp_replace(d_buy,   'c_max constant int := \d+;', 'c_max constant int := ' || c_new || ';');
  d_state := regexp_replace(d_state, '''max'', \d+\)', '''max'', ' || c_new || ')');
  execute d_buy;
  execute d_state;
  raise notice '로또 구매 한도를 %장으로 바꿨습니다.', c_new;
end $$;

-- 확인: 둘 다 300 이어야 합니다
select (select substring(pg_get_functiondef('public.lotto_buy(jsonb,text)'::regprocedure) from 'c_max constant int := (\d+);')) as buy_limit,
       (select substring(pg_get_functiondef('public.lotto_get_state(integer)'::regprocedure) from '''max'', (\d+)\)'))       as state_max;
