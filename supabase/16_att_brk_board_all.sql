-- 16. 태블릿 휴게 상태: 근무표에 없는 사람도 + 오늘 서는 조(zone) (2026-12-18)
-- 15 의 att_brk_board 는 오늘 근무표(my_plan)에 시간이 있는 사람만 돌려줘서,
-- 근무표에 없이 출근한 사람이 휴게를 누르면 기록은 남는데 태블릿에 "휴게 중"이 안 보였어요.
-- 이제 오늘 휴게 기록이 있는 사람도 넣고, 각자 오늘 조(zone)를 같이 돌려줘요(빈자리 경고용).
-- Supabase → SQL Editor 에서 실행. 테이블 · 다른 함수는 그대로예요.

create or replace function public.att_brk_board(token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t date := my_today();
begin
  if not att_kiosk_ok(token) then return jsonb_build_object('error', 'kiosk'); end if;
  return jsonb_build_object('ok', true, 'people', coalesce((
    select jsonb_object_agg(x.pid, jsonb_build_object('brk', x.brk, 'zone', x.zone, 'open', x.open_at, 'back', x.back_at))
    from (
      select ids.pid,
        (select my_merge(p.d, p.pid, p.info)->>'brk' from my_plan p where p.d = t and p.pid = ids.pid and coalesce(p.info->>'time', '') <> '') brk,
        (select p.info->>'zone' from my_plan p where p.d = t and p.pid = ids.pid and coalesce(p.info->>'time', '') <> '') zone,
        case when lst.kind = 'start' then lst.at end open_at,
        case when lst.kind = 'end' then lst.at end back_at
      from (
        select p.pid from my_plan p where p.d = t and coalesce(p.info->>'time', '') <> ''
        union
        select l.pid from my_brk_log l where l.d = t
      ) ids
      left join lateral (select l.kind, l.at from my_brk_log l where l.d = t and l.pid = ids.pid order by l.at desc limit 1) lst on true
    ) x), '{}'::jsonb));
end $$;
grant execute on function public.att_brk_board(text) to anon, authenticated;
