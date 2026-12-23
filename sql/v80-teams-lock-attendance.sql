-- =========================================================
-- YTB 🏀 아카이브 v80 — 🔒 팀 확정 시 일반 회원 출석·불참 잠금 (Supabase brrxpeonsybhsygrvgnj)
-- 2026-12-23
-- 이미 적용된 스크립트입니다. 다시 실행해도 안전(idempotent)합니다.
--   · 팀 확정(ytb_records.data->>'teamsLocked' = 'true')된 날짜는
--     일반 회원(role <> 'admin')의 출석 추가·불참 취소를 서버에서 거부한다.
--   · 운영진(role = 'admin')은 기존처럼 RPC로도 변경할 수 있다.
--   · 팀 미확정 날짜, 기록이 없는 날짜, 잘못된 PIN 처리는 기존과 동일하다.
-- =========================================================

create or replace function public.ytb_toggle_my_att_date(p_id text, p_pin text, p_date text, p_att boolean)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_pin text;
  v_role text;
  v_rec jsonb;
  v_arr jsonb;
begin
  select pin, coalesce(role, 'member') into v_pin, v_role from public.ytb_members where id = p_id;
  if not found or v_pin <> p_pin then
    return jsonb_build_object('ok', false, 'error', '인증 실패');
  end if;

  select data into v_rec from public.ytb_records where date = p_date;

  -- v80: 팀 편성이 확정된 날짜는 일반 회원의 출석·불참 변경을 서버에서도 잠근다 (운영진은 계속 수정 가능)
  if v_role <> 'admin' and v_rec is not null and v_rec->>'teamsLocked' = 'true' then
    return jsonb_build_object('ok', false, 'error', '팀 편성이 확정되어 출석·불참을 변경할 수 없어요.');
  end if;

  if v_rec is null then
    v_rec := jsonb_build_object(
      'date', p_date,
      'rounds', 3,
      'seeds', jsonb_build_object('A', 0, 'B', 1, 'C', 2),
      'matches', '{}'::jsonb,
      'finals', jsonb_build_object('sf', jsonb_build_array('', ''), 'f', jsonb_build_array('', '')),
      'stats', '{}'::jsonb,
      'matchStats', '{}'::jsonb,
      'attIds', '[]'::jsonb
    );
  end if;

  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_arr
  from jsonb_array_elements_text(coalesce(v_rec->'attIds', '[]'::jsonb)) as x
  where x <> p_id;

  if p_att then
    v_arr := v_arr || to_jsonb(p_id);
  end if;

  v_rec := jsonb_set(v_rec, '{attIds}', v_arr, true);

  insert into public.ytb_records (date, data, locked, updated_at, updated_by)
  values (p_date, v_rec, false, now(), p_id)
  on conflict (date) do update set data = excluded.data, updated_at = now(), updated_by = excluded.updated_by;

  return jsonb_build_object('ok', true, 'attIds', v_arr);
end;
$function$;
