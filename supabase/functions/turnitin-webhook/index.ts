import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { getDocumentProxy, extractText } from "npm:unpdf@1";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const TURNISCAN_API_KEY = Deno.env.get("TURNISCAN_API_KEY")!;
const TURNISCAN_BASE = "https://turniscan.com/v1";

// TurniScan does not sign webhooks, so the payload is never trusted on its own.
// Every status change is re-read from GET /v1/scan/status with our API key,
// and the order is only updated when its external_order_id matches the file.

async function downloadReport(fileId: string, reportType: "sim" | "ai"): Promise<ArrayBuffer | null> {
  const apiUrl = reportType === "ai"
    ? `${TURNISCAN_BASE}/scan/download?file_id=${encodeURIComponent(fileId)}&report_type=ai`
    : `${TURNISCAN_BASE}/scan/download?file_id=${encodeURIComponent(fileId)}`;
  const res = await fetch(apiUrl, { headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` } });
  if (!res.ok) {
    console.error(`webhook: ${reportType} fetch failed`, res.status, await res.text());
    return null;
  }
  return await res.arrayBuffer();
}

// ---- AI Highlights report (only for orders where the customer asked for it) ----
// TurniScan serves it from /scan/download?report_type=highlights. Turnitin only produces it for some
// files, so a missing one is normal. A reply is kept only when it is a PDF and is neither the similarity
// nor the AI report (a provider fallback must never be shown as the highlights report).
async function sha256(bytes: ArrayBuffer): Promise<string> {
  const h = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(h)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function downloadHighlights(fileId: string): Promise<ArrayBuffer | null> {
  try {
    const res = await fetch(`${TURNISCAN_BASE}/scan/download?file_id=${encodeURIComponent(fileId)}&report_type=highlights`, {
      headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` },
      signal: AbortSignal.timeout(30000),
    });
    if (!res.ok) {
      console.log("highlights: not available", fileId, res.status, (await res.text()).slice(0, 200));
      return null;
    }
    const bytes = await res.arrayBuffer();
    const head = new TextDecoder().decode(new Uint8Array(bytes.slice(0, 5)));
    if (head !== "%PDF-") { console.log("highlights: reply is not a PDF", fileId); return null; }
    return bytes;
  } catch (e) {
    console.error("highlights: fetch failed", fileId, String(e));
    return null;
  }
}

// Asks TurniScan to make (or retry) the AI Highlights report (POST /v1/scan/highlights). TurniScan makes it
// for completed checks whose AI score is *% or 1-19% and that are under 22,000 words; the sweep then polls.
async function requestHighlights(fileId: string): Promise<void> {
  try {
    const res = await fetch(`${TURNISCAN_BASE}/scan/highlights`, {
      method: "POST", headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` }, body: new URLSearchParams({ file_id: fileId }),
      signal: AbortSignal.timeout(20000),
    });
    console.log("highlights: requested", fileId, res.status, (await res.text()).slice(0, 200));
  } catch (e) {
    console.error("highlights: request failed", fileId, String(e));
  }
}

// deno-lint-ignore no-explicit-any
async function storedBytes(supabase: any, stored: string | null | undefined): Promise<ArrayBuffer | null> {
  if (!stored || !stored.startsWith("/storage/")) return null;
  const { data } = await supabase.storage.from("order-reports").download(stored.replace("/storage/", ""));
  return data ? await data.arrayBuffer() : null;
}

// TurniScan's API calls this file "not_eligible" (e.g. *% shown, real AI score 0) but its own site can still
// make the report: the order is marked for the admin, who makes it there; a 1-minute job pulls it for 24 hours.
// deno-lint-ignore no-explicit-any
async function markHighlightsManual(supabase: any, orderId: string): Promise<void> {
  await supabase.from("orders").update({ ai_highlights_manual_at: new Date().toISOString() }).eq("id", orderId).is("ai_highlights_manual_at", null);
  console.log("highlights: refused by the API, waiting for a manual report", orderId);
}

// Tries once; returns the stored path, or null. The sweep counts its tries and asks TurniScan again;
// the customer's page only looks (quiet = no count, no new request).
// deno-lint-ignore no-explicit-any
async function fetchAndStoreHighlights(supabase: any, orderId: string, fileId: string, others: (ArrayBuffer | null)[], quiet = false): Promise<string | null> {
  const { data: row } = await supabase.from("orders").select("ai_highlights_tries").eq("id", orderId).maybeSingle();
  if (!quiet) await supabase.from("orders").update({ ai_highlights_tries: Number(row?.ai_highlights_tries ?? 0) + 1 }).eq("id", orderId);
  // TurniScan's status names the highlights report when it exists; without it, the download endpoint
  // answers with another report, so nothing is fetched.
  const st = await fetchScanStatus(fileId);
  // Refused by the API: waits for a report made on TurniScan's own site (taken as soon as it exists).
  if (st && !st.ai_highlights_url && st.ai_highlights_status === "not_eligible") { await markHighlightsManual(supabase, orderId); return null; }
  if (!st || !st.ai_highlights_url) {
    // Not made yet: ask TurniScan for it (the first try, then every other try), the sweep checks again later.
    if (!quiet && st && Number(row?.ai_highlights_tries ?? 0) % 2 === 0) await requestHighlights(fileId);
    console.log("highlights: none yet", orderId);
    return null;
  }
  const bytes = await downloadHighlights(fileId);
  if (!bytes) return null;
  const hash = await sha256(bytes);
  for (const o of others) {
    if (o && await sha256(o) === hash) { console.log("highlights: same as another report, ignored", orderId); return null; }
  }
  const url = await storeFixed(supabase, `ai-highlights/${orderId}`, "ai_highlights.pdf", bytes);
  if (url) {
    // The AI score is read from the highlights report the same way as from the AI report ("NN% detected as AI").
    // It replaces the AI report's "*%" on the customer's button; "*%" in the highlights report keeps what is stored.
    const hlUpd: Record<string, unknown> = { ai_highlights_url: url };
    const hl = await readHighlightsScore(bytes);
    console.log("highlights: score read", orderId, JSON.stringify(hl));
    if (hl.kind === "value") hlUpd.ai_score = hl.value;
    const { error } = await supabase.from("orders").update(hlUpd).eq("id", orderId);
    if (error) { console.error("highlights: DB update failed", orderId, error.message); return null; }
    console.log("highlights: stored", orderId);
  }
  return url;
}

// Removes the file and its reports from TurniScan (POST /v1/scan/delete). Our copies are already stored.
// true = gone there (deleted now, or already gone).
async function deleteAtProvider(fileId: string): Promise<boolean> {
  try {
    // Form-encoded, as in TurniScan's own example (curl -d "file_id=...").
    const res = await fetch(`${TURNISCAN_BASE}/scan/delete`, {
      method: "POST", headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` }, body: new URLSearchParams({ file_id: fileId }),
      signal: AbortSignal.timeout(20000),
    });
    const body = await res.text();
    if (res.ok || res.status === 404 || res.status === 410) return true;
    console.error("provider delete failed", fileId, res.status, body.slice(0, 200));
    return false;
  } catch (e) {
    console.error("provider delete failed", fileId, String(e));
    return false;
  }
}

// ---- Developer API: the customer's own webhook (files sent through pk-api) ----
// Called once per file, when its result is final. The address is the one sent with the file, or the
// one saved on the account. Only public https host names are called.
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

// X-PKChecker-Signature: t=<unix time>,v1=<hex HMAC-SHA256 of "<t>.<raw body>" with the account's signing secret>
async function signBody(secret: string, ts: number, body: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${ts}.${body}`));
  return [...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// Sends the result once; a delivery without a 2xx answer is sent again by the 15-minute job (4 tries in all).
// deno-lint-ignore no-explicit-any
async function deliverCustomerWebhook(supabase: any, orderId: string) {
  try {
    const { data: o } = await supabase.from("orders")
      .select("id, user_id, display_id, custom_id, status, source, webhook_url, webhook_sent_at, webhook_status, webhook_attempts, similarity_score, ai_score, word_count, report_url, ai_report_url, ai_highlights_url, error_reason")
      .eq("id", orderId).maybeSingle();
    if (!o || o.source !== "api") return;
    if (o.webhook_status != null && o.webhook_status >= 200 && o.webhook_status < 300) return;   // already delivered
    if (Number(o.webhook_attempts || 0) >= 4) return;
    const { data: w } = await supabase.from("api_webhooks").select("webhook_url, signing_secret").eq("user_id", o.user_id).maybeSingle();
    const url = (o.webhook_url as string | null) || w?.webhook_url || null;
    const target = safeHookUrl(url);
    if (!target) return;
    const done = o.status === "completed";
    const base = "https://www.pkchecker.com/v1";
    const fid = encodeURIComponent(o.display_id);
    const event = done ? "scan.completed" : "scan.failed";
    const payload: Record<string, unknown> = {
      event, file_id: o.display_id, custom_id: o.custom_id, status: done ? "Completed" : "Failed",
      similarity_score: o.similarity_score != null ? Number(o.similarity_score) : null,
      ai_score: o.ai_score != null ? Number(o.ai_score) : null,
      word_count: o.word_count ?? null,
      download_url: done && o.report_url ? `${base}/scan/download?file_id=${fid}` : null,
      ai_download_url: done && o.ai_report_url ? `${base}/scan/download?file_id=${fid}&report_type=ai` : null,
      ai_highlights_url: done && o.ai_highlights_url ? `${base}/scan/download?file_id=${fid}&report_type=highlights` : null,
      sent_at: Math.floor(Date.now() / 1000),
    };
    if (!done) payload.error = o.error_reason || "The check could not be completed.";
    const attempt = Number(o.webhook_attempts || 0) + 1;
    const body = JSON.stringify(payload);
    const headers: Record<string, string> = {
      "Content-Type": "application/json", "X-PKChecker-Event": event, "X-PKChecker-Delivery": `${o.display_id}-${attempt}`,
      "User-Agent": "PKChecker-Webhook/1.0",
    };
    if (w?.signing_secret) {
      const ts = Math.floor(Date.now() / 1000);
      headers["X-PKChecker-Signature"] = `t=${ts},v1=${await signBody(w.signing_secret, ts, body)}`;
    }
    let code = 0;
    try {
      const res = await fetch(target, { method: "POST", redirect: "manual", headers, body, signal: AbortSignal.timeout(10000) });
      code = res.status;
      await res.body?.cancel();
    } catch (e) { console.error("customer webhook failed", orderId, String(e)); }
    await supabase.from("orders").update({ webhook_sent_at: new Date().toISOString(), webhook_status: code, webhook_attempts: attempt }).eq("id", orderId);
    console.log("customer webhook", orderId, event, code, "try", attempt);
  } catch (e) { console.error("customer webhook error", orderId, String(e)); }
}

// Fixed file name, and never overwrite: a stored report is kept as it is.
async function storeFixed(
  supabase: ReturnType<typeof createClient>,
  folder: string,
  name: string,
  bytes: ArrayBuffer,
): Promise<string | null> {
  const storagePath = `${folder}/${name}`;
  const { error } = await supabase.storage
    .from("order-reports")
    .upload(storagePath, bytes, { contentType: "application/pdf", upsert: false });
  if (error && !/already exists|duplicate/i.test(error.message)) {
    console.error("webhook: upload failed", storagePath, error.message);
    return null;
  }
  return `/storage/${storagePath}`;
}

// What the AI download actually contains. The AI page says "NN% detected as AI";
// Turnitin shows "*%" when the score is under 20%. A file with only the similarity
// pages is not an AI report.
type AiScore = { kind: "value"; value: number } | { kind: "hidden" } | { kind: "unknown" };
type AiRead = { hasAi: boolean; score: AiScore };

async function readAiPdf(bytes: ArrayBuffer): Promise<AiRead> {
  try {
    const pdf = await getDocumentProxy(new Uint8Array(bytes.slice(0)));
    const { text } = await extractText(pdf, { mergePages: false });
    const pages = text as string[];
    const hasAi = pages.some((pg) => /detected as AI/i.test(pg));
    const page2 = String(pages[1] ?? "");
    const m = page2.match(/(\d{1,3}(?:\.\d+)?)\s*%\s*detected as AI/i);
    if (m) return { hasAi, score: { kind: "value", value: Number(m[1]) } };
    if (/\*\s*%\s*detected as AI/i.test(page2)) return { hasAi, score: { kind: "hidden" } };
    return { hasAi, score: { kind: "unknown" } };
  } catch (e) {
    console.error("webhook: AI pdf read failed", String(e));
    return { hasAi: false, score: { kind: "unknown" } };
  }
}

// The highlights report can carry its AI page anywhere: every page is looked at, the first "NN% detected as AI" wins.
async function readHighlightsScore(bytes: ArrayBuffer): Promise<AiScore> {
  try {
    const pdf = await getDocumentProxy(new Uint8Array(bytes.slice(0)));
    const { text } = await extractText(pdf, { mergePages: false });
    for (const pg of text as string[]) {
      const m = String(pg).match(/(\d{1,3}(?:\.\d+)?)\s*%\s*detected as AI/i);
      if (m) return { kind: "value", value: Number(m[1]) };
    }
    if ((text as string[]).some((pg) => /\*\s*%\s*detected as AI/i.test(String(pg)))) return { kind: "hidden" };
    return { kind: "unknown" };
  } catch (e) {
    console.error("highlights: pdf read failed", String(e));
    return { kind: "unknown" };
  }
}

interface ScanStatus {
  status?: string;
  similarity_score?: number;
  ai_score?: number;
  error?: string;
  error_message?: string | null;
  word_count?: number;
  ai_highlights_url?: string | null;
  ai_highlights_status?: string | null;
}

// Returns null when TurniScan can't confirm the file, so the caller can ask for a retry.
async function fetchScanStatus(fileId: string): Promise<ScanStatus | null> {
  try {
    const res = await fetch(`${TURNISCAN_BASE}/scan/status?file_id=${encodeURIComponent(fileId)}`, {
      headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` },
    });
    if (!res.ok) return null;
    const data = await res.json();
    console.log("webhook: scan status raw", fileId, JSON.stringify(data));
    const body = (data && typeof data === "object" && data.data && typeof data.data === "object") ? data.data : data;
    return body && typeof body.status === "string" ? (body as ScanStatus) : null;
  } catch (e) {
    console.error("webhook: status lookup failed", e);
    return null;
  }
}

// The provider's own failure message is kept for the admin only (orders.provider_error).
// Written in a separate update so a missing column can never stop the order from failing.
// deno-lint-ignore no-explicit-any
async function saveProviderError(client: any, orderId: string, message: string) {
  if (!message) return;
  const { error } = await client.from("orders").update({ provider_error: message.slice(0, 500) }).eq("id", orderId);
  if (error) console.error("provider_error not saved:", error.message);
}


// ---- API credit log (provider balance around each submission and each result) ----
// Balance = TurniScan account balance (available_credits). Never blocks a check: any failure is logged and skipped.
async function providerBalance(): Promise<number | null> {
  try {
    const res = await fetch(`${TURNISCAN_BASE}/account/balance`, {
      headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` },
      signal: AbortSignal.timeout(8000),
    });
    const d = await res.json();
    const n = Number(d?.available_credits);
    return res.ok && Number.isFinite(n) ? n : null;
  } catch (e) {
    console.error("api-credit: balance unavailable", e);
    return null;
  }
}

// deno-lint-ignore no-explicit-any
async function logApiCredit(client: any, orderId: string, event: string, before: number | null, after: number | null, note: string) {
  let slots: number | null = null;
  try {
    const { count } = await client.from("slot_usages").select("id", { count: "exact", head: true })
      .eq("order_id", orderId).eq("status", "reserved");
    slots = count ?? null;
  } catch { slots = null; }
  const { error } = await client.from("api_credit_log").insert({
    order_id: orderId,
    event,
    api_before: before,
    api_after: after,
    api_delta: before != null && after != null ? after - before : null,
    slots_reserved: slots,
    note: note.slice(0, 200),
  });
  if (error) console.error("api_credit_log insert failed:", error.message);
}

// Reads TurniScan's current result for one of our orders and applies it (reports, scores, status,
// customer webhook). Used for TurniScan's own webhook calls and by the 1-hour check below.
// deno-lint-ignore no-explicit-any
async function handleProviderResult(supabase: any, fileId: string, customId: string): Promise<Response> {
  const { data: order } = await supabase
    .from("orders")
    .select("id, check_type, external_order_id, purged_at, completed_at, status, report_url, ai_report_url, ai_score, ai_highlights, ai_highlights_url, provider_deleted_at, timed_out_at")
    .eq("id", customId)
    .maybeSingle();
  if (!order) return new Response("OK", { status: 200 });
  // Failed by the 1-hour limit (its check was returned): a late result is not applied.
  if (order.timed_out_at) return new Response("OK", { status: 200 });
  // Files were purged after the 24-hour retention window. Don't store them again.
  if (order.purged_at) return new Response("OK", { status: 200 });
  // Already removed from TurniScan after its reports were stored: nothing left to read there.
  if (order.provider_deleted_at) return new Response("OK", { status: 200 });

  // If we already stored a file id for this order, the webhook must refer to it.
  if (order.external_order_id && order.external_order_id !== fileId) {
    console.error("webhook: file_id does not match order", customId);
    return new Response("Forbidden", { status: 403 });
  }

  // Ask TurniScan directly. Failing that, return 503 so TurniScan retries.
  const scan = await fetchScanStatus(fileId);
  if (!scan) return new Response("Service Unavailable", { status: 503 });

  const s = scan.status!.toLowerCase();
  const internalStatus =
    s === "completed" ? "completed" :
    (s === "failed" || s === "rejected") ? "error" : "processing";
  // A finished order is never moved back by a late or repeated webhook.
  if (order.status === "completed" && internalStatus !== "completed") {
    return new Response("OK", { status: 200 });
  }

  const updates: Record<string, unknown> = { status: internalStatus };
  if (!order.external_order_id) updates.external_order_id = fileId;
  let simBytesKept: ArrayBuffer | null = null;
  let aiBytesKept: ArrayBuffer | null = null;

  if (internalStatus === "completed") {
    const checkType = order.check_type as string | null;

    const simBytes = await downloadReport(fileId, "sim");
    simBytesKept = simBytes;
    if (simBytes) {
      const simUrl = await storeFixed(supabase, `sim-reports/${customId}`, "sim_report.pdf", simBytes);
      if (simUrl) updates.report_url = simUrl;
    }
    // A completed order must have its similarity report. If it could not be stored, do not mark
    // the order completed: answer 503 so TurniScan sends the webhook again.
    if (!updates.report_url && !order.report_url) {
      console.error("webhook: similarity report not stored, asking for a retry", customId);
      return new Response("Service Unavailable", { status: 503 });
    }

    if (checkType !== "sim_only") {
      const aiBytes = await downloadReport(fileId, "ai");
      aiBytesKept = aiBytes;
      if (aiBytes) {
        const aiRead = await readAiPdf(aiBytes);
        console.log("webhook: AI download", customId, JSON.stringify(aiRead));
        if (aiRead.hasAi) {
          const aiUrl = await storeFixed(supabase, `ai-reports/${customId}`, "ai_report.pdf", aiBytes);
          if (aiUrl) updates.ai_report_url = aiUrl;
          // Once the highlights report is stored, its score stands (a repeated webhook does not reset it).
          if (!order.ai_highlights_url) {
            if (aiRead.score.kind === "value")  updates.ai_score = aiRead.score.value;
            if (aiRead.score.kind === "hidden") updates.ai_score = null;
          }
        } else {
          // Not an AI report: keep the existing AI links and score untouched.
          console.log("webhook: AI download has no AI page, links unchanged", customId);
        }
      }
    }

    // Keep the first completion time: a re-run must not move the delivery time.
    if (!order.completed_at) updates.completed_at = new Date().toISOString();
    if (typeof scan.similarity_score === "number") updates.similarity_score = scan.similarity_score;
    // Turnitin's own word count replaces the estimate made in the customer's browser.
    if (typeof scan.word_count === "number" && scan.word_count > 0) { updates.word_count = scan.word_count; updates.provider_word_count = scan.word_count; }
  } else if (internalStatus === "error") {
    console.error("webhook: provider reported failure", JSON.stringify(scan));
    updates.error_reason = "The check could not be completed.";
    updates.completed_at = new Date().toISOString();
  }

  const { error } = await supabase.from("orders").update(updates).eq("id", customId);
  // AI Highlights: asked for, AI part checked and the AI score not above 20%. Never blocks the order.
  // Also when TurniScan already made it without our flag (its status names the report): it is stored, free.
  const hlReady = !!(scan as { ai_highlights_url?: string | null }).ai_highlights_url;
  if (!error && internalStatus === "completed" && (order.ai_highlights || hlReady) && !order.ai_highlights_url && order.check_type !== "sim_only") {
    const score = "ai_score" in updates ? updates.ai_score as number | null : order.ai_score as number | null;
    if (score == null || (score >= 1 && score <= 19)) {   // TurniScan makes it for *% (null here) or 1-19%
      try {
        const simB = simBytesKept ?? await storedBytes(supabase, order.report_url as string | null);
        const aiB = aiBytesKept ?? await storedBytes(supabase, order.ai_report_url as string | null);
        await fetchAndStoreHighlights(supabase, customId, fileId, [simB, aiB]);
      } catch (e) { console.error("highlights: failed", customId, String(e)); }
    }
  }
  if (error) {
    // Answer with an error so TurniScan retries the webhook.
    console.error("webhook: DB update failed", error, customId);
    return new Response("Internal Server Error", { status: 500 });
  }
  console.log("webhook: order", customId, "->", internalStatus);
  if (internalStatus === "completed" || internalStatus === "error") await deliverCustomerWebhook(supabase, customId);
  if (internalStatus === "completed" || internalStatus === "error") {
    const { data: last } = await supabase.from("api_credit_log").select("api_after")
      .order("created_at", { ascending: false }).limit(1).maybeSingle();
    const prev = last?.api_after != null ? Number(last.api_after) : null;
    const apiNow = await providerBalance();
    await logApiCredit(supabase, customId, internalStatus === "completed" ? "completed" : "failed",
      prev, apiNow, internalStatus === "completed" ? "report ready" : "provider reported failure");
  }
  // An order that was waiting in "checking" (unknown outcome) and is now refused by the provider: give the slot back.
  if (internalStatus === "error" && order.status === "checking") {
    const { error: relErr } = await supabase.rpc("release_slot", { p_idempotency_key: `order:${customId}` });
    if (relErr) console.error("webhook: release_slot failed", relErr.message, customId);
  }
  if (internalStatus === "error") await saveProviderError(supabase, customId, String(scan.error_message ?? scan.error ?? (scan as Record<string, unknown>).message ?? ""));

  return new Response("OK", { status: 200 });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type" } });
  if (req.method !== "POST") return new Response("Method Not Allowed", { status: 405 });

  let payload: Record<string, unknown>;
  try { payload = await req.json(); }
  catch { return new Response("Bad Request", { status: 400 }); }

  // Scheduled retry (every 15 minutes, internal secret only): completed checks whose AI Highlights
  // report was asked for but has not arrived yet.
  if (payload.action === "highlights_sweep") {
    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
    const sent = req.headers.get("x-internal-secret") ?? "";
    const { data: expected } = await supabase.rpc("get_internal_cron_secret");
    if (!expected || sent !== expected) return new Response("Forbidden", { status: 403 });
    const { data: due } = await supabase.rpc("orders_waiting_highlights");
    let stored = 0;
    for (const r of (due ?? []) as { id: string; external_order_id: string }[]) {
      const { data: o } = await supabase.from("orders").select("report_url, ai_report_url").eq("id", r.id).maybeSingle();
      const others = [await storedBytes(supabase, o?.report_url), await storedBytes(supabase, o?.ai_report_url)];
      if (await fetchAndStoreHighlights(supabase, r.id, r.external_order_id, others)) stored++;
    }
    // Removal from TurniScan after delivery is off (orders_due_provider_delete returns nothing): the copy stays
    // there so AI Highlights can still be generated; it goes when the customer deletes the file, or TurniScan's own 24 hours.
    const { data: toDelete } = await supabase.rpc("orders_due_provider_delete");
    let deleted = 0;
    for (const r of (toDelete ?? []) as { id: string; external_order_id: string }[]) {
      if (await deleteAtProvider(r.external_order_id)) {
        await supabase.from("orders").update({ provider_deleted_at: new Date().toISOString() }).eq("id", r.id);
        deleted++;
      }
    }
    // API files with no result 1 hour after they were sent: TurniScan is asked once more; if the file is
    // still unfinished it fails, its check comes back (refund trigger) and the customer gets scan.failed.
    const { data: overdue } = await supabase.rpc("orders_api_overdue");
    let timedOut = 0;
    for (const r of (overdue ?? []) as { id: string; external_order_id: string }[]) {
      try { await handleProviderResult(supabase, r.external_order_id, r.id); } catch (e) { console.error("overdue: re-check failed", r.id, String(e)); }
      const { data: now } = await supabase.from("orders").select("status").eq("id", r.id).maybeSingle();
      if (!now || !["run", "processing"].includes(now.status)) continue;   // finished on the re-check
      const at = new Date().toISOString();
      const { error: upErr } = await supabase.from("orders").update({
        status: "error", timed_out_at: at, completed_at: at,
        error_reason: "No result from the check service within 1 hour. Your check was returned; please submit the file again.",
      }).eq("id", r.id).in("status", ["run", "processing"]);
      if (upErr) { console.error("overdue: update failed", r.id, upErr.message); continue; }
      timedOut++;
      console.log("overdue: API order failed after 1 hour", r.id);
      if (await deleteAtProvider(r.external_order_id)) {
        await supabase.from("orders").update({ provider_deleted_at: new Date().toISOString() }).eq("id", r.id);
      }
      await deliverCustomerWebhook(supabase, r.id);
    }
    // Customer webhooks that did not get a 2xx answer yet: tried again.
    const { data: retry } = await supabase.rpc("orders_webhook_retry");
    for (const r of (retry ?? []) as { id: string }[]) await deliverCustomerWebhook(supabase, r.id);
    // Finished API orders whose webhook was never sent (finished on the site's status check, by an admin, ...).
    const { data: first } = await supabase.rpc("orders_webhook_first");
    for (const r of (first ?? []) as { id: string }[]) await deliverCustomerWebhook(supabase, r.id);
    return new Response(JSON.stringify({ success: true, checked: (due ?? []).length, stored, deleted, timed_out: timedOut,
      webhook_retries: (retry ?? []).length, webhook_first: (first ?? []).length }), { headers: { "Content-Type": "application/json" } });
  }

  // Every minute while an order waits for a manual AI Highlights report (internal secret only): only looks.
  if (payload.action === "highlights_manual_sweep") {
    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
    const sent = req.headers.get("x-internal-secret") ?? "";
    const { data: expected } = await supabase.rpc("get_internal_cron_secret");
    if (!expected || sent !== expected) return new Response("Forbidden", { status: 403 });
    const { data: due } = await supabase.rpc("orders_manual_highlights");
    let stored = 0;
    for (const r of (due ?? []) as { id: string; external_order_id: string }[]) {
      const { data: o } = await supabase.from("orders").select("report_url, ai_report_url").eq("id", r.id).maybeSingle();
      const others = [await storedBytes(supabase, o?.report_url), await storedBytes(supabase, o?.ai_report_url)];
      if (await fetchAndStoreHighlights(supabase, r.id, r.external_order_id, others, true)) stored++;
    }
    return new Response(JSON.stringify({ success: true, checked: (due ?? []).length, stored }), { headers: { "Content-Type": "application/json" } });
  }

  // The customer's "Generate" button for AI Highlights (My Files), and its check while it is being made.
  // Signed-in customer only, on their own completed order that TurniScan can still make the report for.
  if (payload.action === "highlights_generate" || payload.action === "highlights_check") {
    const cors = { "Access-Control-Allow-Origin": "*", "Content-Type": "application/json" };
    const out = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: cors });
    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: u } = token ? await supabase.auth.getUser(token) : { data: { user: null } };
    if (!u?.user) return out({ success: false, error: "Unauthorized" }, 401);
    const orderId = typeof payload.order_id === "string" ? payload.order_id : "";
    const { data: o } = await supabase.from("orders")
      .select("id, user_id, external_order_id, ai_highlights_url, report_url, ai_report_url, ai_highlights_requested_at")
      .eq("id", orderId).maybeSingle();
    if (!o || o.user_id !== u.user.id) return out({ success: false, error: "Not found" }, 404);
    if (o.ai_highlights_url) return out({ success: true, ready: true });
    const { data: can } = await supabase.rpc("order_can_generate_highlights_by_id", { p_order_id: o.id });
    if (!can) return out({ success: false, code: "NOT_ELIGIBLE" }, 409);
    if (payload.action === "highlights_generate") {
      // Asked again within 5 minutes: TurniScan is already making it, nothing new is sent.
      const last = o.ai_highlights_requested_at ? Date.parse(o.ai_highlights_requested_at) : 0;
      if (Date.now() - last < 5 * 60 * 1000) return out({ success: true, ready: false });
      // Refused by the API: marked for the admin (made on TurniScan's site); the customer keeps seeing "Generating".
      const st = await fetchScanStatus(o.external_order_id);
      if (st && !st.ai_highlights_url && st.ai_highlights_status === "not_eligible") {
        await supabase.from("orders").update({ ai_highlights: true, ai_highlights_requested_at: new Date().toISOString() }).eq("id", o.id);
        await markHighlightsManual(supabase, o.id);
        return out({ success: true, ready: false, manual: true });
      }
      // tries = 1: the sweep's next try only looks (it asks TurniScan again on the try after).
      await supabase.from("orders").update({ ai_highlights: true, ai_highlights_tries: 1, ai_highlights_requested_at: new Date().toISOString() }).eq("id", o.id);
      await requestHighlights(o.external_order_id);
      return out({ success: true, ready: false });
    }
    const others = [await storedBytes(supabase, o.report_url), await storedBytes(supabase, o.ai_report_url)];
    const url = await fetchAndStoreHighlights(supabase, o.id, o.external_order_id, others, true);
    if (!url) {
      const { data: again } = await supabase.rpc("order_can_generate_highlights_by_id", { p_order_id: o.id });
      if (!again) return out({ success: false, code: "NOT_ELIGIBLE" }, 409);
    }
    return out({ success: true, ready: !!url });
  }

  const fileId   = typeof payload.file_id === "string" ? payload.file_id : undefined;
  // A send from the queue uses "<order id>-r<N>" (see submit-check sendQueuedOrder): the order is the id part.
  const customId = typeof payload.custom_id === "string" ? payload.custom_id.replace(/-r\d+$/, "") : undefined;
  if (!customId || !fileId) {
    console.error("webhook: missing custom_id or file_id");
    return new Response("OK", { status: 200 });
  }

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
  return await handleProviderResult(supabase, fileId, customId);
});
