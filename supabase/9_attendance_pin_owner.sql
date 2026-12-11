-- 출퇴근 비밀번호가 '사람'을 따라가게: 역할 부여에서 그 줄의 사람(인원 명단 프로필)을 바꾸면
-- 예전 사람의 비밀번호를 새 사람이 물려받지 않도록 지워요 → 새 사람은 태블릿에서 직접 정해요.
-- (다시 실행해도 괜찮아요)

alter table public.att_pin add column if not exists prof text;

-- 지금 있는 비밀번호는 지금 그 줄의 사람 것으로 봐요
update public.att_pin p set prof = coalesce(d.data->>'profile', '')
from public.board_docs d where d.col = 'staff' and d.id = p.person_id and p.prof is null;

-- 비밀번호를 정할 때 그 줄의 지금 사람을 같이 적어 둬요
create or replace function public.att_pin_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.prof := coalesce((select d.data->>'profile' from board_docs d where d.col = 'staff' and d.id = new.person_id), '');
  return new;
end $$;
drop trigger if exists att_pin_stamp on public.att_pin;
create trigger att_pin_stamp before insert or update on public.att_pin for each row execute function public.att_pin_stamp();

-- 줄의 사람이 바뀌면 그 줄 비밀번호를 지워요
create or replace function public.att_pin_owner_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.col = 'staff' and new.id like 'p-%'
     and coalesce(new.data->>'profile', '') is distinct from coalesce(old.data->>'profile', '') then
    delete from att_pin where person_id = new.id and coalesce(prof, '') <> coalesce(new.data->>'profile', '');
    delete from att_fail where k = 'pin:' || new.id;
  end if;
  return new;
end $$;
drop trigger if exists att_pin_owner_check on public.board_docs;
create trigger att_pin_owner_check after update on public.board_docs for each row execute function public.att_pin_owner_check();

revoke execute on function public.att_pin_stamp(), public.att_pin_owner_check() from public, anon, authenticated;
