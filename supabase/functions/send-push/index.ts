// Supabase Edge Function: send-push
// 정해진 시각(pg_cron)에 호출되면, 보낼 대상을 SQL(push_targets)로 고르고 웹 푸시를 보낸다.
// 호출: POST { "kind": "comeback" | "league" }  + 헤더 x-cron-secret: <PUSH_CRON_SECRET>
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const CRON_SECRET = Deno.env.get("PUSH_CRON_SECRET") ?? "";
const VAPID_PUBLIC = Deno.env.get("VAPID_PUBLIC_KEY") ?? "";
const VAPID_PRIVATE = Deno.env.get("VAPID_PRIVATE_KEY") ?? "";
const VAPID_SUBJECT = Deno.env.get("VAPID_SUBJECT") ?? "mailto:admin@example.com";

const COMEBACK = [
  { title: "📅 오늘의 일일 미션이 기다려요!", body: "접속하면 연속 접속 보상도 받아요. 미션을 전부 깨면 완료 보너스까지!" },
  { title: "💰 방치수입이 쌓여 있어요", body: "들어와서 수확해가세요. 검 배틀 횟수도 충전되어 있어요." },
  { title: "🏟️ 이번 주 리그가 진행 중이에요", body: "검 배틀로 승점을 올려서 우리 팀 1위에 도전해보세요!" },
];
const LEAGUE = [
  { title: "🏟️ 지난주 리그 결과가 나왔어요!", body: "랭킹 → 주간 리그에서 순위 보상을 받아가세요." },
];
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ ok: false, err: "method" }, 405);
  if (!CRON_SECRET || req.headers.get("x-cron-secret") !== CRON_SECRET) return json({ ok: false, err: "auth" }, 401);
  if (!VAPID_PUBLIC || !VAPID_PRIVATE) return json({ ok: false, err: "vapid_not_set" }, 500);

  let kind = "";
  try { kind = String((await req.json()).kind || ""); } catch (_) { /* 아래에서 걸러진다 */ }
  if (kind !== "comeback" && kind !== "league") return json({ ok: false, err: "kind" }, 400);

  webpush.setVapidDetails(VAPID_SUBJECT, VAPID_PUBLIC, VAPID_PRIVATE);
  const sb = createClient(SUPABASE_URL, SERVICE_KEY, { auth: { persistSession: false } });
  const { data, error } = await sb.rpc("push_targets", { p_kind: kind });
  if (error) return json({ ok: false, err: "targets", detail: error.message }, 500);

  const pool = kind === "league" ? LEAGUE : COMEBACK;
  // 날짜마다 문구가 돌아가게 (매일 같은 문구면 무시하기 쉬움)
  const msg = pool[Math.floor(Date.now() / 86400000) % pool.length];
  const payload = JSON.stringify({ ...msg, tag: "lr-" + kind, url: "./" });

  const rows = (data ?? []) as { endpoint: string; p256dh: string; auth: string }[];
  const sent: string[] = [], failed: string[] = [], gone: string[] = [];
  for (let i = 0; i < rows.length; i += 20) {
    await Promise.all(rows.slice(i, i + 20).map(async (r) => {
      try {
        await webpush.sendNotification(
          { endpoint: r.endpoint, keys: { p256dh: r.p256dh, auth: r.auth } },
          payload,
          { TTL: 6 * 3600, urgency: "normal" },
        );
        sent.push(r.endpoint);
      } catch (e) {
        const code = (e as { statusCode?: number }).statusCode;
        if (code === 404 || code === 410) gone.push(r.endpoint); // 해지/만료된 기기는 지운다
        else failed.push(r.endpoint);
      }
    }));
  }
  await sb.rpc("push_mark", { p_sent: sent, p_failed: failed, p_gone: gone });
  return json({ ok: true, kind, targets: rows.length, sent: sent.length, failed: failed.length, removed: gone.length });
});
