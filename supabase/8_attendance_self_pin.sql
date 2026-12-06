-- 출퇴근: 비밀번호가 없는 사람은 태블릿에서 본인이 직접 정해요 + 틀렸을 때 남은 횟수 알려 주기
-- (6_attendance.sql 다음에 한 번 실행. 다시 실행해도 괜찮아요)

-- 남은 횟수: 10분 안에 8번 틀리면 잠겨요
create or replace function public.att_left(key text) returns int
language sql stable security definer set search_path = public as $$
  select greatest(0, 8 - coalesce((select f.n from att_fail f where f.k = key and f.since > now() - interval '10 minutes'), 0));
$$;
revoke execute on function public.att_left(text) from public, anon, authenticated;

-- 등록된 태블릿에서, 아직 비밀번호가 없는 사람만 본인 비밀번호를 정할 수 있어요 (있는 사람 것은 못 바꿔요)
create or replace function public.att_set_pin(token text, pid text, pin text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not att_kiosk_ok(token) then return jsonb_build_object('error', 'kiosk'); end if;
  if coalesce(pin, '') !~ '^\d{4}$' then return jsonb_build_object('error', 'format'); end if;
  if not exists (select 1 from jsonb_array_elements(att_people()) p where p->>'id' = pid) then return jsonb_build_object('error', 'person'); end if;
  insert into att_pin (person_id, pin_hash, updated_at) values (pid, att_h(pid || ':' || pin), now())
  on conflict (person_id) do nothing;
  if not found then return jsonb_build_object('error', 'haspin'); end if;
  delete from att_fail where k = 'pin:' || pid;
  return jsonb_build_object('ok', true);
end $$;

-- 출근 · 퇴근 찍기 (틀리면 left = 남은 횟수)
create or replace function public.att_punch(token text, pid text, pin text, kind text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare last_today record; last_any record; r record;
begin
  if not att_kiosk_ok(token) then return jsonb_build_object('error', 'kiosk'); end if;
  if kind not in ('in', 'out') then return jsonb_build_object('error', 'kind'); end if;
  if att_locked('pin:' || pid) then return jsonb_build_object('error', 'locked'); end if;
  if not exists (select 1 from att_pin where person_id = pid) then return jsonb_build_object('error', 'nopin'); end if;
  if not exists (select 1 from att_pin where person_id = pid and pin_hash = att_h(pid || ':' || coalesce(pin, ''))) then
    perform att_fail_add('pin:' || pid);
    return jsonb_build_object('error', case when att_locked('pin:' || pid) then 'locked' else 'pin' end, 'left', att_left('pin:' || pid));
  end if;
  delete from att_fail where k = 'pin:' || pid;
  select l.kind, l.at into last_today from att_log l
    where l.person_id = pid and (l.at at time zone 'Asia/Seoul')::date = (now() at time zone 'Asia/Seoul')::date order by l.at desc limit 1;
  select l.kind, l.at into last_any from att_log l where l.person_id = pid and l.at > now() - interval '16 hours' order by l.at desc limit 1;
  if kind = 'in' and last_today.kind = 'in' then return jsonb_build_object('error', 'already_in', 'at', last_today.at); end if;
  if kind = 'out' and coalesce(last_any.kind, '') <> 'in' then return jsonb_build_object('error', 'not_in'); end if;
  insert into att_log (person_id, kind) values (pid, kind) returning * into r;
  return jsonb_build_object('ok', true, 'kind', r.kind, 'at', r.at, 'since', case when kind = 'out' then last_any.at end);
end $$;

-- 내 기록 (최근 62일, 틀리면 left)
create or replace function public.att_mine(token text, pid text, pin text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not att_kiosk_ok(token) then return jsonb_build_object('error', 'kiosk'); end if;
  if att_locked('pin:' || pid) then return jsonb_build_object('error', 'locked'); end if;
  if not exists (select 1 from att_pin where person_id = pid) then return jsonb_build_object('error', 'nopin'); end if;
  if not exists (select 1 from att_pin where person_id = pid and pin_hash = att_h(pid || ':' || coalesce(pin, ''))) then
    perform att_fail_add('pin:' || pid);
    return jsonb_build_object('error', case when att_locked('pin:' || pid) then 'locked' else 'pin' end, 'left', att_left('pin:' || pid));
  end if;
  delete from att_fail where k = 'pin:' || pid;
  return jsonb_build_object('logs', coalesce((select jsonb_agg(jsonb_build_object('kind', l.kind, 'at', l.at, 'note', l.note) order by l.at)
    from att_log l where l.person_id = pid and l.at > now() - interval '62 days'), '[]'::jsonb));
end $$;

grant execute on function public.att_set_pin(text, text, text), public.att_punch(text, text, text, text), public.att_mine(text, text, text) to anon, authenticated;
