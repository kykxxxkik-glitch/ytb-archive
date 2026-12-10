-- =========================================================
-- YTB 🏀 아카이브 v51 — 💬 게시판 새 글 전체 회원 푸시 알림 (Supabase brrxpeonsybhsygrvgnj)
-- 2026-12-10
-- 다시 실행해도 안전(idempotent)합니다.
--   1) ytb_save_push_sub: 운영진(admin) 전용 → 회원(member)·운영진 모두 허용 (viewer 제외)
--   2) ytb_get_all_push_subs(p_secret): 모든 회원·운영진의 구독 기기를 반환 (게시판 새 글 발송용)
-- =========================================================

-- 1) 구독 저장 — 회원도 본인 PIN으로 저장 가능 -------------------------
create or replace function public.ytb_save_push_sub(
  p_member_id text,
  p_pin text,
  p_endpoint text,
  p_p256dh text,
  p_auth text
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_pin text;
  v_role text;
begin
  select pin, role into v_pin, v_role from public.ytb_members where id = p_member_id;
  if not found or v_pin <> p_pin then
    return jsonb_build_object('ok', false, 'error', '인증 실패');
  end if;
  if v_role is null or v_role not in ('admin', 'member') then
    return jsonb_build_object('ok', false, 'error', '회원·운영진만 알림을 구독할 수 있습니다');
  end if;
  insert into public.ytb_push_subscriptions (member_id, endpoint, p256dh, auth, updated_at)
  values (p_member_id, p_endpoint, p_p256dh, p_auth, now())
  on conflict (endpoint) do update
    set member_id = excluded.member_id,
        p256dh = excluded.p256dh,
        auth = excluded.auth,
        updated_at = now();
  return jsonb_build_object('ok', true);
end;
$$;

-- 2) 전체 구독 조회 — 게시판 새 글 알림 발송용 (서버 비밀키 검증) ------
create or replace function public.ytb_get_all_push_subs(p_secret text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if p_secret <> 'ytb-push-sec-20261210' then
    return jsonb_build_object('ok', false, 'error', 'unauthorized');
  end if;
  return jsonb_build_object(
    'ok', true,
    'subs', coalesce((
      select jsonb_agg(jsonb_build_object(
        'member_id', s.member_id,
        'role', m.role,
        'endpoint', s.endpoint,
        'p256dh', s.p256dh,
        'auth', s.auth
      ))
      from public.ytb_push_subscriptions s
      join public.ytb_members m on m.id = s.member_id
    ), '[]'::jsonb)
  );
end;
$$;

grant execute on function public.ytb_save_push_sub(text, text, text, text, text) to anon, authenticated;
grant execute on function public.ytb_get_all_push_subs(text) to anon, authenticated;
