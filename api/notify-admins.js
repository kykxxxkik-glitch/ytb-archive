const webpush = require('web-push');

const SB_URL = 'https://brrxpeonsybhsygrvgnj.supabase.co';
const SB_KEY = 'sb_publishable_4x0FdWuvX3d0S4s2IqzblA_vDYZIH5l';

module.exports = async function handler(req, res) {
  if (req.method !== 'POST') {
    res.status(405).json({ ok: false, error: 'Method not allowed' });
    return;
  }

  const pubKey = process.env.VAPID_PUBLIC_KEY;
  const privKey = process.env.VAPID_PRIVATE_KEY;
  const sec = process.env.PUSH_API_SECRET || 'ytb-push-sec-20261210';

  const reqBody = req.body || {};
  const sbPost = (fnName, payload) => fetch(`${SB_URL}/rest/v1/rpc/${fnName}`, {
    method: 'POST',
    headers: { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(payload || {})
  }).then(r => r.json()).catch(() => ({}));

  // v69: 운영진 전용 알림 구독 현황 — member_id별 기기 수 집계만 반환(endpoint·키 미포함)
  if (reqBody.action === 'list_subscribers') {
    const actorId = reqBody.actorId || '';
    const actorPin = reqBody.actorPin != null ? String(reqBody.actorPin) : '';
    if (!actorId || !actorPin) {
      res.status(403).json({ ok: false, error: '운영진만 볼 수 있어요' });
      return;
    }
    const login = await sbPost('ytb_login', { p_id: actorId, p_pin: actorPin });
    if (!login || !login.ok || !login.user || login.user.role !== 'admin') {
      res.status(403).json({ ok: false, error: '운영진만 볼 수 있어요' });
      return;
    }
    const data = await sbPost('ytb_get_all_push_subs', { p_secret: sec });
    if (!data || !data.ok) {
      res.status(500).json({ ok: false, error: '구독 현황을 불러오지 못했어요' });
      return;
    }
    const byMember = {};
    let totalSubs = 0;
    (Array.isArray(data.subs) ? data.subs : []).forEach(s => {
      if (!s || !s.member_id) return;
      totalSubs++;
      byMember[s.member_id] = (byMember[s.member_id] || 0) + 1;
    });
    res.status(200).json({ ok: true, totalSubs, totalMembers: Object.keys(byMember).length, byMember });
    return;
  }

  if (!pubKey || !privKey) {
    res.status(500).json({ ok: false, error: 'VAPID keys not configured' });
    return;
  }

  webpush.setVapidDetails('mailto:kykxxxkik@gmail.com', pubKey, privKey);

  const { actorName, targetName, date, dateKey, action, endpoint, actorId, preview, targetMemberId, timeRange, place } = reqBody;
  if (action === 'unsubscribe' && endpoint) {
    await fetch(`${SB_URL}/rest/v1/rpc/ytb_prune_push_sub`, {
      method: 'POST',
      headers: { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_secret: sec, p_endpoint: endpoint })
    }).catch(() => {});
    res.status(200).json({ ok: true, unsubscribed: true });
    return;
  }
  let title = 'YTB 🏀 출석 알림';
  let body = `${date || ''} 출석 현황이 변경됐어요.`;
  if (action === 'attend') {
    body = `${targetName || actorName || '회원'}님이 ${date} 참석으로 체크했어요.`;
  } else if (action === 'cancel') {
    body = `${targetName || actorName || '회원'}님이 ${date} 참석을 취소(불참)했어요.`;
  } else if (action === 'reset') {
    body = `${actorName || '운영진'}님이 ${date} 출석·기록을 초기화했어요.`;
  } else if (action === 'guest_add') {
    body = `${actorName || '운영진'}님이 ${date} 게스트(${targetName})를 추가했어요.`;
  } else if (action === 'deadline_1h') {
    title = '⏰ YTB 투표 마감 1시간 전';
    body = `${date} 경기 투표 마감까지 1시간 남았습니다! 아직 참석 여부를 체크해 주세요.${targetName ? ` (${targetName})` : ''}`;
  } else if (action === 'deadline_24h') {
    title = '⏰ YTB 투표 마감 24시간 전';
    body = `${date} 경기 투표 마감까지 24시간 남았습니다! 아직 참석 여부를 체크해 주세요.${targetName ? ` (${targetName})` : ''}`;
  } else if (action === 'board_post') {
    // v51: 게시판 새 글 → 전체 회원·운영진
    title = `💬 YTB 새 글 · ${actorName || '회원'}`;
    body = `${preview || '새 게시글이 올라왔어요.'}`;
  } else if (action === 'game_day') {
    // v64: 경기일 아침 6시 알림 → 그날 참석자에게만(테스트 시 targetMemberId 지정)
    title = 'YTB 🏀 ARCHIVE';
    body = '♡즐거운 농구하는 날♡';
  } else if (action === 'schedule_confirm') {
    // v83: 출석 체크 탭 날짜별 경기 시간·장소 확정 알림 → 확정한 운영진 본인 기기를 뺀 전체 회원
    title = '📅 YTB 일정 확정';
    body = `${date || dateKey || ''} ${timeRange || ''} · ${place || ''}`.trim();
  }

  const isDeadline = action === 'deadline_1h' || action === 'deadline_24h';
  const isBroadcast = action === 'board_post' || isDeadline || action === 'game_day' || action === 'schedule_confirm';

  try {
    const rpcName = isBroadcast ? 'ytb_get_all_push_subs' : 'ytb_get_admin_push_subs';
    const rpcRes = await fetch(`${SB_URL}/rest/v1/rpc/${rpcName}`, {
      method: 'POST',
      headers: {
        apikey: SB_KEY,
        Authorization: `Bearer ${SB_KEY}`,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify({ p_secret: sec })
    });
    const rpcJson = await rpcRes.json();
    const allSubs = (rpcJson && rpcJson.subs) || [];

    // 해당 날짜의 참석자(attIds) 집합 조회 — 날짜/레코드가 없으면 null
    const fetchAttSet = async dk => {
      if (!dk) return null;
      try {
        const viewRes = await fetch(`${SB_URL}/rest/v1/rpc/ytb_guest_view`, {
          method: 'POST',
          headers: {
            apikey: SB_KEY,
            Authorization: `Bearer ${SB_KEY}`,
            'Content-Type': 'application/json'
          },
          body: JSON.stringify({})
        });
        const viewJson = await viewRes.json();
        const rec = viewJson && viewJson.records && viewJson.records[dk];
        if (!rec) return null;
        return new Set(Array.isArray(rec.attIds) ? rec.attIds : []);
      } catch (_) {
        return null;
      }
    };

    let subs = allSubs;
    if (targetMemberId) {
      // 테스트·지정 발송: 해당 멤버 기기에만
      subs = allSubs.filter(s => s && s.member_id === targetMemberId);
    } else if (action === 'board_post' && actorId) {
      // 게시판 새 글: 작성자 본인 기기는 제외
      subs = allSubs.filter(s => s && s.member_id !== actorId);
    } else if (action === 'schedule_confirm' && actorId) {
      // v83: 일정 확정: 확정한 운영진 본인 기기는 제외하고 나머지 멤버(및 다른 운영진)에게
      subs = allSubs.filter(s => s && s.member_id !== actorId);
    } else if (isDeadline && dateKey) {
      // 마감 알림: 해당 날짜 투표에서 이미 참석(attIds)한 회원은 제외
      const attSet = (await fetchAttSet(dateKey)) || new Set();
      subs = allSubs.filter(s => s && !attSet.has(s.member_id));
    } else if (action === 'game_day') {
      // v64: 경기일 아침 6시 알림 → 그날 참석자(attIds)에게만
      // 날짜나 레코드가 없으면 아무에게도 보내지 않는다(전체 오발송 방지)
      const attSet = await fetchAttSet(dateKey);
      subs = attSet ? allSubs.filter(s => s && attSet.has(s.member_id)) : [];
    }

    const payload = JSON.stringify({ title, body, url: 'https://ytb-archive.vercel.app/' });
    let sent = 0;
    await Promise.all(subs.map(async s => {
      try {
        await webpush.sendNotification({
          endpoint: s.endpoint,
          keys: { p256dh: s.p256dh, auth: s.auth }
        }, payload);
        sent++;
      } catch (err) {
        if (err && (err.statusCode === 404 || err.statusCode === 410)) {
          await fetch(`${SB_URL}/rest/v1/rpc/ytb_prune_push_sub`, {
            method: 'POST',
            headers: { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}`, 'Content-Type': 'application/json' },
            body: JSON.stringify({ p_secret: sec, p_endpoint: s.endpoint })
          }).catch(() => {});
        }
      }
    }));

    res.status(200).json({ ok: true, sent, total: subs.length });
  } catch (e) {
    res.status(500).json({ ok: false, error: e.message });
  }
};
