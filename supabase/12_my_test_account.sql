-- 확인용 계정 (me.html): 보드 인력 명단 · 근무표 · 출퇴근 태블릿에는 안 나오는 따로 된 계정.
-- 근무표는 그날 근무자 한 명 것을 그대로 보여 줘요 (화면 확인용). 계정은 SQL 편집기에서만 만들어요.
create table if not exists public.my_test (pid text primary key check (pid like 't-%'), name text not null unique, pin_hash text not null);
alter table public.my_test enable row level security;
revoke all on public.my_test from anon, authenticated;

create or replace function public.my_who(token text) returns text
language plpgsql security definer set search_path = public as $$
declare s record; cur text;
begin
  select * into s from my_session where token_hash = att_h(coalesce(token, ''));
  if not found then return null; end if;
  if s.pid like 't-%' then
    if not exists (select 1 from my_test where pid = s.pid) then delete from my_session where token_hash = s.token_hash; return null; end if;
  else
    select coalesce(data->>'profile', '') into cur from board_docs where col = 'staff' and id = s.pid;
    if not found or coalesce(s.prof, '') <> cur or s.last < now() - interval '60 days' then
      delete from my_session where token_hash = s.token_hash; return null;
    end if;
  end if;
  if s.last < now() - interval '10 minutes' then update my_session set last = now() where token_hash = s.token_hash; end if;
  return s.pid;
end $$;

create or replace function public.my_name(pid text) returns text language sql stable security definer set search_path = public as $$
  select coalesce((select coalesce(nullif(d.data->>'name', ''), '알바') from board_docs d where d.col = 'staff' and d.id = pid),
                  (select t.name from my_test t where t.pid = my_name.pid), '알바')
$$;
revoke execute on function public.my_who(text), public.my_name(text) from public, anon, authenticated;

create or replace function public.my_login(name text, pin text, token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int; p record; tp record; nm text := regexp_replace(coalesce(my_login.name, ''), '\s', '', 'g');
begin
  if length(coalesce(token, '')) < 32 then return jsonb_build_object('error', 'token'); end if;
  select t.* into tp from my_test t where regexp_replace(t.name, '\s', '', 'g') = nm;
  if found then
    if att_locked('my:' || tp.pid) then return jsonb_build_object('error', 'locked'); end if;
    if tp.pin_hash <> att_h(tp.pid || ':' || coalesce(pin, '')) then perform att_fail_add('my:' || tp.pid); return jsonb_build_object('error', 'login'); end if;
    delete from att_fail where k = 'my:' || tp.pid;
    insert into my_session (token_hash, pid, prof) values (att_h(token), tp.pid, '')
      on conflict (token_hash) do update set pid = excluded.pid, prof = excluded.prof, at = now(), last = now();
    return jsonb_build_object('ok', true, 'name', tp.name);
  end if;
  if nm = '' then return jsonb_build_object('error', 'login'); end if;
  select count(*) into n from board_docs d where d.col = 'staff' and d.id like 'p-%' and coalesce(d.data->>'kind', '') <> '관리자'
    and regexp_replace(coalesce(d.data->>'name', ''), '\s', '', 'g') = nm;
  if n = 0 then return jsonb_build_object('error', 'login'); end if;
  if n > 1 then return jsonb_build_object('error', 'dup'); end if;
  select d.id, coalesce(d.data->>'profile', '') prof, d.data->>'name' pn into p from board_docs d where d.col = 'staff' and d.id like 'p-%'
    and coalesce(d.data->>'kind', '') <> '관리자' and regexp_replace(coalesce(d.data->>'name', ''), '\s', '', 'g') = nm;
  if att_locked('my:' || p.id) then return jsonb_build_object('error', 'locked'); end if;
  if not exists (select 1 from att_pin where person_id = p.id) then return jsonb_build_object('error', 'nopin'); end if;
  if not exists (select 1 from att_pin where person_id = p.id and pin_hash = att_h(p.id || ':' || coalesce(pin, ''))) then
    perform att_fail_add('my:' || p.id); return jsonb_build_object('error', 'login');
  end if;
  delete from att_fail where k = 'my:' || p.id;
  insert into my_session (token_hash, pid, prof) values (att_h(token), p.id, p.prof)
    on conflict (token_hash) do update set pid = excluded.pid, prof = excluded.prof, at = now(), last = now();
  return jsonb_build_object('ok', true, 'name', p.pn);
end $$;

create or replace function public.my_day(token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me text := my_who(token); t date := my_today();
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('ok', true, 'name', my_name(me), 'today', t, 'test', me like 't-%',
    'days', (select coalesce(jsonb_agg(jsonb_build_object('d', x.d, 'at', x.at, 'closed', x.closed,
               'plan', case when me like 't-%' then (select p2.info from my_plan p2 where p2.d = x.d order by p2.pid limit 1) else p.info end) order by x.d), '[]'::jsonb)
             from my_plan_day x left join my_plan p on p.d = x.d and p.pid = me where x.d between t and t + 6),
    'zones', (select coalesce(jsonb_agg(z.info || jsonb_build_object('id', z.id) order by z.ord), '[]'::jsonb) from my_zone z));
end $$;

-- 계정 만들기 (이름 · 비밀번호는 저장소에 적지 않아요):
-- insert into my_test (pid, name, pin_hash) values ('t-owner', '<이름>', att_h('t-owner:<4자리>'));
