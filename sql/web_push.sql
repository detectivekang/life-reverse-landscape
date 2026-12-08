-- =====================================================================
-- 웹 푸시 알림 (Supabase SQL Editor에서 실행. 여러 번 실행해도 안전)
-- 앱을 닫아도 오는 진짜 알림을 위한 테이블/함수입니다. 설정 방법은 PUSH_SETUP.md 참고.
--  * 구독 정보(기기 주소)는 로그인한 본인만 등록/해지할 수 있음
--  * 누구에게 보낼지 고르는 함수(push_targets)는 서버(service_role)만 호출 가능
--  * 한 사람에게 12시간 안에 두 번 보내지 않음
-- =====================================================================
create table if not exists public.push_subscriptions (
  endpoint     text primary key,
  user_id      text not null,
  p256dh       text not null,
  auth         text not null,
  created_at   timestamptz not null default now(),
  last_seen    timestamptz not null default now(),   -- 마지막으로 접속한 시각(접속할 때마다 갱신)
  last_sent_at timestamptz,
  fail_count   int not null default 0
);
create index if not exists push_subscriptions_user_idx on public.push_subscriptions (user_id);
alter table public.push_subscriptions enable row level security;
revoke all on public.push_subscriptions from anon, authenticated;

-- 내 기기 등록 / 접속 시각 갱신 (앱이 로그인할 때마다 부른다)
create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid text := auth.uid()::text;
begin
  if uid is null then return jsonb_build_object('ok', false, 'err', 'login'); end if;
  if p_endpoint is null or p_endpoint !~ '^https://' or length(p_endpoint) > 1000
     or p_p256dh is null or length(p_p256dh) > 200 or p_auth is null or length(p_auth) > 100 then
    return jsonb_build_object('ok', false, 'err', 'invalid');
  end if;
  -- 한 사람이 가진 기기는 최대 10개까지만
  if (select count(*) from public.push_subscriptions where user_id = uid and endpoint <> p_endpoint) >= 10 then
    delete from public.push_subscriptions where endpoint in (
      select endpoint from public.push_subscriptions where user_id = uid and endpoint <> p_endpoint
       order by last_seen asc limit 1);
  end if;
  insert into public.push_subscriptions(endpoint, user_id, p256dh, auth)
  values (p_endpoint, uid, p_p256dh, p_auth)
  on conflict (endpoint) do update
    set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth,
        last_seen = now(), fail_count = 0;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.push_unsubscribe(p_endpoint text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid()::text;
  return jsonb_build_object('ok', true);
end $$;

-- 보낼 대상 고르기 (서버 전용)
--  comeback : 20시간 넘게 접속하지 않았고(최대 10일), 최근 12시간 안에 알림을 안 받은 사람
--  league   : 지난주 리그에 참가해서 점수가 있고 아직 보상을 안 받은 사람 (weekly_league.sql 이 설치된 경우만)
create or replace function public.push_targets(p_kind text)
returns table(endpoint text, p256dh text, auth text, user_id text)
language plpgsql security definer set search_path = public as $$
begin
  if p_kind = 'comeback' then
    return query
      select s.endpoint, s.p256dh, s.auth, s.user_id from public.push_subscriptions s
       where s.fail_count < 5
         and s.last_seen < now() - interval '20 hours'
         and s.last_seen > now() - interval '10 days'
         and (s.last_sent_at is null or s.last_sent_at < now() - interval '12 hours')
       order by s.last_seen desc limit 5000;
  elsif p_kind = 'league' then
    if to_regclass('public.league_members') is null then return; end if;
    return query execute $q$
      select s.endpoint, s.p256dh, s.auth, s.user_id from public.push_subscriptions s
       where s.fail_count < 5
         and (s.last_sent_at is null or s.last_sent_at < now() - interval '12 hours')
         and exists (select 1 from public.league_members m
                      where m.user_id = s.user_id and m.week = public._lg_week(1)
                        and not m.claimed and m.score <> 0)
       limit 5000 $q$;
  end if;
end $$;

-- 보낸 결과 기록 (서버 전용)
create or replace function public.push_mark(p_sent text[], p_failed text[], p_gone text[])
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.push_subscriptions set last_sent_at = now(), fail_count = 0
   where endpoint = any(coalesce(p_sent, '{}'));
  update public.push_subscriptions set fail_count = fail_count + 1
   where endpoint = any(coalesce(p_failed, '{}'));
  delete from public.push_subscriptions where endpoint = any(coalesce(p_gone, '{}'));
end $$;

revoke all on function public.push_subscribe(text,text,text) from public, anon;
grant execute on function public.push_subscribe(text,text,text) to authenticated;
revoke all on function public.push_unsubscribe(text) from public, anon;
grant execute on function public.push_unsubscribe(text) to authenticated;
revoke all on function public.push_targets(text) from public, anon, authenticated;
revoke all on function public.push_mark(text[],text[],text[]) from public, anon, authenticated;
