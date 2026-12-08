-- 공허 랭킹 동점 처리: 같은 점수면 "먼저 도달한 사람"이 위 (reached_at 오름차순)
-- Supabase SQL Editor에서 한 번 실행하세요. (여러 번 실행해도 안전)
--
-- ✅ 안전장치
--  * reached_at 컬럼이 없으면 먼저 만들어 둡니다 (void_reached_at.sql 을 아직 안 돌렸어도 에러 안 남).
--  * reached_at 이 비어 있는 보드(주간/월간/소각/검배틀 등)는 예전과 똑같이 user_id 순으로 정렬됩니다.
--  * 공허 월간 보드는 void_reached_at.sql 의 트리거가 값을 채웁니다. 그걸 안 돌렸다면 동점은 예전처럼 user_id 순입니다.
--
-- 바뀌는 것: leaderboard_view(순위/상위 목록), leaderboard_around(내 주변)의 동점 정렬 규칙
--   sv 내림차순 → reached_at 오름차순(없으면 맨 뒤) → user_id 오름차순

alter table public.leaderboard_entries
  add column if not exists reached_at bigint;

create or replace function public.leaderboard_view(
  p_board text,
  p_mode text default 'amount',
  p_n integer default 20,
  p_since bigint default null,
  p_limit double precision default null,
  p_blocklist text[] default '{}',
  p_max_sword integer default 41,
  p_positive boolean default false,
  p_me text default null
) returns jsonb
language plpgsql
stable
as $$
begin
  return (
    with base as (
      select
        e.*,
        public.lr_to_num(e.amount::text) as av,
        case when p_mode = 'sword'
             then coalesce(e.sword_level, -1)::double precision
             else public.lr_to_num(e.amount::text)
        end as sv,
        coalesce(e.reached_at, 9223372036854775807) as tk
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
    me as (
      select sv, tk from elig where user_id::text = p_me limit 1
    ),
    topn as (
      select * from elig
      order by sv desc, tk asc, user_id::text asc
      limit least(greatest(coalesce(p_n, 20), 0), 100)
    )
    select jsonb_build_object(
      'ok', true,
      'total', (select count(*) from elig),
      'rank', case
                when exists (select 1 from me) then
                  (select 1 + count(*) from elig cross join me
                    where elig.sv > me.sv
                       or (elig.sv = me.sv and elig.tk < me.tk)
                       or (elig.sv = me.sv and elig.tk = me.tk and elig.user_id::text < p_me))
                else null
              end,
      'top', coalesce(
               (select jsonb_agg(to_jsonb(topn) - 'sv' - 'av' - 'tk'
                                 order by topn.sv desc, topn.tk asc, topn.user_id::text)
                  from topn),
               '[]'::jsonb)
    )
  );
end;
$$;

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
        end as sv,
        coalesce(e.reached_at, 9223372036854775807) as tk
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
      select elig.*, row_number() over (order by sv desc, tk asc, user_id::text asc) as rk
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
                          ((to_jsonb(x) - 'sv' - 'av' - 'tk' - 'rk') || jsonb_build_object('rank', x.rk))
                          order by x.rk)
                   from ranked x cross join me
                  where x.rk between me.rk - r and me.rk + r),
                '[]'::jsonb)
    )
  );
end;
$$;
