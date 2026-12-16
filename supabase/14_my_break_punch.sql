-- 14. 휴게 시작 · 끝 누르기 (12/16)
-- 알바가 개인 화면(me.html)에서 [휴게 시작] · [휴게 끝]을 누르면 my_brk_log 에 남고, 매니저 휴게표에 "휴게 중 · 복귀"로 보여요.
-- 출퇴근(att_log · att_punch)은 건드리지 않아요. 잘못 누르면 3분 안에 [취소]로 지울 수 있어요.

create table if not exists public.my_brk_log (
  id bigint generated always as identity primary key,
  d date not null,
  pid text not null,
  kind text not null check (kind in ('start', 'end')),
  at timestamptz not null default now()
);
create index if not exists my_brk_log_d on public.my_brk_log (d, pid, at);
alter table public.my_brk_log enable row level security;
revoke all on public.my_brk_log from anon, authenticated;

create or replace function public.my_brk_logs(x_d date, x_pid text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'kind', l.kind, 'at', l.at) order by l.at), '[]'::jsonb)
  from my_brk_log l where l.d = x_d and l.pid = x_pid
$$;
revoke all on function public.my_brk_logs(date, text) from public, anon, authenticated;

-- kind: start · end · undo
create or replace function public.my_brk_punch(token text, kind text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me text := my_who(token); t date := my_today(); last record;
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  if kind not in ('start', 'end', 'undo') then return jsonb_build_object('error', 'kind'); end if;
  if me not like 't-%' and not exists (select 1 from my_plan p where p.d = t and p.pid = me and coalesce(p.info->>'time', '') <> '') then
    return jsonb_build_object('error', 'nowork'); end if;
  select l.* into last from my_brk_log l where l.d = t and l.pid = me order by l.at desc limit 1;
  if kind = 'undo' then
    if last.id is null or last.at < now() - interval '3 minutes' then return jsonb_build_object('error', 'late'); end if;
    delete from my_brk_log where id = last.id;
  elsif kind = 'start' then
    if last.kind = 'start' then return jsonb_build_object('error', 'already'); end if;
    if (select count(*) from my_brk_log l where l.d = t and l.pid = me) >= 6 then return jsonb_build_object('error', 'many'); end if;
    insert into my_brk_log (d, pid, kind) values (t, me, 'start');
  else
    if coalesce(last.kind, '') <> 'start' then return jsonb_build_object('error', 'notstarted'); end if;
    insert into my_brk_log (d, pid, kind) values (t, me, 'end');
  end if;
  return jsonb_build_object('ok', true, 'log', my_brk_logs(t, me));
end $$;
grant execute on function public.my_brk_punch(text, text) to anon, authenticated;

-- 알바 화면: 오늘 내 휴게 기록(brkLog) 추가
create or replace function public.my_day(token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me text := my_who(token); t date := my_today();
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('ok', true, 'name', my_name(me), 'today', t, 'test', me like 't-%', 'brkLog', my_brk_logs(t, me),
    'days', (select coalesce(jsonb_agg(jsonb_build_object('d', x.d, 'at', x.at, 'closed', x.closed,
               'plan', case when me like 't-%' then (select my_merge(p2.d, p2.pid, p2.info) from my_plan p2 where p2.d = x.d order by p2.pid limit 1)
                            else my_merge(x.d, me, p.info) end) order by x.d), '[]'::jsonb)
             from my_plan_day x left join my_plan p on p.d = x.d and p.pid = me where x.d between t and t + 6),
    'zones', (select coalesce(jsonb_agg(z.info || jsonb_build_object('id', z.id) order by z.ord), '[]'::jsonb) from my_zone z));
end $$;

-- 매니저 휴게표: 사람마다 그날 휴게 기록(brkLog) 추가
create or replace function public.my_admin_day(d date) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  return jsonb_build_object('ok', true, 'now', now(),
    'day', (select to_jsonb(x) from my_plan_day x where x.d = my_admin_day.d),
    'people', (select coalesce(jsonb_agg(my_merge(p.d, p.pid, p.info) || jsonb_build_object('pid', p.pid, 'name', my_name(p.pid), 'draft', p.info->>'brk', 'draftCover', p.info->>'cover', 'brkLog', my_brk_logs(p.d, p.pid))), '[]'::jsonb)
               from my_plan p where p.d = my_admin_day.d),
    'zones', (select coalesce(jsonb_agg(z.info || jsonb_build_object('id', z.id) order by z.ord), '[]'::jsonb) from my_zone z));
end $$;
