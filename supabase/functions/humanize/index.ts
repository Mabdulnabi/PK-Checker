// AI Humanizer: takes the customer's text, charges it (hz_start), and sends it to TurniScan /v1/humanize.
// The TurniScan call runs in the background (it can take minutes); the page follows the run in hz_runs.
// A failed run is refunded by hz_finish.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const TURNISCAN_API_KEY = Deno.env.get("TURNISCAN_API_KEY")!;
const TURNISCAN_BASE = "https://turniscan.com/v1";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

const countWords = (t: string) => (t.trim().match(/\S+/g) || []).length;

// TurniScan errors worth one more try after a short wait.
const RETRY = new Set(["HUMANIZER_BUSY", "RATE_LIMITED", "HUMANIZER_UNAVAILABLE"]);

async function callTurniscan(text: string): Promise<{ ok: boolean; output?: string; outWords?: number; id?: string; error?: string }> {
  for (let attempt = 0; attempt < 2; attempt++) {
    let res: Response;
    try {
      res = await fetch(`${TURNISCAN_BASE}/humanize`, {
        method: "POST",
        headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}`, "Content-Type": "application/json" },
        body: JSON.stringify({ text }),
        signal: AbortSignal.timeout(300_000),
      });
    } catch (e) {
      return { ok: false, error: (e as Error)?.name === "TimeoutError" ? "HUMANIZER_TIMEOUT" : "NETWORK_ERROR" };
    }
    const body = await res.json().catch(() => null) as Record<string, unknown> | null;
    if (res.ok && body?.success && typeof body.output === "string" && body.output.trim()) {
      return { ok: true, output: body.output, outWords: Number(body.output_words) || countWords(body.output), id: String(body.id || "") };
    }
    const code = String(body?.error || `HTTP_${res.status}`);
    if (attempt === 0 && RETRY.has(code)) { await new Promise((r) => setTimeout(r, 20_000)); continue; }
    console.error("humanize failed", res.status, code, body?.message);
    return { ok: false, error: code, id: body?.id ? String(body.id) : undefined };
  }
  return { ok: false, error: "FAILED" };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "METHOD_NOT_ALLOWED" }, 405);

  const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, { auth: { persistSession: false } });
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  const { data: auth } = await admin.auth.getUser(token);
  const user = auth?.user;
  if (!user) return json({ error: "UNAUTHORIZED" }, 401);

  // Beta: test accounts only, until hz_settings.is_public is turned on.
  const { data: cfg } = await admin.from("hz_settings").select("is_public").eq("id", 1).maybeSingle();
  if (!cfg?.is_public) {
    const { data: tester } = await admin.from("tester_accounts").select("user_id").eq("user_id", user.id).maybeSingle();
    if (!tester) return json({ error: "NOT_AVAILABLE" }, 403);
  }

  const body = await req.json().catch(() => ({})) as { text?: unknown; kind?: unknown; title?: unknown; skip_free?: unknown };
  const text = typeof body.text === "string" ? body.text.replace(/\r\n/g, "\n").trim() : "";
  if (!text) return json({ error: "EMPTY_TEXT" }, 400);
  if (text.length > 100_000) return json({ error: "TEXT_TOO_LONG" }, 400);
  const kind = body.kind === "doc" || body.kind === "studio" ? body.kind : "text";
  const title = typeof body.title === "string" ? body.title.slice(0, 200) : null;
  const words = countWords(text);

  // skip_free: the customer keeps the free trial and pays this run from their words.
  const { data: start, error } = await admin.rpc("hz_start", { p_user: user.id, p_words: words, p_text: text, p_kind: kind, p_title: title, p_skip_free: body.skip_free === true });
  if (error) { console.error("hz_start", error.message); return json({ error: "SERVER_ERROR" }, 500); }
  if (start?.error) return json(start, start.error === "RUN_IN_PROGRESS" ? 429 : 400);

  const runId = start.run_id as string;
  const work = (async () => {
    const r = await callTurniscan(text);
    const { error: e2 } = await admin.rpc("hz_finish", {
      p_run: runId, p_ok: r.ok, p_output: r.output ?? null, p_out_words: r.outWords ?? null,
      p_provider_id: r.id ?? null, p_error: r.error ?? null,
    });
    if (e2) console.error("hz_finish", runId, e2.message);
  })();
  // deno-lint-ignore no-explicit-any
  const rt = (globalThis as any).EdgeRuntime;
  if (rt?.waitUntil) rt.waitUntil(work); else await work;

  return json({ run_id: runId, charge: start.charge, words, slots: start.slots ?? 0 });
});
