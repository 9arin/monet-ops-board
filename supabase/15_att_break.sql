-- 15. 3층 태블릿에서 휴게 시작 · 끝 찍기 (12/16)
-- 출퇴근 태블릿(attend.html)에서 이름 → 비밀번호 4자리 → [휴게 시작] / [휴게 끝]. 기록은 my_brk_log (14번)에 남아 운영 보드 인력 › 휴게표에 보여요.
-- 출퇴근 함수(att_punch · att_board)와 att_log 는 그대로 두고 새 함수만 더해요. 비밀번호 확인 · 잠금은 출퇴근과 같은 규칙(att_fail)을 써요.
-- 개인 화면에서 직접 누르던 my_brk_punch 는 막아요(휴게는 태블릿에서만).

revoke execute on function public.my_brk_punch(text, text) from public, anon, authenticated;

create or replace function public.att_brk(token text, p_pid text, pin text, kind text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t date := my_today(); last record; st jsonb;
begin
  if not att_kiosk_ok(token) then return jsonb_build_object('error', 'kiosk'); end if;
  if kind not in ('start', 'end') then return jsonb_build_object('error', 'kind'); end if;
  if att_locked('pin:' || p_pid) then return jsonb_build_object('error', 'locked'); end if;
  if not exists (select 1 from att_pin where person_id = p_pid) then return jsonb_build_object('error', 'nopin'); end if;
  if not exists (select 1 from att_pin where person_id = p_pid and pin_hash = att_h(p_pid || ':' || coalesce(pin, ''))) then
    perform att_fail_add('pin:' || p_pid);
    return jsonb_build_object('error', case when att_locked('pin:' || p_pid) then 'locked' else 'pin' end, 'left', att_left('pin:' || p_pid));
  end if;
  delete from att_fail where k = 'pin:' || p_pid;
  select l.kind, l.at into last from my_brk_log l where l.d = t and l.pid = p_pid order by l.at desc limit 1;
  if kind = 'start' then
    if last.kind = 'start' then return jsonb_build_object('error', 'brk_already', 'at', last.at); end if;
    st := att_state(p_pid);
    if coalesce(st->>'kind', '') <> 'in' then return jsonb_build_object('error', 'brk_not_in'); end if;
    if (select count(*) from my_brk_log l where l.d = t and l.pid = p_pid) >= 6 then return jsonb_build_object('error', 'brk_many'); end if;
    insert into my_brk_log (d, pid, kind) values (t, p_pid, 'start');
    return jsonb_build_object('ok', true, 'kind', 'start', 'at', now(),
      'plan', (select my_merge(p.d, p.pid, p.info)->>'brk' from my_plan p where p.d = t and p.pid = p_pid));
  end if;
  if coalesce(last.kind, '') <> 'start' then return jsonb_build_object('error', 'brk_not_started'); end if;
  insert into my_brk_log (d, pid, kind) values (t, p_pid, 'end');
  return jsonb_build_object('ok', true, 'kind', 'end', 'at', now(), 'since', last.at);
end $$;
grant execute on function public.att_brk(text, text, text, text) to anon, authenticated;

-- 태블릿 첫 화면용: 오늘 휴게 상태 (사람 id → 정해진 휴게 · 휴게 중이면 시작 시각 · 다녀왔으면 끝 시각)
create or replace function public.att_brk_board(token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t date := my_today();
begin
  if not att_kiosk_ok(token) then return jsonb_build_object('error', 'kiosk'); end if;
  return jsonb_build_object('ok', true, 'people', coalesce((
    select jsonb_object_agg(x.pid, jsonb_build_object('brk', x.brk, 'open', x.open_at, 'back', x.back_at))
    from (
      select p.pid, my_merge(p.d, p.pid, p.info)->>'brk' brk,
        case when (select l.kind from my_brk_log l where l.d = t and l.pid = p.pid order by l.at desc limit 1) = 'start'
             then (select l.at from my_brk_log l where l.d = t and l.pid = p.pid order by l.at desc limit 1) end open_at,
        case when (select l.kind from my_brk_log l where l.d = t and l.pid = p.pid order by l.at desc limit 1) = 'end'
             then (select l.at from my_brk_log l where l.d = t and l.pid = p.pid order by l.at desc limit 1) end back_at
      from my_plan p where p.d = t and coalesce(p.info->>'time', '') <> ''
    ) x), '{}'::jsonb));
end $$;
grant execute on function public.att_brk_board(text) to anon, authenticated;
