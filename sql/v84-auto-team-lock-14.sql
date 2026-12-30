-- =========================================================
-- YTB 🏀 아카이브 v84 — 자동 팀 확정(출석 마감) 2규칙
-- Supabase 프로젝트: brrxpeonsybhsygrvgnj · 2026-12-30
--
-- v80의 public.ytb_toggle_my_att_date 를 확장한 스크립트입니다.
-- 이미 적용돼 있어도 다시 실행하면 안전(idempotent)합니다.
--
--  v84 규칙 (운영진 role = 'admin' 은 예외 없이 계속 변경 가능, 자동 잠금 해제는 운영진만):
--   A) 인원 마감 — 일요일·평일 공휴일(토요일 제외)에 출석 14명 정원 도달 시 자동 팀 확정
--      · 일반 회원은 이미 14명 이상이면 서버에서 거부
--      · 이번 체크인 결과 14명 이상이 되면 teamsLocked=true, teamsLockedBy='auto14',
--        teamsLockedAt=UTC 현재 시각 을 함께 기록
--   B) 시간 마감 — 모든 경기일(토요일·일요일·평일 공휴일)의 투표 마감 시각
--      (경기 전날 12:00 KST)이 지나면 일반 회원은 서버에서 거부
--      · 메시지: 투표 시간이 마감되어 팀 확정(출석 마감)됐어요. 해제는 운영진에게 요청해 주세요.
--   · 운영진이 한 번 해제하면 rec.autoLockDisabled = true 가 되고,
--     그 날짜에는 A·B 자동 잠금을 다시 적용하지 않는다.
--   · 기존 수동 확정(teamsLocked = 'true') 거부, p_id/p_pin 검증,
--     on conflict (date) do update 구조는 v80과 동일하다.
--
-- 실행 방법: Supabase 대시보드 → SQL Editor 에 이 파일 전체를 붙여넣고 Run (1회)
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
  v_dow integer;
  v_holiday boolean;
  v_game_day boolean;
  v_auto14_date boolean;
  v_auto_disabled boolean;
  v_cnt integer;
  v_deadline timestamptz;
begin
  select pin, coalesce(role, 'member') into v_pin, v_role from public.ytb_members where id = p_id;
  if not found or v_pin <> p_pin then
    return jsonb_build_object('ok', false, 'error', '인증 실패');
  end if;

  select data into v_rec from public.ytb_records where date = p_date;

  -- 날짜 판정 — 0 = 일요일 … 6 = 토요일. 공휴일 배열은 index.html KR_HOLIDAYS(2026~2028)와 동일하다
  v_dow := extract(dow from p_date::date)::int;
  v_holiday := p_date = any (array[
    -- 2026
    '2026-01-01', '2026-02-16', '2026-02-17', '2026-02-18', '2026-03-01', '2026-03-02', '2026-05-01', '2026-05-05',
    '2026-05-24', '2026-05-25', '2026-06-03', '2026-06-06', '2026-07-17', '2026-08-15', '2026-08-17', '2026-09-24',
    '2026-09-25', '2026-09-26', '2026-10-03', '2026-10-05', '2026-10-09', '2026-12-25',
    -- 2027
    '2027-01-01', '2027-02-06', '2027-02-07', '2027-02-08', '2027-02-09', '2027-03-01', '2027-05-01', '2027-05-03',
    '2027-05-05', '2027-05-13', '2027-06-06', '2027-07-17', '2027-07-19', '2027-08-15', '2027-08-16', '2027-09-14',
    '2027-09-15', '2027-09-16', '2027-10-03', '2027-10-04', '2027-10-09', '2027-10-11', '2027-12-25', '2027-12-27',
    -- 2028
    '2028-01-01', '2028-01-26', '2028-01-27', '2028-01-28', '2028-03-01', '2028-04-12', '2028-05-01', '2028-05-02',
    '2028-05-05', '2028-06-06', '2028-07-17', '2028-08-15', '2028-10-02', '2028-10-03', '2028-10-04', '2028-10-05',
    '2028-10-09', '2028-12-25'
  ]::text[]);
  v_auto14_date := (v_dow <> 6) and (v_dow = 0 or v_holiday);   -- 인원 마감 대상: 일요일·평일 공휴일 (토요일 제외)
  v_game_day := (v_dow in (0, 6)) or v_holiday;                 -- 경기일: 토요일·일요일·평일 공휴일
  v_auto_disabled := v_rec is not null and coalesce(v_rec->>'autoLockDisabled', 'false') = 'true';
  v_cnt := case when v_rec is null then 0 else jsonb_array_length(coalesce(v_rec->'attIds', '[]'::jsonb)) end;
  -- 투표 마감 시각 = 경기 전날 12:00 KST (index.html getVoteDeadlineForDate 와 동일)
  v_deadline := (((p_date::date - 1)::timestamp + interval '12 hours') at time zone 'Asia/Seoul');

  -- v80: 팀 편성이 확정된 날짜는 일반 회원의 출석·불참 변경을 서버에서도 잠근다 (운영진은 계속 수정 가능)
  if v_role <> 'admin' and v_rec is not null and v_rec->>'teamsLocked' = 'true' then
    return jsonb_build_object('ok', false, 'error', '팀 편성이 확정되어 출석·불참을 변경할 수 없어요.');
  end if;

  -- v84: 자동 잠금 (운영진이 해제한 날짜 autoLockDisabled = 'true' 에는 적용하지 않는다)
  if v_role <> 'admin' and not v_auto_disabled then
    -- (A) 인원 마감 — 토요일 제외, 일요일·평일 공휴일에 이미 14명 이상
    if v_auto14_date and v_cnt >= 14 then
      return jsonb_build_object('ok', false, 'error', '14명 정원으로 팀 확정(마감)되어 변경할 수 없어요. 해제는 운영진만 가능.');
    end if;
    -- (B) 시간 마감 — 모든 경기일(토요일 포함), 투표 마감(경기 전날 12:00 KST) 이후
    if v_game_day and now() >= v_deadline then
      return jsonb_build_object('ok', false, 'error', '투표 시간이 마감되어 팀 확정(출석 마감)됐어요. 해제는 운영진에게 요청해 주세요.');
    end if;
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

  -- v84 (A): 이번 요청 결과 14명 이상이 되면 자동 팀 확정을 기록한다
  if v_auto14_date and not v_auto_disabled and jsonb_array_length(v_arr) >= 14 then
    v_rec := jsonb_set(v_rec, '{teamsLocked}', 'true'::jsonb, true);
    v_rec := jsonb_set(v_rec, '{teamsLockedBy}', to_jsonb('auto14'::text), true);
    v_rec := jsonb_set(v_rec, '{teamsLockedAt}', to_jsonb(to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), true);
  end if;

  insert into public.ytb_records (date, data, locked, updated_at, updated_by)
  values (p_date, v_rec, false, now(), p_id)
  on conflict (date) do update set data = excluded.data, updated_at = now(), updated_by = excluded.updated_by;

  return jsonb_build_object('ok', true, 'attIds', v_arr);
end;
$function$;
