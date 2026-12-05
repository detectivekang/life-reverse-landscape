-- 환생왕 랭킹에 기록이 안 보일 때 원인을 찾는 점검 쿼리 (읽기 전용: 아무것도 바꾸지 않음)
-- Supabase SQL Editor 에 붙여 넣고 Run. 결과를 보고 아래 해석표를 보세요.

-- 1) 내가 마지막으로 서버에 저장한 상태 (최근 5명; 내 계정이 맨 위에 있어야 정상)
select user_id,
       server_saved_at,
       data->>'rebirthCount'    as rebirth_lifetime,
       data->>'missionMonth'    as mission_month,
       data->>'missionRebirths' as mission_rebirths,
       data->>'seasonRebirths'  as season_rebirths,
       data->>'totalEarned'     as total_earned,
       data->>'lifeEarned'      as life_earned,
       data->>'rebirthFixed'    as fixed
from public.saves order by server_saved_at desc limit 5;

-- 2) 환생왕 기록 테이블
select * from public.rebirth_scores order by updated_at desc limit 10;

-- 3) 트리거가 걸려 있는지
select tgname from pg_trigger where tgrelid = 'public.saves'::regclass and not tgisinternal;

-- 해석
--  * 1번의 server_saved_at 이 환생한 시각보다 한참 전이다 -> 서버 저장 자체가 안 올라간 것. 게임의 '서버에 올리기' 버튼을 눌러
--    나오는 오류 메시지를 보세요 (saves 검증 트리거가 거부했거나, 다른 기기 충돌/로그인 문제).
--  * 1번에 mission_rebirths 가 1 이상, mission_month 가 이번 달인데 2번이 비어 있다 -> 트리거가 기록을 못 남긴 것.
--    3번에 rebirth_scores_sync_trg 가 없으면 rebirth_king.sql 을 다시 실행하세요.
--  * 1번에 mission_rebirths 가 비어 있거나 0 -> 최신 index.html 이 아직 배포되지 않았거나 브라우저 캐시가 남은 것.
