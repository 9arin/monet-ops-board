-- 출퇴근 진단 기록 (12/16): '비밀번호가 맞지 않아요' · '인터넷 연결' 오류 원인 찾기용
-- 기존 출퇴근 함수는 그대로 두고, 태블릿이 따로 보내는 기록만 모아요. (다시 실행해도 괜찮아요)
-- 표는 브라우저에서 못 읽어요. Supabase SQL Editor에서만 봐요:
--   select * from att_diag order by id desc limit 100;

create table if not exists public.att_diag (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),   -- 서버에 도착한 시각 (일어난 시각은 info.ct)
  kiosk text,                              -- 보낸 태블릿 이름
  kind text not null,                      -- pin · pinok · nopin · pinset · net · retry · slow · offline · online
  pid text,
  info jsonb not null default '{}'::jsonb
);
create index if not exists att_diag_at on public.att_diag (at);
alter table public.att_diag enable row level security;
revoke all on public.att_diag from anon, authenticated;

-- 틀린 비밀번호가 진짜 비밀번호와 어떻게 다른지 (번호 자체는 남기지 않고 '어떻게 틀렸는지'만)
create or replace function public.att_diag_cmp(pid text, try text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare h text; r text; i int; d int := 0;
begin
  select pin_hash into h from att_pin where person_id = pid;
  if h is null then return jsonb_build_object('pin', 'none'); end if;
  if coalesce(try, '') !~ '^\d{4}$' then return jsonb_build_object('pin', 'badtry'); end if;
  if att_h(pid || ':' || try) = h then return jsonb_build_object('pin', 'match_now'); end if;
  for i in 0..9999 loop
    if att_h(pid || ':' || lpad(i::text, 4, '0')) = h then r := lpad(i::text, 4, '0'); exit; end if;
  end loop;
  if r is null then return jsonb_build_object('pin', 'unknown'); end if;
  for i in 1..4 loop if substr(r, i, 1) <> substr(try, i, 1) then d := d + 1; end if; end loop;
  return jsonb_build_object('pin', 'diff',
    'pos_diff', d,                                                                                        -- 자리가 다른 숫자 개수
    'dup',  exists (select 1 from generate_series(1, 3) k where try = left(r, k) || substr(r, k, 1) || substr(r, k + 1, 3 - k)),  -- 한 번 누른 게 두 번 들어감
    'miss', exists (select 1 from generate_series(1, 4) k where left(try, 3) = left(r, k - 1) || substr(r, k + 1)),             -- 한 자리가 씹힘
    'swap', exists (select 1 from generate_series(1, 3) k where try = left(r, k - 1) || substr(r, k + 1, 1) || substr(r, k, 1) || substr(r, k + 2)), -- 이웃 두 자리 순서 바뀜
    'same_digits', (select string_agg(c, '' order by c) from regexp_split_to_table(r, '') c) = (select string_agg(c, '' order by c) from regexp_split_to_table(try, '') c));
end $$;
revoke execute on function public.att_diag_cmp(text, text) from public, anon, authenticated;

-- 태블릿이 모아 둔 기록을 한 번에 받아요 (등록된 태블릿만, 한 번에 50개까지)
create or replace function public.att_diag(token text, items jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare lbl text; it jsonb; inf jsonb; n int := 0;
begin
  select label into lbl from att_kiosk where token_hash = att_h(token);
  if lbl is null then return jsonb_build_object('error', 'kiosk'); end if;
  if jsonb_typeof(items) is distinct from 'array' then return jsonb_build_object('error', 'bad'); end if;
  if (select count(*) from att_diag where at > now() - interval '1 minute') > 300 then return jsonb_build_object('ok', true, 'n', 0); end if;
  for it in select value from jsonb_array_elements(items) limit 50 loop
    begin
      inf := case when jsonb_typeof(it->'info') = 'object' then it->'info' else '{}'::jsonb end;
      if it->>'kind' in ('pin', 'pinok') and it ? 'try' then
        inf := inf || jsonb_build_object('cmp', att_diag_cmp(it->>'pid', it->>'try'));
      end if;
      if length(inf::text) > 4000 then inf := jsonb_build_object('cut', left(inf::text, 4000)); end if;
      insert into att_diag (kiosk, kind, pid, info) values (lbl, left(coalesce(it->>'kind', '?'), 20), left(it->>'pid', 60), inf);
      n := n + 1;
    exception when others then null;
    end;
  end loop;
  return jsonb_build_object('ok', true, 'n', n);
end $$;
revoke execute on function public.att_diag(text, jsonb) from public;
grant execute on function public.att_diag(text, jsonb) to anon, authenticated;
