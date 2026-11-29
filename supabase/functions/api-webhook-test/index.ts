// api-webhook-test/index.ts — "Test Ping" on the Developer API page.
// Sends {"event":"ping"} to the webhook address the signed-in customer typed (or saved), and reports
// the HTTP status and time. Only public https host names are called; only accounts allowed to use the API.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

function safeHookUrl(u: unknown): string | null {
  try {
    const raw = String(u || "");
    const x = new URL(raw);
    const h = x.hostname.toLowerCase();
    if (x.protocol !== "https:" || !h.includes(".") || h === "localhost" || /^[0-9.]+$/.test(h) || h.includes(":")
      || h.endsWith(".local") || h.endsWith(".internal") || h.endsWith(".localhost") || raw.length > 500) return null;
    return x.toString();
  } catch { return null; }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const db = createClient(SUPABASE_URL, SERVICE_KEY);
    const { data: { user } } = await db.auth.getUser(token);
    if (!user) return json({ success: false, error: "Unauthorized" }, 401);
    const { data: allowed } = await db.rpc("api_access_allowed", { p_user: user.id });
    if (!allowed) return json({ success: false, error: "The Developer API is not available for this account." }, 403);

    const body = await req.json().catch(() => ({}));
    const { data: w } = await db.from("api_webhooks").select("webhook_url, signing_secret").eq("user_id", user.id).maybeSingle();
    let url = String(body?.url || "").trim();
    if (!url) url = w?.webhook_url || "";
    if (!url) return json({ success: false, error: "Enter a webhook URL first." }, 400);
    const target = safeHookUrl(url);
    if (!target) return json({ success: false, error: "The webhook URL must be a public https:// address." }, 400);

    const t0 = Date.now();
    const ts = Math.floor(Date.now() / 1000);
    const payload = JSON.stringify({ event: "ping", message: "PK Checker webhook test", sent_at: ts });
    const headers: Record<string, string> = { "Content-Type": "application/json", "X-PKChecker-Event": "ping", "User-Agent": "PKChecker-Webhook/1.0" };
    if (w?.signing_secret) {
      // Signed exactly like real deliveries, so the customer can test the verification too.
      const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(w.signing_secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
      const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${ts}.${payload}`));
      headers["X-PKChecker-Signature"] = `t=${ts},v1=${[...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, "0")).join("")}`;
    }
    try {
      const res = await fetch(target, { method: "POST", redirect: "manual", headers, body: payload, signal: AbortSignal.timeout(10000) });
      await res.body?.cancel();
      return json({ success: res.ok, status: res.status, ms: Date.now() - t0 });
    } catch (e) {
      return json({ success: false, status: 0, ms: Date.now() - t0, error: String(e).includes("Timeout") ? "No answer within 10 seconds." : "Could not reach the address." });
    }
  } catch (e) {
    console.error("api-webhook-test error", e);
    return json({ success: false, error: "Internal server error" }, 500);
  }
});
