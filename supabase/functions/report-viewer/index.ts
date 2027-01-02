// Report viewer: a one-time link to TurniScan's Live Report Viewer for one of the customer's
// completed checks (POST /v1/viewer/{file_id}). The API key never leaves the server; the browser only
// gets a short-lived link that is spent on first open and is shown in an iframe on pkchecker.com.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const TURNISCAN_API_KEY = Deno.env.get("TURNISCAN_API_KEY")!;
const TURNISCAN_BASE = "https://turniscan.com/v1";
// Pages allowed to show the viewer in an iframe.
const FRAME_ORIGINS = ["https://pkchecker.com", "https://www.pkchecker.com"];

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
// code: the reason the page shows (not_found, not_ready, expired, failed).
const out = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return out(405, { error: "Method not allowed" });
  try {
    const token = (req.headers.get("Authorization") || "").replace("Bearer ", "");
    if (!token) return out(401, { error: "Unauthorized" });
    const db = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
    // Internal check (internal secret only, from the database): a link for any order, as the admin gets.
    const sent = req.headers.get("x-internal-secret") ?? "";
    let internal = false;
    if (sent) {
      const { data: expected } = await db.rpc("get_internal_cron_secret");
      internal = !!expected && sent === expected;
      if (!internal) return out(403, { error: "Forbidden" });
    }
    let user: { id: string } | null = null;
    if (!internal) {
      const { data: { user: u }, error: authErr } = await db.auth.getUser(token);
      if (authErr || !u) return out(401, { error: "Unauthorized" });
      user = u;
    }

    let orderId = "";
    try { orderId = String((await req.json()).order_id || ""); } catch { /* no body */ }
    if (!orderId) return out(400, { error: "Missing order_id" });

    const { data: profile } = internal ? { data: { role: "admin" } } : await db.from("profiles").select("role").eq("id", user!.id).maybeSingle();
    const q = db.from("orders").select("id, user_id, status, external_order_id, purged_at, display_id").eq("id", orderId);
    if (profile?.role !== "admin") q.eq("user_id", user!.id);
    const { data: o } = await q.maybeSingle();
    if (!o) return out(404, { error: "Order not found", code: "not_found" });
    if (o.status !== "completed" || !o.external_order_id) return out(409, { error: "Report not ready", code: "not_ready" });
    if (o.purged_at) return out(410, { error: "Report deleted", code: "expired" });

    // Shown as "Student ID" in the viewer's details panel: the customer's code, never the name or email.
    const { data: prof } = await db.from("users_profile").select("pk_number").eq("user_id", o.user_id).maybeSingle();
    const endUser = prof?.pk_number != null ? "PK" + String(prof.pk_number).padStart(3, "0") : "";

    const res = await fetch(`${TURNISCAN_BASE}/viewer/${encodeURIComponent(o.external_order_id)}`, {
      method: "POST",
      headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        expires_in: 120,          // opened right away by the page that asked for it
        session_ttl: 7200,        // the viewer keeps working 2 hours after it opens
        single_use: true,
        frame_ancestors: FRAME_ORIGINS,
        ...(endUser ? { end_user: endUser } : {}),
      }),
      signal: AbortSignal.timeout(30000),
    });
    const text = await res.text();
    let body: any = {}; try { body = JSON.parse(text); } catch { /* not JSON */ }
    const url = body?.link?.url || body?.url;
    if (res.ok && url) return out(200, { url, expires_at: body?.link?.expires_at || null });

    console.error("viewer link failed", orderId, res.status, text.slice(0, 300));
    // The file is gone at TurniScan (deleted, or its 24 hours are over).
    if (res.status === 404 || res.status === 410 || body?.error === "SCAN_NOT_FOUND") return out(410, { error: "Report deleted", code: "expired" });
    if (body?.error === "REPORT_NOT_READY") return out(409, { error: "Report not ready", code: "not_ready" });
    return out(502, { error: "Viewer unavailable", code: "failed" });
  } catch (e) {
    console.error("report-viewer", String(e));
    return out(500, { error: "Viewer unavailable", code: "failed" });
  }
});
