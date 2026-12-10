-- =========================================================
-- YTB 🏀 아카이브 v41 — 💬 게시판 글·댓글 수정 (Supabase brrxpeonsybhsygrvgnj)
-- 2026-12-10
-- v40-board.sql 이후에 실행한다. 다시 실행해도 안전(idempotent)합니다.
--   · 수정 권한: 작성자 본인만 (운영진도 타인 글·댓글 수정 불가)
--   · 삭제 권한: 작성자 본인 또는 운영진(admin) — v40과 동일, 변경 없음
-- =========================================================

-- 1) 수정 시각 컬럼 -----------------------------------------------------
alter table public.ytb_posts         add column if not exists updated_at timestamptz;
alter table public.ytb_post_comments add column if not exists updated_at timestamptz;

-- 2) 목록 RPC — updated_at 함께 반환 ------------------------------------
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
        'updated_at', po.updated_at,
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
                'created_at', co.created_at,
                'updated_at', co.updated_at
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

-- 3) 글 수정 (작성자 본인만) --------------------------------------------
create or replace function public.ytb_board_update_post(
  p_member_id text,
  p_pin text,
  p_post_id uuid,
  p_content text,
  p_images jsonb default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_auth jsonb;
  v_row  public.ytb_posts%rowtype;
  v_content text;
  v_images jsonb;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;

  select * into v_row from public.ytb_posts where id = p_post_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', '이미 삭제된 글이에요.');
  end if;

  -- 운영진이라도 타인 글은 수정할 수 없다.
  if v_row.author_id <> (v_auth->>'id') then
    return jsonb_build_object('ok', false, 'error', '본인 글만 수정할 수 있습니다.');
  end if;

  v_content := coalesce(p_content, '');
  if p_images is null then
    v_images := coalesce(v_row.images, '[]'::jsonb);
  elsif jsonb_typeof(p_images) <> 'array' then
    v_images := coalesce(v_row.images, '[]'::jsonb);
  else
    v_images := p_images;
  end if;

  if btrim(v_content) = '' and jsonb_array_length(v_images) = 0 then
    return jsonb_build_object('ok', false, 'error', '내용이나 사진을 넣어 주세요.');
  end if;
  if jsonb_array_length(v_images) > 4 then
    return jsonb_build_object('ok', false, 'error', '사진은 최대 4장까지 올릴 수 있어요.');
  end if;
  if char_length(v_content) > 4000 then
    return jsonb_build_object('ok', false, 'error', '글은 4000자까지 쓸 수 있어요.');
  end if;

  update public.ytb_posts
     set content = v_content,
         images = v_images,
         updated_at = now()
   where id = p_post_id;

  return jsonb_build_object('ok', true, 'id', p_post_id, 'content', v_content, 'images', v_images);
end;
$$;

-- 4) 댓글 수정 (작성자 본인만) ------------------------------------------
create or replace function public.ytb_board_update_comment(
  p_member_id text,
  p_pin text,
  p_comment_id uuid,
  p_content text
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_auth jsonb;
  v_row  public.ytb_post_comments%rowtype;
  v_content text;
begin
  v_auth := public.ytb_board_auth(p_member_id, p_pin);
  if not (v_auth->>'ok')::boolean then return v_auth; end if;

  select * into v_row from public.ytb_post_comments where id = p_comment_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', '이미 삭제된 댓글이에요.');
  end if;

  -- 운영진이라도 타인 댓글은 수정할 수 없다.
  if v_row.author_id <> (v_auth->>'id') then
    return jsonb_build_object('ok', false, 'error', '본인 댓글만 수정할 수 있습니다.');
  end if;

  v_content := btrim(coalesce(p_content, ''));
  if v_content = '' then
    return jsonb_build_object('ok', false, 'error', '댓글 내용을 입력해 주세요.');
  end if;
  if char_length(v_content) > 500 then
    return jsonb_build_object('ok', false, 'error', '댓글은 500자까지 쓸 수 있어요.');
  end if;

  update public.ytb_post_comments
     set content = v_content,
         updated_at = now()
   where id = p_comment_id;

  return jsonb_build_object('ok', true, 'id', p_comment_id, 'content', v_content);
end;
$$;

-- 5) 실행 권한 ----------------------------------------------------------
grant execute on function public.ytb_board_list()                                    to anon, authenticated;
grant execute on function public.ytb_board_update_post(text, text, uuid, text, jsonb) to anon, authenticated;
grant execute on function public.ytb_board_update_comment(text, text, uuid, text)     to anon, authenticated;

-- 6) 기존 삭제 RPC 확인용(변경 없음, v40 그대로) -------------------------
--   ytb_board_delete_post     : 본인 또는 admin 삭제 가능
--   ytb_board_delete_comment  : 본인 또는 admin 삭제 가능
