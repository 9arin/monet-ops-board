-- 13. 휴게표 수정 (12/16)
-- 보드가 근무표로 휴게 초안을 짜서 my_plan.info.brk 에 올리고(14:00부터 30분 간격, 조별 최소 인원 유지),
-- 매니저가 me.html 에서 사람별로 고친 값은 my_brk 에 따로 둬요 → 보드가 다시 올려도 고친 값이 남아요.
-- 알바 화면 · 매니저 휴게표 · 카톡 복사 모두 "고친 값이 있으면 그 값, 없으면 초안"을 써요.

create table if not exists public.my_brk (
  d date not null,
  pid text not null,
  brk text not null default '',      -- 'HH:MM~HH:MM' 또는 '' (미정)
  cover text not null default '',    -- '매니저' 면 그 시간 매니저가 자리를 대신 서요
  at timestamptz not null default now(),
  primary key (d, pid)
);
alter table public.my_brk enable row level security;
revoke all on public.my_brk from anon, authenticated;

create or replace function public.my_merge(x_d date, x_pid text, x_info jsonb) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when x_info is null then null else x_info || coalesce(
    (select jsonb_build_object('brk', b.brk, 'cover', b.cover, 'brkSet', true) from my_brk b where b.d = x_d and b.pid = x_pid),
    jsonb_build_object('brkSet', false)) end
$$;
revoke all on function public.my_merge(date, text, jsonb) from public, anon, authenticated;

create or replace function public.my_day(token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me text := my_who(token); t date := my_today();
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  return jsonb_build_object('ok', true, 'name', my_name(me), 'today', t, 'test', me like 't-%',
    'days', (select coalesce(jsonb_agg(jsonb_build_object('d', x.d, 'at', x.at, 'closed', x.closed,
               'plan', case when me like 't-%' then (select my_merge(p2.d, p2.pid, p2.info) from my_plan p2 where p2.d = x.d order by p2.pid limit 1)
                            else my_merge(x.d, me, p.info) end) order by x.d), '[]'::jsonb)
             from my_plan_day x left join my_plan p on p.d = x.d and p.pid = me where x.d between t and t + 6),
    'zones', (select coalesce(jsonb_agg(z.info || jsonb_build_object('id', z.id) order by z.ord), '[]'::jsonb) from my_zone z));
end $$;

create or replace function public.my_admin_day(d date) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  return jsonb_build_object('ok', true,
    'day', (select to_jsonb(x) from my_plan_day x where x.d = my_admin_day.d),
    'people', (select coalesce(jsonb_agg(my_merge(p.d, p.pid, p.info) || jsonb_build_object('pid', p.pid, 'name', my_name(p.pid), 'draft', p.info->>'brk', 'draftCover', p.info->>'cover')), '[]'::jsonb)
               from my_plan p where p.d = my_admin_day.d),
    'zones', (select coalesce(jsonb_agg(z.info || jsonb_build_object('id', z.id) order by z.ord), '[]'::jsonb) from my_zone z));
end $$;

-- 매니저가 한 사람 휴게를 고쳐요. reset=true 면 초안으로 되돌려요
create or replace function public.my_admin_brk(p_d date, p_pid text, p_brk text, p_cover text, p_reset boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not can_board() then return jsonb_build_object('error', 'auth'); end if;
  if not exists (select 1 from my_plan where d = p_d and pid = p_pid) then return jsonb_build_object('error', 'nf'); end if;
  if p_reset then delete from my_brk where d = p_d and pid = p_pid; return jsonb_build_object('ok', true); end if;
  if coalesce(p_brk, '') <> '' and p_brk !~ '^\d{2}:\d{2}~\d{2}:\d{2}$' then return jsonb_build_object('error', 'fmt'); end if;
  insert into my_brk (d, pid, brk, cover, at) values (p_d, p_pid, coalesce(p_brk, ''), case when p_cover = '매니저' then '매니저' else '' end, now())
  on conflict (d, pid) do update set brk = excluded.brk, cover = excluded.cover, at = now();
  return jsonb_build_object('ok', true);
end $$;
grant execute on function public.my_admin_brk(date, text, text, text, boolean) to anon, authenticated;
