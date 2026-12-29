-- =========================================================
-- YTB 🏀 아카이브 v84 — 📇 비상연락망 / 조직도 (Supabase brrxpeonsybhsygrvgnj)
-- 2026-12-29
-- 다시 실행해도 안전(idempotent)합니다.
--   · 비상연락망 원문은 public.ytb_contacts 한 행(id = 'main')에만 저장한다.
--   · 테이블은 RLS + anon/authenticated 권한 회수로 직접 접근을 막고,
--     PIN 검증을 거치는 security definer RPC 두 개로만 읽고 쓴다.
--   · 읽기는 PIN이 맞는 멤버·운영진만, 쓰기는 운영진(role = 'admin')만 허용한다.
--     게스트(viewer)는 PIN이 없으므로 두 RPC 모두 인증 실패로 차단된다.
-- =========================================================

-- 1) 비상연락망 저장 테이블 (비어 있는 상태로 생성) -------------------
create table if not exists public.ytb_contacts (
  id text primary key default 'main',
  content text not null default '',
  updated_at timestamptz not null default now(),
  updated_by text,
  updated_by_name text
);

alter table public.ytb_contacts enable row level security;
revoke all on public.ytb_contacts from anon, authenticated;

-- 2) 읽기 RPC — PIN 검증 후 'main' 행 반환 ----------------------------
create or replace function public.ytb_get_contacts(p_id text, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_pin text;
  v_row public.ytb_contacts%rowtype;
begin
  select pin into v_pin from public.ytb_members where id = p_id;
  if not found or p_pin is null or v_pin is distinct from p_pin then
    return jsonb_build_object('ok', false, 'error', '인증 실패');
  end if;

  select * into v_row from public.ytb_contacts where id = 'main';
  if not found then
    return jsonb_build_object(
      'ok', true,
      'content', '',
      'updatedAt', null,
      'updatedBy', null,
      'updatedByName', null
    );
  end if;

  return jsonb_build_object(
    'ok', true,
    'content', v_row.content,
    'updatedAt', v_row.updated_at,
    'updatedBy', v_row.updated_by,
    'updatedByName', v_row.updated_by_name
  );
end;
$function$;

-- 3) 쓰기 RPC — PIN + 운영진(admin) 검증 후 저장 (upsert) --------------
create or replace function public.ytb_save_contacts(p_admin_id text, p_admin_pin text, p_content text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_pin text;
  v_name text;
  v_role text;
begin
  select pin, name, coalesce(role, 'member') into v_pin, v_name, v_role
  from public.ytb_members where id = p_admin_id;
  if not found or p_admin_pin is null or v_pin is distinct from p_admin_pin then
    return jsonb_build_object('ok', false, 'error', '인증 실패');
  end if;
  if v_role <> 'admin' then
    return jsonb_build_object('ok', false, 'error', '운영진만 수정할 수 있어요.');
  end if;

  insert into public.ytb_contacts (id, content, updated_at, updated_by, updated_by_name)
  values ('main', coalesce(p_content, ''), now(), p_admin_id, v_name)
  on conflict (id) do update
    set content = excluded.content,
        updated_at = now(),
        updated_by = excluded.updated_by,
        updated_by_name = excluded.updated_by_name;

  return jsonb_build_object(
    'ok', true,
    'content', coalesce(p_content, ''),
    'updatedAt', now(),
    'updatedBy', p_admin_id,
    'updatedByName', v_name
  );
end;
$function$;

-- 4) 실행 권한 — anon key 클라이언트에서 호출하되 내부에서 PIN 검증 -----
revoke all on function public.ytb_get_contacts(text, text) from public;
revoke all on function public.ytb_save_contacts(text, text, text) from public;
grant execute on function public.ytb_get_contacts(text, text) to anon, authenticated;
grant execute on function public.ytb_save_contacts(text, text, text) to anon, authenticated;
