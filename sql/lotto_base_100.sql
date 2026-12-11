-- 로또 1등 기본 보장금 50경 -> 100경
-- 적용: Supabase SQL Editor 에 통째로 붙여 넣고 Run. 여러 번 실행해도 안전.
--
-- 1등 상금 = 기본 보장금 + 그날 판매금 + 이월금 이고, 1등이 안 나오면 기본금 포함 전부 다음 날로 이월된다.
-- 그래서 기본 보장금을 올리면 "1등이 안 나온 하루마다 쌓이는 금액" 이 그만큼 커진다.
--
-- 서버에 실제로 걸려 있는 함수를 읽어서 "기본 보장금 숫자"만 바꿔 다시 등록한다(나머지 로직은 그대로).
--  1) lotto_draw       : 추첨/정산에 쓰는 c_base
--  2) lotto_get_state  : 화면에 내려주는 cfg.base1 (게임 화면의 "다음 잭팟" 표시가 이 값을 쓴다)
-- 두 함수에서 해당 줄을 정확히 1곳씩 찾지 못하면, 아무것도 바꾸지 않고 오류로 멈춘다(함수가 이미 달라졌을 때 안전장치).
-- ※ 이미 끝난 회차의 상금은 바뀌지 않고, 이 SQL 실행 이후 추첨되는 회차부터 100경이 적용된다.
do $$
declare
  c_new constant text := '1000000000000000000';   -- 100경 (다른 금액으로 바꾸려면 이 숫자만 고치세요)
  d_draw text; d_state text; n1 int; n2 int;
begin
  select pg_get_functiondef('public.lotto_draw(date,integer[])'::regprocedure) into d_draw;
  select pg_get_functiondef('public.lotto_get_state(integer)'::regprocedure)   into d_state;

  select count(*) into n1 from regexp_matches(d_draw,  'c_base\s+constant numeric := \d+;', 'g');
  select count(*) into n2 from regexp_matches(d_state, '''base1'', ''\d+''', 'g');
  if n1 <> 1 or n2 <> 1 then
    raise exception '기본 보장금 줄을 정확히 1곳씩 찾지 못했습니다 (lotto_draw: %곳, lotto_get_state: %곳). 아무것도 바꾸지 않았습니다.', n1, n2;
  end if;

  d_draw  := regexp_replace(d_draw,  'c_base(\s+)constant numeric := \d+;', 'c_base\1constant numeric := ' || c_new || ';');
  d_state := regexp_replace(d_state, '''base1'', ''\d+''', '''base1'', ''' || c_new || '''');
  execute d_draw;
  execute d_state;
  raise notice '로또 1등 기본 보장금을 %원으로 바꿨습니다.', c_new;
end $$;

-- 확인: 둘 다 1000000000000000000 (100경) 이어야 합니다
select (select substring(pg_get_functiondef('public.lotto_draw(date,integer[])'::regprocedure) from 'c_base\s+constant numeric := (\d+);')) as draw_base,
       (select substring(pg_get_functiondef('public.lotto_get_state(integer)'::regprocedure) from '''base1'', ''(\d+)'''))                     as state_base1;
