-- 네온 호드 오늘의 상점: 이번 시즌 환생 횟수에 따라 하루 구매 한도 증가 (시즌이 바뀌면 자동 초기화)
--   환생 10회 이상: 차원 조각·되돌리기·강화 주문서 한도 x2,  검 배틀 한도 x1.5
--   환생 20회 이상: 차원 조각·되돌리기·강화 주문서 한도 x4,  검 배틀 한도 x2
-- 환생 횟수는 클라이언트가 보낸 값이 아니라, 서버가 검증해서 쌓아 둔 rebirth_scores(환생왕 랭킹)의 이번 시즌 값을 쓴다.
-- 전제: rebirth_king.sql, nh_shop.sql(또는 nh_shop_x8.sql) 이 이미 적용되어 있어야 한다.
-- 적용: Supabase SQL Editor 에 통째로 붙여 넣고 Run. 여러 번 실행해도 안전.
--
-- 서버에 걸려 있는 nh_buy / nh_wallet_info 를 읽어서 "한 줄씩만" 끼워 넣고 다시 등록한다(나머지 로직·가격은 그대로).
--   nh_buy          : 상품표(case ... end case;) 바로 뒤에  lim := floor(lim * 배수);  추가
--   nh_wallet_info  : 응답에 'limmult'(상품별 배수, 환생 횟수) 추가 -> 네온 호드 화면이 이 값으로 "오늘 N/한도" 를 표시
-- 해당 위치를 정확히 1곳씩 찾지 못하면 아무것도 바꾸지 않고 멈춘다.

-- 1) 내 이번 시즌 환생 횟수 (서버 검증값)
create or replace function public.nh_my_rebirths()
returns int language sql stable security definer set search_path = public as $$
  select coalesce((select r.cnt from public.rebirth_scores r
                    where r.season = to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM')
                      and r.user_id = auth.uid()), 0)
$$;

-- 2) 상품별 한도 배수  (검 배틀 'bt' 는 1.5 / 2.0, 나머지는 2 / 4)
create or replace function public.nh_shop_mult(p_item text)
returns numeric language sql stable security definer set search_path = public as $$
  select case when p_item = 'bt'
              then case when r >= 20 then 2.0 when r >= 10 then 1.5 else 1.0 end
              else case when r >= 20 then 4.0 when r >= 10 then 2.0 else 1.0 end
         end
  from (select public.nh_my_rebirths() as r) x
$$;

-- 3) 화면 표시용 배수 모음
create or replace function public.nh_shop_mults()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('shard', public.nh_shop_mult('shard'), 'undo', public.nh_shop_mult('undo'),
                            's15', public.nh_shop_mult('s15'), 's2', public.nh_shop_mult('s2'),
                            's25', public.nh_shop_mult('s25'), 'bt', public.nh_shop_mult('bt'),
                            'reb', public.nh_my_rebirths())
$$;
revoke all on function public.nh_my_rebirths(), public.nh_shop_mult(text), public.nh_shop_mults() from public, anon;
grant execute on function public.nh_my_rebirths(), public.nh_shop_mult(text), public.nh_shop_mults() to authenticated;

-- 4) 서버에 걸린 nh_buy / nh_wallet_info 에 한 줄씩 끼워 넣기
do $$
declare
  d_buy text; d_info text; n1 int; n2 int; already boolean;
begin
  select pg_get_functiondef('public.nh_buy(text)'::regprocedure) into d_buy;
  select pg_get_functiondef('public.nh_wallet_info()'::regprocedure) into d_info;
  already := position('nh_shop_mult' in d_buy) > 0 and position('nh_shop_mults' in d_info) > 0;
  if already then
    raise notice '이미 적용되어 있습니다(변경 없음).';
    return;
  end if;

  select count(*) into n1 from regexp_matches(d_buy,  'end case;', 'g');
  select count(*) into n2 from regexp_matches(d_info, '''shop'', sh\)', 'g');
  if n1 <> 1 or n2 <> 1 or position('nh_shop_mult' in d_buy) > 0 or position('nh_shop_mults' in d_info) > 0 then
    raise exception '끼워 넣을 위치를 정확히 찾지 못했습니다 (nh_buy: %곳, nh_wallet_info: %곳). 아무것도 바꾸지 않았습니다.', n1, n2;
  end if;

  d_buy  := replace(d_buy,  'end case;', E'end case;\n  lim := floor(lim * public.nh_shop_mult(p_item))::int;  -- 환생 횟수에 따른 하루 한도 배수');
  d_info := replace(d_info, '''shop'', sh)', '''shop'', sh, ''limmult'', public.nh_shop_mults())');
  execute d_buy;
  execute d_info;
  raise notice '네온 호드 상점 한도에 환생 횟수 보너스를 적용했습니다.';
end $$;

-- 확인: 둘 다 true 여야 합니다
select position('nh_shop_mult(p_item)' in pg_get_functiondef('public.nh_buy(text)'::regprocedure)) > 0         as buy_patched,
       position('nh_shop_mults()' in pg_get_functiondef('public.nh_wallet_info()'::regprocedure)) > 0           as info_patched;
