-- 조문객 명부 (Supabase → SQL Editor 에 통째로 붙여 넣고 Run)
-- 이름은 사이트에서 "2학년 홍*동"처럼 가려서 보냅니다. 운영 비밀번호는 맨 아래 '운영비밀번호' 를 실제 비밀번호로 바꾼 뒤 실행하세요 (이 파일은 공개 저장소에 있으므로 여기엔 진짜 비밀번호를 적지 않음).

create table if not exists public.guestbook (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  name text not null check (char_length(name) between 1 and 20),
  msg text not null default '' check (char_length(msg) <= 40),
  hidden boolean not null default false
);

-- 욕설 거르기 (띄어쓰기·기호를 빼고 검사)
create or replace function public.guestbook_clean(t text) returns boolean
language sql immutable as $$
  select regexp_replace(coalesce(t, ''), '[^가-힣ㄱ-ㅎa-zA-Z]', '', 'g')
    !~* '(씨발|시발|씨바|시바|씨빨|ㅅㅂ|ㅆㅂ|병신|븅신|ㅂㅅ|좆|존나|졸라|개새|새끼|섹스|ㅈㄹ|지랄|미친놈|미친년|닥쳐|꺼져|느금|니미|애미|애비|엠창|fuck|shit|bitch)'
$$;
alter table public.guestbook drop constraint if exists guestbook_no_bad;
alter table public.guestbook add constraint guestbook_no_bad check (public.guestbook_clean(name) and public.guestbook_clean(msg));

-- 누구나 읽기(숨긴 글 빼고)와 쓰기만. 고치기·지우기는 안 됨
alter table public.guestbook enable row level security;
drop policy if exists "guestbook read" on public.guestbook;
drop policy if exists "guestbook write" on public.guestbook;
create policy "guestbook read" on public.guestbook for select to anon, authenticated using (hidden = false);
create policy "guestbook write" on public.guestbook for insert to anon, authenticated with check (hidden = false);
grant select, insert on public.guestbook to anon, authenticated;

-- 운영 페이지(#admin)에서 글 숨기기: 운영 비밀번호가 맞을 때만
create or replace function public.guestbook_hide(entry_id bigint, pin text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if pin is distinct from '운영비밀번호' then return false; end if;
  update public.guestbook set hidden = true where id = entry_id;
  return found;
end $$;
revoke all on function public.guestbook_hide(bigint, text) from public;
grant execute on function public.guestbook_hide(bigint, text) to anon, authenticated;
