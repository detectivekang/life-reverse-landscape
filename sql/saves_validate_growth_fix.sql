-- 환생 저장이 서버에서 거부되는 문제 수정 (saves_validate_growth)
--   "환생 저장 값이 허용 범위를 벗어났습니다" / "저장 값 증가폭이 비정상적으로 큽니다"
-- 적용: Supabase SQL Editor 에 통째로 붙여 넣고 Run. (트리거는 그대로 두고 함수만 교체. 여러 번 실행해도 안전)
--
-- 바뀐 점은 3가지(아래 [수정 1~3]). 나머지는 기존 함수와 똑같다.
--  [수정 1] 환생 횟수가 +1 뿐 아니라 +1~+50 이면 환생으로 인정
--           (한 번 저장이 실패해 횟수 차이가 2 이상이 되면, 이후 모든 저장이 영영 거부되던 문제)
--  [수정 2] 환생 저장의 totalEarned 상한을 '0 근처(buf)' 에서 '일반 저장과 같은 증가 한도'로 변경
--           (게임이 이제 환생해도 줄지 않는 "시즌 누적 수입"을 totalEarned 로 저장하기 때문)
--  [수정 3] 환생 저장의 보유금 상한을 buf 에서 '일반 저장과 같은 기준(수입+카지노+buf)'으로 변경
--           (환생 후 1경 넘게 번 다음에 올라가는 저장이 걸리지 않도록)
-- 부정 방지는 그대로 유지: 수입/포인트/보유금/카지노 값을 부풀리면 여전히 거부된다.

CREATE OR REPLACE FUNCTION public.saves_validate_growth()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
declare
  elapsed_sec numeric;
  is_rebirth boolean;
  is_version_reset boolean;
  -- 클라이언트에 재화 수급 소프트캡(SOFT_CAP_START=1e20)이 추가되면서, 정상적인 값은
  -- 이제 그 근처에서 사실상 정체된다. 예전엔 여기 버퍼가 5e41/초라 사실상 무제한 통과였는데,
  -- 그럴 필요가 없어져서 훨씬 타이트하게 낮췄다(그래도 정상 플레이엔 절대 안 걸리게 여유는 둠).
  -- 실제 운영하면서 오탐(정상 플레이가 막히는 경우)이 보이면 이 세 숫자만 올리면 된다.
  buf numeric := 1e16; -- 오프라인 보정 등 자잘한 오차용 여유값
  max_income_per_sec numeric := 1e18;
  max_casino_gain_per_sec numeric := 1e18;
  old_total numeric; new_total numeric;
  new_money numeric;
  old_casino numeric; new_casino numeric;
  old_prestige numeric; new_prestige numeric;
  old_version numeric; new_version numeric;
  old_rc numeric; new_rc numeric;
begin
  -- 클라이언트가 보낸 시간은 신뢰하지 않고, 서버가 항상 지금 시각으로 강제한다.
  elapsed_sec := extract(epoch from (now() - old.server_saved_at));
  new.server_saved_at := now();

  old_total   := public.bignum(old.data->>'totalEarned');
  new_total   := public.bignum(new.data->>'totalEarned');
  new_money   := public.bignum(new.data->>'money');
  old_casino  := public.bignum(old.data->>'casinoTotalWinnings');
  new_casino  := public.bignum(new.data->>'casinoTotalWinnings');
  old_prestige := coalesce((old.data->>'prestigePoints')::numeric, 0);
  new_prestige := coalesce((new.data->>'prestigePoints')::numeric, 0);
  old_version := coalesce((old.data->>'gameVersion')::numeric, 0);
  new_version := coalesce((new.data->>'gameVersion')::numeric, 0);
  old_rc := coalesce((old.data->>'rebirthCount')::numeric, 0);
  new_rc := coalesce((new.data->>'rebirthCount')::numeric, 0);

  -- [수정 1] 환생 +1 ~ +50 을 환생으로 인정
  is_rebirth := (new_rc >= old_rc + 1 and new_rc <= old_rc + 50);
  is_version_reset := (new.data ? 'gameVersion') and (new_version > old_version);

  if is_version_reset then
    -- 밸런스를 크게 갈아엎을 때 GAME_VERSION을 올려서 기존 세이브를 강제 초기화시키는
    -- 경우. 새 계정을 만드는 것과 사실상 동일한 상태이므로 전부 0 근처로 리셋 허용.
    if not (new_total <= buf and new_money <= buf and new_prestige <= buf and new_casino <= buf) then
      raise exception '버전 리셋 저장 값이 허용 범위를 벗어났습니다';
    end if;
  elsif is_rebirth then
    -- 환생(프레스티지)은 money 가 0으로 리셋되는 게 정상 동작. totalEarned 는 시즌 누적 수입이라 줄지 않을 수 있다.
    if not (
      -- [수정 2] 수입 상한: 일반 저장과 같은 증가 한도 (월 시즌 정산처럼 0 으로 리셋돼도 통과)
      new_total <= old_total + elapsed_sec * max_income_per_sec + buf
      -- [수정 3] 보유금 상한: 일반 저장과 같은 기준
      and new_money <= new_total + new_casino + buf
      and new_prestige >= old_prestige and new_prestige <= old_prestige + 1000000
      and new_casino >= old_casino
      and (new_casino - old_casino) <= elapsed_sec * max_casino_gain_per_sec + buf
    ) then
      raise exception '환생 저장 값이 허용 범위를 벗어났습니다';
    end if;
  else
    if not (
      new_total >= old_total
      and (new_total - old_total) <= elapsed_sec * max_income_per_sec + buf
      -- money는 카지노에서 딴 돈만큼 totalEarned보다 더 많을 수 있다.
      and new_money <= new_total + new_casino + buf
      -- 프레스티지 포인트: 주간 랭킹 보상(최대 10P) + 카지노 상점 교환(회당 1P) 몰아사기 커버.
      and new_prestige >= old_prestige and new_prestige <= old_prestige + 100
      and new_casino >= old_casino
      and (new_casino - old_casino) <= elapsed_sec * max_casino_gain_per_sec + buf
    ) then
      raise exception '저장 값 증가폭이 비정상적으로 큽니다';
    end if;
  end if;

  return new;
end;
$function$;
