-- 롤백용: rank_tiebreak.sql 실행 후 랭킹에 문제가 생기면 이 파일을 실행해 leaderboard_view 를 예전 정의로 되돌립니다.
-- (동점을 user_id 순으로만 정렬하던 원래 버전)
CREATE OR REPLACE FUNCTION public.leaderboard_view(p_board text, p_mode text DEFAULT 'amount'::text, p_n integer DEFAULT 20, p_since bigint DEFAULT NULL::bigint, p_limit double precision DEFAULT NULL::double precision, p_blocklist text[] DEFAULT '{}'::text[], p_max_sword integer DEFAULT 41, p_positive boolean DEFAULT false, p_me text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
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
    me as (
      select sv from elig where user_id::text = p_me limit 1
    ),
    topn as (
      select * from elig
      order by sv desc, user_id::text asc
      limit least(greatest(coalesce(p_n, 20), 0), 100)
    )
    select jsonb_build_object(
      'ok', true,
      'total', (select count(*) from elig),
      'rank', case
                when exists (select 1 from me) then
                  (select 1 + count(*) from elig cross join me
                    where elig.sv > me.sv
                       or (elig.sv = me.sv and elig.user_id::text < p_me))
                else null
              end,
      'top', coalesce(
               (select jsonb_agg(to_jsonb(topn) - 'sv' - 'av'
                                 order by topn.sv desc, topn.user_id::text)
                  from topn),
               '[]'::jsonb)
    )
  );
end;
$function$;
