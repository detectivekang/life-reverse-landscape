-- 랭킹 "내 주변 순위" (내 위아래 몇 명)를 돌려주는 새 함수 2개
-- Supabase SQL Editor에서 한 번 실행하세요. (여러 번 실행해도 안전)
-- 기존 leaderboard_view / sword_rank_view 는 전혀 건드리지 않습니다.
-- 정렬 규칙은 두 함수와 똑같이 맞췄습니다 (그래서 "내 순위"와 어긋나지 않음).
--   leaderboard_view : sv 내림차순, user_id 오름차순
--   sword_rank_view  : val 내림차순, updated_at 오름차순, user_id

-- 1) 일반 보드(주간/월간/소각/공허/검배틀)용
create or replace function public.leaderboard_around(
  p_board text,
  p_mode text default 'amount',
  p_since bigint default null,
  p_limit double precision default null,
  p_blocklist text[] default '{}',
  p_max_sword integer default 41,
  p_positive boolean default false,
  p_me text default null,
  p_range integer default 3
) returns jsonb
language plpgsql
stable
as $$
declare r int := least(greatest(coalesce(p_range, 3), 0), 10);
begin
  return (
    with base as (
      select
        e.*,
        public.lr_to_num(e.amount::text) as av,
        case when p_mode = 'sword'
             then coalesce(e.sword_level, -1)::double precision
             else public.lr_to_num(e.amount::text)
        end as sv
      from public.leaderboard_entries e
      where e.board_key = p_board
        and e.user_id::text <> all (coalesce(p_blocklist, '{}'::text[]))
    ),
    elig as (
      select * from base
      where (p_limit is null or (av >= 0 and av <= p_limit))
        and (sword_level is null or (sword_level >= -1 and sword_level <= p_max_sword))
        and (not p_positive or av > 0)
        and (
          p_mode <> 'sword'
          or (
            sword_level is not null
            and sword_level >= 0
            and case
                  when jsonb_typeof(to_jsonb(updated_at)) = 'number'
                  then (to_jsonb(updated_at) #>> '{}')::numeric >= p_since
                  else false
                end
          )
        )
    ),
    ranked as (
      select elig.*, row_number() over (order by sv desc, user_id::text asc) as rk
      from elig
    ),
    me as (
      select rk from ranked where user_id::text = p_me limit 1
    )
    select jsonb_build_object(
      'ok', true,
      'rank', (select rk from me),
      'rows', coalesce(
                (select jsonb_agg(
                          ((to_jsonb(x) - 'sv' - 'av' - 'rk') || jsonb_build_object('rank', x.rk))
                          order by x.rk)
                   from ranked x cross join me
                  where x.rk between me.rk - r and me.rk + r),
                '[]'::jsonb)
    )
  );
end;
$$;

-- 2) 검(월간 최고 / 현재 검)용 - 서버가 인정한 sword_state 기준
create or replace function public.sword_rank_around(
  p_kind text,
  p_me text default null,
  p_blocklist text[] default '{}',
  p_range integer default 3
) returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  cur text := public._sw_season();
  r int := least(greatest(coalesce(p_range, 3), 0), 10);
  res jsonb;
begin
  with base as (
    select s.user_id::text as user_id,
           case when s.season <> cur then (case when p_kind = 'current' then -1 else 0 end)
                when p_kind = 'current' then (case when s.own then public._sw_power(s.lv, s.aw) else -1 end)
                else s.best end as val,
           s.updated_at
      from public.sword_state s
     where s.inited and not (s.user_id::text = any(coalesce(p_blocklist, '{}')))
  ), named as (
    select b.*, n.name, n.name_color, n.mansion_icon
      from base b
      join lateral (
        select e.name, e.name_color, e.mansion_icon
          from public.leaderboard_entries e
         where e.user_id::text = b.user_id and e.name is not null
         order by e.updated_at desc nulls last limit 1
      ) n on true
     where p_kind <> 'current' or b.val >= 0
  ), ranked as (
    select named.*, row_number() over (order by val desc, updated_at asc, user_id) as rk from named
  ), me as (
    select rk from ranked where user_id = p_me
  )
  select jsonb_build_object(
           'ok', true,
           'rank', (select rk from me),
           'rows', coalesce((select jsonb_agg(jsonb_build_object(
                      'rank', t.rk, 'user_id', t.user_id, 'name', t.name, 'name_color', t.name_color,
                      'mansion_icon', t.mansion_icon, 'amount', t.val, 'sword_level', t.val,
                      'updated_at', (extract(epoch from t.updated_at) * 1000)::bigint) order by t.rk)
                    from ranked t cross join me where t.rk between me.rk - r and me.rk + r), '[]'::jsonb))
    into res;
  return res;
end;
$$;

revoke all on function public.leaderboard_around(text,text,bigint,double precision,text[],integer,boolean,text,integer) from public, anon;
grant execute on function public.leaderboard_around(text,text,bigint,double precision,text[],integer,boolean,text,integer) to authenticated;
revoke all on function public.sword_rank_around(text,text,text[],integer) from public, anon;
grant execute on function public.sword_rank_around(text,text,text[],integer) to authenticated;

-- 확인용 (본인 user_id를 넣어서): select public.leaderboard_around('leaderboard_void_monthly_2026_12', 'amount', null, null, '{}', 41, true, '내-user-id', 3);
