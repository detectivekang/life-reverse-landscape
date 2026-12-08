-- =====================================================================
-- 주간 검배틀 리그 (Supabase SQL Editor에서 실행. 여러 번 실행해도 안전)
-- 먼저 supabase_battle_guard.sql, sword_server.sql 이 실행되어 있어야 합니다.
--
-- 규칙
--  * 한 주 = 월요일 00:00 ~ 일요일 24:00 (한국시간)
--  * 그 주에 처음 리그 탭을 열면 자동 참가 → 검 최고 강화가 비슷한 사람끼리 최대 30명 한 팀(pod)
--  * 점수 = 참가한 뒤 그 주에 올린 검배틀 승점의 순증가분 (승 +5, 패 -5 → 서버가 인정한 값만 반영)
--  * 점수는 battle_guard(서버 장부)가 바뀔 때 트리거가 올려주므로, 앱이 점수를 보낼 수 없음(조작 불가)
--  * 지난주 결과는 한 번만 수령 (league_claim). 보상 지급은 앱의 기존 지급 경로를 씀
--  * 팀 인원이 5명 미만이면 순위 보상 없이 참가 보상만 (혼자 1등 독식 방지)
-- =====================================================================

create table if not exists public.league_pods (
  week   text not null,            -- 그 주 월요일 날짜 (예: 2026-12-07)
  pod    int  not null,
  center int  not null,            -- 팀을 만든 사람의 검 최고 강화 (비슷한 사람끼리 묶는 기준)
  size   int  not null default 0,
  primary key (week, pod)
);
create table if not exists public.league_members (
  week      text not null,
  user_id   text not null,
  pod       int  not null,
  score     int  not null default 0,
  joined_at timestamptz not null default now(),
  claimed   boolean not null default false,
  primary key (week, user_id)
);
create index if not exists league_members_pod_idx on public.league_members (week, pod);
alter table public.league_pods enable row level security;
alter table public.league_members enable row level security;
revoke all on public.league_pods from anon, authenticated;
revoke all on public.league_members from anon, authenticated;

-- 이번 주 / 지난주 월요일 (한국시간)
create or replace function public._lg_week(p_back int default 0) returns text
language sql stable as $$
  select to_char(date_trunc('week', now() at time zone 'Asia/Seoul') - (p_back * interval '7 days'), 'YYYY-MM-DD')
$$;

-- 승점 장부(battle_guard)가 바뀔 때마다 이번 주 참가자의 점수에 그 변화량을 더한다.
-- 이 트리거에서 어떤 에러가 나도 배틀 저장은 절대 막지 않는다.
create or replace function public.lg_battle_delta() returns trigger
language plpgsql security definer set search_path = public as $$
declare d int;
begin
  begin
    if tg_op = 'INSERT' then d := greatest(new.pts, 0);
    else d := greatest(new.pts, 0) - greatest(old.pts, 0);
    end if;
    if d <> 0 then
      update public.league_members set score = score + d
       where week = public._lg_week() and user_id = new.user_id::text;
    end if;
  exception when others then
    null;
  end;
  return null;
end $$;

drop trigger if exists trg_lg_battle_delta on public.battle_guard;
create trigger trg_lg_battle_delta
  after insert or update of pts on public.battle_guard
  for each row execute function public.lg_battle_delta();

-- 팀 안에서의 보상 등급: champ / silver / bronze / top10 / join / none
create or replace function public._lg_tier(p_rank int, p_size int, p_score int) returns text
language sql immutable as $$
  select case
    when p_size >= 5 and p_score > 0 and p_rank = 1 then 'champ'
    when p_size >= 5 and p_score > 0 and p_rank = 2 then 'silver'
    when p_size >= 5 and p_score > 0 and p_rank = 3 then 'bronze'
    when p_size >= 5 and p_score > 0 and p_rank <= 10 then 'top10'
    when p_score <> 0 then 'join'
    else 'none'
  end
$$;

-- 이번 주 리그 조회 (처음이면 자동 참가). 로그인한 본인 기준.
create or replace function public.league_get(p_blocklist text[] default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid text := auth.uid()::text;
  w text := public._lg_week();
  v_pod int; v_best int; v_inited boolean; cur text;
  m public.league_members%rowtype;
  p public.league_members%rowtype;
  my_rank int; sz int; ends_in int; prev_rank int; prev_size int;
  prev jsonb := null;
  members jsonb;
begin
  if uid is null then return jsonb_build_object('ok', false, 'err', 'login'); end if;
  ends_in := floor(extract(epoch from
      (date_trunc('week', now() at time zone 'Asia/Seoul') + interval '7 days') - (now() at time zone 'Asia/Seoul')))::int;

  select * into m from public.league_members where week = w and user_id = uid;
  if not found then
    -- 검 콘텐츠를 연 사람만 참가
    select s.inited,
           case when s.season <> public._sw_season() then 0 else coalesce(s.best, 0) end
      into v_inited, v_best
      from public.sword_state s where s.user_id::text = uid;
    if v_inited is distinct from true then
      return jsonb_build_object('ok', true, 'status', 'ineligible', 'week', w, 'ends_in', ends_in);
    end if;
    perform pg_advisory_xact_lock(hashtext('league:' || w));
    -- 검 최고 강화가 가장 가까운(±6 이내) 자리 있는 팀, 같은 거리면 사람이 더 찬 팀
    select pod into v_pod from public.league_pods
     where week = w and size < 30 and abs(center - v_best) <= 6
     order by abs(center - v_best), size desc, pod limit 1;
    if v_pod is null then
      select coalesce(max(pod), 0) + 1 into v_pod from public.league_pods where week = w;
      insert into public.league_pods(week, pod, center, size) values (w, v_pod, v_best, 0);
    end if;
    update public.league_pods set size = size + 1 where week = w and pod = v_pod;
    insert into public.league_members(week, user_id, pod) values (w, uid, v_pod)
      returning * into m;
  end if;

  -- 팀 순위표 (정렬: 점수 ↓, 먼저 참가한 사람 ↑, user_id)
  with ranked as (
    select lm.user_id, lm.score,
           row_number() over (order by lm.score desc, lm.joined_at asc, lm.user_id) as rk
      from public.league_members lm
     where lm.week = w and lm.pod = m.pod
       and not (lm.user_id = any(coalesce(p_blocklist, '{}')) and lm.user_id <> uid)
  )
  select (select rk from ranked where user_id = uid),
         (select count(*) from ranked),
         coalesce(jsonb_agg(jsonb_build_object(
             'rank', r.rk, 'user_id', r.user_id, 'score', r.score,
             'name', n.name, 'name_color', n.name_color, 'mansion_icon', n.mansion_icon) order by r.rk), '[]'::jsonb)
    into my_rank, sz, members
    from ranked r
    left join lateral (
      select e.name, e.name_color, e.mansion_icon from public.leaderboard_entries e
       where e.user_id::text = r.user_id and e.name is not null
       order by e.updated_at desc nulls last limit 1
    ) n on true;

  -- 지난주 결과 (아직 안 받았으면)
  select * into p from public.league_members
   where week = public._lg_week(1) and user_id = uid and not claimed;
  if found then
    select count(*) + 1 into prev_rank from public.league_members x
     where x.week = p.week and x.pod = p.pod
       and (x.score > p.score
            or (x.score = p.score and (x.joined_at < p.joined_at
                or (x.joined_at = p.joined_at and x.user_id < p.user_id))));
    select count(*) into prev_size from public.league_members x where x.week = p.week and x.pod = p.pod;
    prev := jsonb_build_object('week', p.week, 'rank', prev_rank, 'size', prev_size, 'score', p.score,
                               'tier', public._lg_tier(prev_rank, prev_size, p.score));
  end if;

  return jsonb_build_object('ok', true, 'status', 'ok', 'week', w, 'ends_in', ends_in,
      'pod', m.pod, 'size', sz, 'my_rank', my_rank, 'my_score', m.score, 'members', members,
      'prev', prev);
end $$;

-- 지난주 보상 수령 (한 번만). 보상 등급만 알려주고, 지급은 앱이 기존 경로로 한다.
create or replace function public.league_claim(p_week text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid text := auth.uid()::text;
  p public.league_members%rowtype;
  rk int; sz int; tier text;
begin
  if uid is null then return jsonb_build_object('ok', false, 'err', 'login'); end if;
  -- 지난주 것만 받을 수 있다 (이번 주 진행 중이거나 너무 오래된 것은 불가)
  if p_week is distinct from public._lg_week(1) then
    return jsonb_build_object('ok', false, 'err', 'not_claimable');
  end if;
  select * into p from public.league_members where week = p_week and user_id = uid for update;
  if not found then return jsonb_build_object('ok', false, 'err', 'no_entry'); end if;
  if p.claimed then return jsonb_build_object('ok', false, 'err', 'already'); end if;
  select count(*) + 1 into rk from public.league_members x
   where x.week = p.week and x.pod = p.pod
     and (x.score > p.score
          or (x.score = p.score and (x.joined_at < p.joined_at
              or (x.joined_at = p.joined_at and x.user_id < p.user_id))));
  select count(*) into sz from public.league_members x where x.week = p.week and x.pod = p.pod;
  tier := public._lg_tier(rk, sz, p.score);
  update public.league_members set claimed = true where week = p.week and user_id = uid;
  return jsonb_build_object('ok', true, 'week', p.week, 'rank', rk, 'size', sz, 'score', p.score, 'tier', tier);
end $$;

revoke all on function public.league_get(text[]) from public, anon;
grant execute on function public.league_get(text[]) to authenticated;
revoke all on function public.league_claim(text) from public, anon;
grant execute on function public.league_claim(text) to authenticated;
revoke all on function public._lg_week(int) from public, anon, authenticated;
revoke all on function public._lg_tier(int, int, int) from public, anon, authenticated;
revoke all on function public.lg_battle_delta() from public, anon, authenticated;
