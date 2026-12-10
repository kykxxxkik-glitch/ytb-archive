-- =========================================================
-- YTB 🏀 아카이브 v40 — 💬 게시판 (Supabase brrxpeonsybhsygrvgnj)
-- 2026-12-10
-- 이미 적용된 스크립트입니다. 다시 실행해도 안전(idempotent)합니다.
-- =========================================================

-- 1) Storage 버킷 -------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit)
values ('ytb-board', 'ytb-board', true, 5242880)
on conflict (id) do update set "public" = true;

drop policy if exists "ytb_board_read" on storage.objects;
create policy "ytb_board_read" on storage.objects
  for select to anon, authenticated using (bucket_id = 'ytb-board');

drop policy if exists "ytb_board_upload" on storage.objects;
create policy "ytb_board_upload" on storage.objects
  for insert to anon, authenticated with check (bucket_id = 'ytb-board');

drop policy if exists "ytb_board_remove" on storage.objects;
create policy "ytb_board_remove" on storage.objects
  for delete to anon, authenticated using (bucket_id = 'ytb-board');

-- 2) 테이블 -------------------------------------------------------------
create table if not exists public.ytb_posts (
  id          uuid primary key default gen_random_uuid(),
  author_id   text        not null,
  author_name text        not null,
  author_role text        not null default 'member',
  content     text        not null default '',
  images      jsonb       not null default '[]'::jsonb,
  pinned      boolean     not null default false,
  likes       jsonb       not null default '[]'::jsonb,
  created_at  timestamptz not null default now()
);
create index if not exists ytb_posts_feed_idx on public.ytb_posts (pinned desc, created_at desc);

create table if not exists public.ytb_post_comments (
  id          uuid primary key default gen_random_uuid(),
  post_id     uuid        not null references public.ytb_posts(id) on delete cascade,
  author_id   text        not null,
  author_name text        not null,
  author_role text        not null default 'member',
  content     text        not null,
  created_at  timestamptz not null default now()
);
create index if not exists ytb_post_comments_post_idx on public.ytb_post_comments (post_id, created_at);

-- 직접 anon 쓰기 차단 (RPC로만 접근)
alter table public.ytb_posts          enable row level security;
alter table public.ytb_post_comments  enable row level security;
revoke insert, update, delete on public.ytb_posts         from anon, authenticated;
revoke insert, update, delete on public.ytb_post_comments from anon, authenticated;

-- 3) 참조 무결성(글쓴이 표기 갱신용은 불필요, 삭제 시 이름은 스냅샷으로 남김)
-- 4) RPC ---------------------------------------------------------------
-- PIN 검증 헬퍼
create or replace function public.ytb_board_auth(p_member_id text, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare m public.ytb_members%rowtype;
begin
  if p_member_id is null or p_member_id = '' then
    return jsonb_build_object('ok', false, 'error', '로그인이 필요합니다.');
  end if;
  select * into m from public.ytb_members where id = p_member_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', '존재하지 않는 회원입니다.');
  end if;
  if m.pin is distinct from coalesce(p_pin, '') then
    return jsonb_build_object('ok', false, 'error', 'PIN 번호가 일치하지 않습니다.');
  end if;
  return jsonb_build_object('ok', true, 'id', m.id, 'name', m.name, 'role', coalesce(m.role, 'member'));
end;
$$;

-- 게시글 목록(+댓글)
create or replace function public.ytb_board_list()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare v_posts jsonb;
begin
  select coalesce(jsonb_agg(p order by p_pinned desc, p_created desc), '[]'::jsonb)
    into v_posts
  from (
    select
      po.pinned as p_pinned,
      po.created_at as p_created,
      jsonb_build_object(
        'id', po.id,
        'author_id', po.author_id,
        'author_name', po.author_name,
        'author_role', po.author_role,
        'content', po.content,
        'images', coalesce(po.images, '[]'::jsonb),
        'pinned', po.pinned,
        'likes', coalesce(po.likes, '[]'::jsonb),
        'created_at', po.created_at,
        'comments', coalesce((
          select jsonb_agg(c order by c_created asc)
          from (
            select
              co.created_at as c_created,
              jsonb_build_object(
                'id', co.id,
                'post_id', co.post_id,
                'author_id', co.author_id,
                'author_name', co.author_name,
                'author_role', co.author_role,
                'content', co.content,
                'created_at', co.created_at
              ) as c
            from public.ytb_post_comments co
            where co.post_id = po.id
          ) cs
        ), '[]'::jsonb)
      ) as p
    from public.ytb_posts po
  ) feed;
  return jsonb_build_object('ok', true, 'posts', v_posts);
end;
$$;

-- 글 작성
create or replace function public.ytb_board_create_post(
  p_member_id text,
  p_pin text,
  p_content text,
  p_images jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare v_auth jsonb; v_id uuid; v_images jsonb; v_content text;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;
  if coalesce(v_auth->>'role', 'member') not in ('admin', 'member') then
    return jsonb_build_object('ok', false, 'error', '글쓰기 권한이 없습니다.');
  end if;

  v_content := coalesce(p_content, '');
  v_images  := case when p_images is null or jsonb_typeof(p_images) <> 'array' then '[]'::jsonb else p_images end;

  if btrim(v_content) = '' and jsonb_array_length(v_images) = 0 then
    return jsonb_build_object('ok', false, 'error', '내용이나 사진을 넣어 주세요.');
  end if;
  if jsonb_array_length(v_images) > 4 then
    return jsonb_build_object('ok', false, 'error', '사진은 최대 4장까지 올릴 수 있어요.');
  end if;
  if char_length(v_content) > 4000 then
    return jsonb_build_object('ok', false, 'error', '글은 4000자까지 쓸 수 있어요.');
  end if;

  insert into public.ytb_posts (author_id, author_name, author_role, content, images)
  values (v_auth->>'id', v_auth->>'name', v_auth->>'role', v_content, v_images)
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

-- 글 삭제 (본인 또는 운영진)
create or replace function public.ytb_board_delete_post(
  p_member_id text,
  p_pin text,
  p_post_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare v_auth jsonb; v_row public.ytb_posts%rowtype;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;

  select * into v_row from public.ytb_posts where id = p_post_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', '이미 삭제된 글이에요.');
  end if;
  if v_row.author_id <> (v_auth->>'id') and coalesce(v_auth->>'role', '') <> 'admin' then
    return jsonb_build_object('ok', false, 'error', '본인 글 또는 운영진만 삭제할 수 있어요.');
  end if;

  delete from public.ytb_posts where id = p_post_id;
  return jsonb_build_object('ok', true, 'images', coalesce(v_row.images, '[]'::jsonb));
end;
$$;

-- 공지 고정/해제 (운영진)
create or replace function public.ytb_board_pin_post(
  p_member_id text,
  p_pin text,
  p_post_id uuid,
  p_pinned boolean
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare v_auth jsonb;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;
  if coalesce(v_auth->>'role', '') <> 'admin' then
    return jsonb_build_object('ok', false, 'error', '운영진만 공지를 고정할 수 있어요.');
  end if;
  update public.ytb_posts set pinned = coalesce(p_pinned, false) where id = p_post_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', '게시글을 찾을 수 없습니다.');
  end if;
  return jsonb_build_object('ok', true, 'pinned', coalesce(p_pinned, false));
end;
$$;

-- 좋아요 토글
create or replace function public.ytb_board_toggle_like(
  p_member_id text,
  p_pin text,
  p_post_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare v_auth jsonb; v_likes jsonb;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;
  if coalesce(v_auth->>'role', 'member') not in ('admin', 'member') then
    return jsonb_build_object('ok', false, 'error', '좋아요 권한이 없습니다.');
  end if;

  update public.ytb_posts
     set likes = case
                   when coalesce(likes, '[]'::jsonb) ? (v_auth->>'id')
                     then coalesce(likes, '[]'::jsonb) - (v_auth->>'id')
                   else coalesce(likes, '[]'::jsonb) || to_jsonb(v_auth->>'id')
                 end
   where id = p_post_id
  returning likes into v_likes;

  if not found then
    return jsonb_build_object('ok', false, 'error', '게시글을 찾을 수 없습니다.');
  end if;
  return jsonb_build_object('ok', true, 'likes', v_likes);
end;
$$;

-- 댓글 추가
create or replace function public.ytb_board_add_comment(
  p_member_id text,
  p_pin text,
  p_post_id uuid,
  p_content text
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare v_auth jsonb; v_id uuid; v_content text;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;
  if coalesce(v_auth->>'role', 'member') not in ('admin', 'member') then
    return jsonb_build_object('ok', false, 'error', '댓글 권한이 없습니다.');
  end if;
  v_content := btrim(coalesce(p_content, ''));
  if v_content = '' then
    return jsonb_build_object('ok', false, 'error', '댓글 내용을 입력해 주세요.');
  end if;
  if char_length(v_content) > 500 then
    return jsonb_build_object('ok', false, 'error', '댓글은 500자까지 쓸 수 있어요.');
  end if;
  if not exists (select 1 from public.ytb_posts where id = p_post_id) then
    return jsonb_build_object('ok', false, 'error', '게시글을 찾을 수 없습니다.');
  end if;

  insert into public.ytb_post_comments (post_id, author_id, author_name, author_role, content)
  values (p_post_id, v_auth->>'id', v_auth->>'name', v_auth->>'role', v_content)
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

-- 댓글 삭제 (본인 또는 운영진)
create or replace function public.ytb_board_delete_comment(
  p_member_id text,
  p_pin text,
  p_comment_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare v_auth jsonb; v_row public.ytb_post_comments%rowtype;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;

  select * into v_row from public.ytb_post_comments where id = p_comment_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', '이미 삭제된 댓글이에요.');
  end if;
  if v_row.author_id <> (v_auth->>'id') and coalesce(v_auth->>'role', '') <> 'admin' then
    return jsonb_build_object('ok', false, 'error', '본인 댓글 또는 운영진만 삭제할 수 있어요.');
  end if;

  delete from public.ytb_post_comments where id = p_comment_id;
  return jsonb_build_object('ok', true);
end;
$$;

-- 5) 실행 권한 ----------------------------------------------------------
grant execute on function public.ytb_board_auth(text, text)                       to anon, authenticated;
grant execute on function public.ytb_board_list()                                  to anon, authenticated;
grant execute on function public.ytb_board_create_post(text, text, text, jsonb)    to anon, authenticated;
grant execute on function public.ytb_board_delete_post(text, text, uuid)           to anon, authenticated;
grant execute on function public.ytb_board_pin_post(text, text, uuid, boolean)     to anon, authenticated;
grant execute on function public.ytb_board_toggle_like(text, text, uuid)           to anon, authenticated;
grant execute on function public.ytb_board_add_comment(text, text, uuid, text)     to anon, authenticated;
grant execute on function public.ytb_board_delete_comment(text, text, uuid)        to anon, authenticated;
