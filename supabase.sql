-- 조문객 명부 (Supabase → SQL Editor 에 통째로 붙여 넣고 Run)
-- 이름은 사이트에서 "2학년 홍*동"처럼 가려서 보냅니다. 운영 비밀번호는 맨 아래 '운영비밀번호' 를 실제 비밀번호로 바꾼 뒤 실행하세요 (네 군데).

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

-- ============================================================
-- 자동 순위: 놀이가 끝나면 휴대폰이 바로 기록을 올린다
-- 실명은 표에만 들어가고 아무나 읽을 수 없음. 순위판에는 가린 이름(shown)만 나옴.
-- ============================================================
create table if not exists public.scores (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  game text not null check (game in ('tomato', 'coffin', 'budget', 'stamp', 'escape')),
  name text not null check (char_length(name) between 1 and 20),
  shown text not null check (char_length(shown) between 1 and 20),
  score integer not null check (score between 0 and 100000000),
  hidden boolean not null default false,
  nkey text generated always as (lower(regexp_replace(name, '\s', '', 'g'))) stored
);
alter table public.scores drop constraint if exists scores_no_bad;
alter table public.scores add constraint scores_no_bad check (public.guestbook_clean(name));
create index if not exists scores_game_key on public.scores (game, nkey, score desc);
alter table public.scores enable row level security;
revoke all on public.scores from anon, authenticated;

-- 기록 올리기: 내 최고 기록과 그 순위를 돌려줌 (같은 사람은 놀이마다 최고 기록 하나로 셈)
create or replace function public.scores_submit(p_game text, p_name text, p_shown text, p_score integer)
returns json language plpgsql security definer set search_path = public as $$
declare v_key text := lower(regexp_replace(coalesce(p_name, ''), '\s', '', 'g')); v_best integer; v_rank integer;
begin
  insert into scores (game, name, shown, score) values (p_game, trim(p_name), p_shown, p_score);
  select max(score) into v_best from scores where game = p_game and nkey = v_key and not hidden;
  select count(*) + 1 into v_rank from (
    select max(score) as b from scores where game = p_game and not hidden group by nkey
  ) t where t.b > v_best;
  return json_build_object('rank', v_rank, 'best', v_best);
end $$;

-- 순위판: 놀이마다 위에서 n명 (가린 이름)
create or replace function public.scores_top(p_n integer default 5)
returns table (game text, shown text, score integer)
language sql stable security definer set search_path = public as $$
  select r.game, r.shown, r.score from (
    select b.game, b.shown, b.score, row_number() over (partition by b.game order by b.score desc, b.created_at) as rn
    from (
      select distinct on (s.game, s.nkey) s.game, s.shown, s.score, s.created_at
      from scores s where not s.hidden
      order by s.game, s.nkey, s.score desc, s.created_at
    ) b
  ) r where r.rn <= least(greatest(p_n, 1), 50)
  order by r.game, r.rn
$$;

-- 운영 페이지: 실명 순위 (1등 확인용). 비밀번호가 틀리면 아무것도 안 나옴
create or replace function public.scores_admin(pin text)
returns table (id bigint, game text, name text, score integer, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if pin is distinct from '운영비밀번호' then return; end if;
  return query
    select distinct on (s.game, s.nkey) s.id, s.game, s.name, s.score, s.created_at
    from scores s where not s.hidden
    order by s.game, s.nkey, s.score desc, s.created_at;
end $$;

-- 운영 페이지: 그 사람의 그 놀이 기록을 모두 숨김
create or replace function public.scores_hide(entry_id bigint, pin text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if pin is distinct from '운영비밀번호' then return false; end if;
  update scores t set hidden = true from scores s
   where s.id = entry_id and t.game = s.game and t.nkey = s.nkey;
  return found;
end $$;

revoke all on function public.scores_submit(text, text, text, integer) from public;
revoke all on function public.scores_top(integer) from public;
revoke all on function public.scores_admin(text) from public;
revoke all on function public.scores_hide(bigint, text) from public;
grant execute on function public.scores_submit(text, text, text, integer) to anon, authenticated;
grant execute on function public.scores_top(integer) to anon, authenticated;
grant execute on function public.scores_admin(text) to anon, authenticated;
grant execute on function public.scores_hide(bigint, text) to anon, authenticated;
