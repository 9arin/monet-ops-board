-- 알바 개인 화면 (me.html): 이름 + 출퇴근 비밀번호 → 오늘 구역 · 근무 · 휴게, 구역별 매뉴얼 · 안내 · 근무 기록
-- 근무표는 보드가 계산해서 올려요 (보드를 연 매니저 기기가 오늘부터 14일치를 my_plan_put 으로).
-- 표는 브라우저에서 직접 못 읽고, 아래 함수로만 써요. 출퇴근 표(att_*)는 건드리지 않아요.

create table if not exists public.my_plan (
  d date not null, pid text not null, info jsonb not null default '{}'::jsonb,
  primary key (d, pid)
);
create table if not exists public.my_plan_day (d date primary key, at timestamptz not null default now(), closed boolean not null default false);
create table if not exists public.my_zone (id text primary key, ord int not null default 0, info jsonb not null default '{}'::jsonb);
create table if not exists public.my_session (
  token_hash text primary key, pid text not null, prof text, at timestamptz not null default now(), last timestamptz not null default now()
);
create table if not exists public.zone_note (
  id bigint generated always as identity primary key,
  zone text not null, kind text not null check (kind in ('manual', 'notice', 'log')),
  body text not null, author text not null, author_name text not null default '',
  at timestamptz not null default now(), edited timestamptz, deleted boolean not null default false
);
create index if not exists zone_note_zone on public.zone_note (zone, at desc);
alter table public.my_plan enable row level security;
alter table public.my_plan_day enable row level security;
alter table public.my_zone enable row level security;
alter table public.my_session enable row level security;
alter table public.zone_note enable row level security;
revoke all on public.my_plan, public.my_plan_day, public.my_zone, public.my_session, public.zone_note from anon, authenticated;

-- 공통: 서울 날짜, 로그인한 사람
create or replace function public.my_today() returns date language sql stable as $$ select (now() at time zone 'Asia/Seoul')::date $$;
create or replace function public.my_who(token text) returns text
language plpgsql security definer set search_path = public as $$
declare s record; cur text;
begin
  select * into s from my_session where token_hash = att_h(coalesce(token, ''));
  if not found then return null; end if;
  select coalesce(data->>'profile', '') into cur from board_docs where col = 'staff' and id = s.pid;
  if not found or coalesce(s.prof, '') <> cur or s.last < now() - interval '60 days' then  -- 사람이 바뀐 줄이면 다시 로그인
    delete from my_session where token_hash = s.token_hash; return null;
  end if;
  if s.last < now() - interval '10 minutes' then update my_session set last = now() where token_hash = s.token_hash; end if;
  return s.pid;
end $$;
create or replace function public.my_name(pid text) returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(d.data->>'name', ''), '알바') from board_docs d where d.col = 'staff' and d.id = pid
$$;
revoke execute on function public.my_who(text), public.my_name(text) from public, anon, authenticated;

-- 로그인: 이름(띄어쓰기 무시) + 출퇴근 비밀번호. token = 기기가 만든 긴 무작위 값 (서버엔 해시만)
create or replace function public.my_login(name text, pin text, token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int; p record;
begin
  if length(coalesce(token, '')) < 32 then return jsonb_build_object('error', 'token'); end if;
  select count(*) into n from board_docs d where d.col = 'staff' and d.id like 'p-%' and coalesce(d.data->>'kind', '') <> '관리자'
    and regexp_replace(coalesce(d.data->>'name', ''), '\s', '', 'g') = regexp_replace(coalesce(name, ''), '\s', '', 'g') and coalesce(name, '') ~ '\S';
  if n = 0 then return jsonb_build_object('error', 'login'); end if;
  if n > 1 then return jsonb_build_object('error', 'dup'); end if;
  select d.id, coalesce(d.data->>'profile', '') prof, d.data->>'name' nm into p from board_docs d where d.col = 'staff' and d.id like 'p-%'
    and coalesce(d.data->>'kind', '') <> '관리자' and regexp_replace(coalesce(d.data->>'name', ''), '\s', '', 'g') = regexp_replace(coalesce(name, ''), '\s', '', 'g');
  if att_locked('my:' || p.id) then return jsonb_build_object('error', 'locked'); end if;  -- 출퇴근 태블릿 잠금과 따로 세요
  if not exists (select 1 from att_pin where person_id = p.id) then return jsonb_build_object('error', 'nopin'); end if;
  if not exists (select 1 from att_pin where person_id = p.id and pin_hash = att_h(p.id || ':' || coalesce(pin, ''))) then
    perform att_fail_add('my:' || p.id); return jsonb_build_object('error', 'login');
  end if;
  delete from att_fail where k = 'my:' || p.id;
  insert into my_session (token_hash, pid, prof) values (att_h(token), p.id, p.prof)
    on conflict (token_hash) do update set pid = excluded.pid, prof = excluded.prof, at = now(), last = now();
  return jsonb_build_object('ok', true, 'name', p.nm);
end $$;

create or replace function public.my_logout(token text) returns jsonb
language sql security definer set search_path = public as $$
  delete from my_session where token_hash = att_h(coalesce(token, '')); select jsonb_build_object('ok', true);
$$;

-- 내 이번 주 (오늘부터 7일) + 구역 목록
create or replace function public.my_day(token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me text := my_who(token); t date := my_today();
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('ok', true, 'name', my_name(me), 'today', t,
    'days', (select coalesce(jsonb_agg(jsonb_build_object('d', x.d, 'at', x.at, 'closed', x.closed, 'plan', p.info) order by x.d), '[]'::jsonb)
             from my_plan_day x left join my_plan p on p.d = x.d and p.pid = me where x.d between t and t + 6),
    'zones', (select coalesce(jsonb_agg(z.info || jsonb_build_object('id', z.id) order by z.ord), '[]'::jsonb) from my_zone z));
end $$;

-- 구역 기록 읽기 (매뉴얼 · 안내 · 근무 기록)
create or replace function public.my_notes_of(z text, me text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'name', n.author_name, 'at', n.at, 'edited', n.edited,
    'mine', me is not null and n.author = me) order by n.at desc), '[]'::jsonb)
  from (select * from zone_note where zone = z and not deleted order by at desc limit 300) n
$$;
revoke execute on function public.my_notes_of(text, text) from public, anon, authenticated;

create or replace function public.my_notes(token text, zone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid text := my_who(token);
begin
  if pid is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('ok', true, 'notes', my_notes_of(zone, pid));
end $$;

-- 알바: 안내 · 근무 기록 남기기 (매뉴얼은 매니저만), 내 것만 지우기
create or replace function public.my_note_add(token text, zone text, kind text, body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid text := my_who(token); b text := btrim(coalesce(body, ''));
begin
  if pid is null then return jsonb_build_object('error', 'login'); end if;
  if kind not in ('notice', 'log') then return jsonb_build_object('error', 'kind'); end if;
  if b = '' or length(b) > 2000 then return jsonb_build_object('error', 'body'); end if;
  if not exists (select 1 from my_zone where id = zone) then return jsonb_build_object('error', 'zone'); end if;
  if (select count(*) from zone_note where author = pid and at > now() - interval '1 hour') >= 30 then return jsonb_build_object('error', 'many'); end if;
  insert into zone_note (zone, kind, body, author, author_name) values (zone, kind, b, pid, my_name(pid));
  return jsonb_build_object('ok', true, 'notes', my_notes_of(zone, pid));
end $$;

create or replace function public.my_note_del(token text, id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pid text := my_who(token); z text;
begin
  if pid is null then return jsonb_build_object('error', 'login'); end if;
  update zone_note n set deleted = true where n.id = my_note_del.id and n.author = pid returning n.zone into z;
  if z is null then return jsonb_build_object('error', 'mine'); end if;
  return jsonb_build_object('ok', true, 'notes', my_notes_of(z, pid));
end $$;

-- ── 보드(팀 비밀번호 · 매니저 로그인) ──
-- 근무표 올리기: {zones:[{id,ord,label,floor,brk,time,grp}], days:{"YYYY-MM-DD":{"-closed":1} | {사람id:{zone,time,shift,brk,night,extra,mates}}}}
create or replace function public.my_plan_put(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k text; v jsonb; dd date; n int := 0;
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  if p is null or length(p::text) > 500000 then return jsonb_build_object('error', 'size'); end if;
  if jsonb_typeof(p->'zones') = 'array' and jsonb_array_length(p->'zones') > 0 then
    delete from my_zone where true;
    insert into my_zone (id, ord, info)
      select z->>'id', coalesce((z->>'ord')::int, 0), z - 'id' - 'ord' from jsonb_array_elements(p->'zones') z
      where coalesce(z->>'id', '') <> '' on conflict (id) do nothing;
  end if;
  for k, v in select * from jsonb_each(coalesce(p->'days', '{}'::jsonb)) loop
    begin dd := k::date; exception when others then continue; end;
    if dd < my_today() - 1 or dd > my_today() + 31 or jsonb_typeof(v) <> 'object' then continue; end if;
    delete from my_plan where d = dd;
    insert into my_plan (d, pid, info) select dd, e.key, e.value from jsonb_each(v) e where e.key like 'p-%' and jsonb_typeof(e.value) = 'object';
    insert into my_plan_day (d, at, closed) values (dd, now(), v ? '-closed') on conflict (d) do update set at = now(), closed = excluded.closed;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'days', n);
end $$;

-- 매니저: 그날 전원 (휴게표), 구역 기록 읽기 · 쓰기 · 고치기 · 지우기
create or replace function public.my_admin_day(d date) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  return jsonb_build_object('ok', true,
    'day', (select to_jsonb(x) from my_plan_day x where x.d = my_admin_day.d),
    'people', (select coalesce(jsonb_agg(p.info || jsonb_build_object('pid', p.pid, 'name', my_name(p.pid))), '[]'::jsonb) from my_plan p where p.d = my_admin_day.d),
    'zones', (select coalesce(jsonb_agg(z.info || jsonb_build_object('id', z.id) order by z.ord), '[]'::jsonb) from my_zone z));
end $$;

create or replace function public.my_admin_notes(zone text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  return jsonb_build_object('ok', true, 'notes', (select coalesce(jsonb_agg(x || jsonb_build_object('mine', true)), '[]'::jsonb) from jsonb_array_elements(my_notes_of(zone, null)) x));
end $$;

create or replace function public.my_admin_put(id bigint, zone text, kind text, body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b text := btrim(coalesce(body, '')); z text := zone;
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  if b = '' or length(b) > 5000 then return jsonb_build_object('error', 'body'); end if;
  if id is null then
    if kind not in ('manual', 'notice', 'log') then return jsonb_build_object('error', 'kind'); end if;
    if not exists (select 1 from my_zone where my_zone.id = z) then return jsonb_build_object('error', 'zone'); end if;
    insert into zone_note (zone, kind, body, author, author_name) values (z, kind, b, 'admin', '매니저');
  else
    update zone_note n set body = b, edited = now() where n.id = my_admin_put.id and not n.deleted returning n.zone into z;
    if z is null then return jsonb_build_object('error', 'gone'); end if;
  end if;
  return my_admin_notes(z);
end $$;

create or replace function public.my_admin_del(id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare z text;
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  update zone_note n set deleted = true where n.id = my_admin_del.id returning n.zone into z;
  if z is null then return jsonb_build_object('error', 'gone'); end if;
  return my_admin_notes(z);
end $$;

grant execute on function public.my_login(text, text, text), public.my_logout(text), public.my_day(text), public.my_notes(text, text),
  public.my_note_add(text, text, text, text), public.my_note_del(text, bigint), public.my_plan_put(jsonb),
  public.my_admin_day(date), public.my_admin_notes(text), public.my_admin_put(bigint, text, text, text), public.my_admin_del(bigint)
  to anon, authenticated;
