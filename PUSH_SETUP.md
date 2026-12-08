# 웹 푸시 알림 설정 가이드 (앱을 닫아도 오는 알림)

기존 알림은 서비스워커 안의 타이머라서 탭을 닫으면 몇 시간 뒤 알림이 사실상 울리지 않았습니다.
이 패키지는 **서버가 정해진 시각에 직접 보내는 진짜 푸시**입니다. 아래 순서대로 한 번만 설정하면 됩니다.
설정 전에는 앱이 기존처럼만 동작하고, 알림 동의 창도 뜨지 않습니다 (공개키가 비어 있으면 꺼진 상태).

## 보내는 알림 (하루 1회 이하, 12시간 안에 두 번 보내지 않음)
| 종류 | 대상 | 시각(한국) |
|---|---|---|
| comeback | 20시간 넘게 접속 안 한 사람 (최대 10일) | 매일 저녁 8시 |
| league | 지난주 리그 점수가 있고 보상을 안 받은 사람 | 월요일 오전 10시 |

## 1. 열쇠(VAPID 키) 만들기 — 내 컴퓨터에서
```
npx web-push generate-vapid-keys
```
**Public Key**(공개키)와 **Private Key**(비공개키)가 나옵니다. 비공개키는 절대 앱 코드에 넣지 마세요.

## 2. SQL 실행
Supabase SQL Editor에서 `web_push.sql` 실행 (`weekly_league.sql`을 먼저 실행해 두면 league 알림도 동작).

## 3. Edge Function 배포
`supabase/functions/send-push/index.ts` 를 프로젝트에 두고:
```
supabase secrets set VAPID_PUBLIC_KEY=<공개키> VAPID_PRIVATE_KEY=<비공개키> VAPID_SUBJECT=mailto:내이메일@example.com PUSH_CRON_SECRET=<아무도 모르는 긴 임의 문자열>
supabase functions deploy send-push --no-verify-jwt
```
(`--no-verify-jwt` 는 이 함수가 `PUSH_CRON_SECRET` 헤더로 직접 인증하기 때문입니다.)

## 4. 앱에 공개키 넣고 파일 올리기
- `index.html` 에서 `const PUSH_VAPID_PUBLIC_KEY = "";` 의 따옴표 안에 **공개키**를 붙여 넣기
- `index.html`, `sw.js` 를 업로드 (둘 다 새 버전)

## 5. 정해진 시각에 보내도록 예약 (pg_cron + pg_net)
Supabase 대시보드 → Database → Extensions 에서 `pg_cron`, `pg_net` 을 켠 뒤 SQL Editor에서 실행
(`<프로젝트ID>`, `<PUSH_CRON_SECRET 값>` 을 바꾸세요. 시각은 **UTC** 기준입니다):
```sql
-- 매일 저녁 8시(한국) = 11:00 UTC
select cron.schedule('push-comeback', '0 11 * * *', $$
  select net.http_post(
    url := 'https://<프로젝트ID>.supabase.co/functions/v1/send-push',
    headers := '{"Content-Type":"application/json","x-cron-secret":"<PUSH_CRON_SECRET 값>"}'::jsonb,
    body := '{"kind":"comeback"}'::jsonb) $$);

-- 월요일 오전 10시(한국) = 월요일 01:00 UTC
select cron.schedule('push-league', '0 1 * * 1', $$
  select net.http_post(
    url := 'https://<프로젝트ID>.supabase.co/functions/v1/send-push',
    headers := '{"Content-Type":"application/json","x-cron-secret":"<PUSH_CRON_SECRET 값>"}'::jsonb,
    body := '{"kind":"league"}'::jsonb) $$);
```
끄고 싶으면: `select cron.unschedule('push-comeback');`

## 6. 내 폰으로 시험하기
1. 게임에서 일일 미션을 하나 받으면 뜨는 "알림 받기" 를 누릅니다 (또는 설정의 알림 켜기).
2. SQL Editor에서 내 기기가 등록됐는지 확인하고, 접속 시각을 과거로 돌립니다:
   ```sql
   select user_id, last_seen from push_subscriptions order by created_at desc limit 3;
   update push_subscriptions set last_seen = now() - interval '25 hours', last_sent_at = null
    where user_id = '<내 user_id>';
   ```
3. 터미널에서 직접 호출:
   ```
   curl -X POST https://<프로젝트ID>.supabase.co/functions/v1/send-push \
     -H "x-cron-secret: <PUSH_CRON_SECRET 값>" -H "Content-Type: application/json" -d '{"kind":"comeback"}'
   ```
   `{"ok":true,"targets":1,"sent":1,...}` 이 나오고 알림이 오면 성공입니다. (앱은 닫아 두고 시험하세요.)

## 알아둘 것
- **아이폰**은 사파리에서 "홈 화면에 추가"로 설치한 앱에서만 웹 푸시가 동작합니다 (iOS 16.4 이상). 설치하지 않은 사파리에서는 동의 창이 뜨지 않습니다.
- 알림을 해지했거나 만료된 기기는 보낼 때 자동으로 목록에서 지워집니다.
- 문구는 `send-push/index.ts` 맨 위 `COMEBACK` / `LEAGUE` 목록에서 바꿀 수 있고, 날짜마다 돌아가며 나갑니다.
- 이 패키지는 실제 폰·실제 Supabase에서 아직 시험하지 못했습니다. 6번 시험을 꼭 한 번 해보세요.
