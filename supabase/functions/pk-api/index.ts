// pk-api/index.ts — PK Checker Developer API (phase 1).
// Same shape as TurniScan's API, so a site built for theirs works with ours:
//   POST /v1/scan/submit      send a file (or text) for checking          (1 check from the balance)
//   GET  /v1/scan/status      state, scores and download links            (free)
//   GET  /v1/scan/download    the PDF report (report_type=plagiarism|ai|highlights)  (free)
//   GET  /v1/account/balance  checks available                            (free)
//   POST /v1/scan/delete      remove a file and its reports now (also DELETE) (free)
//   POST /v1/scan/highlights  make the AI Highlights report after delivery (also GET) (free)
// Sandbox (test mode): the customer's switch on the Developer API page, or "X-Sandbox: 1" on a request.
// A Sandbox file is never sent to TurniScan and uses no credit; it gets sample results (see the end of the file).
// Served at https://www.pkchecker.com/v1/... (Vercel rewrite) and at
// https://<project>.supabase.co/functions/v1/pk-api/v1/....
// Auth: "Authorization: Bearer pk_live_..." (a key the customer creates on the site; only its hash is
// stored). 60 requests a minute per key unless the admin set another limit for the customer; a key
// the admin paused answers 403. Every request is logged for the admin (api_requests, 30 days).
// A submitted file becomes a normal order of the key's owner and goes through submit-check exactly
// like a file sent from the site (slot, queue when TurniScan is busy, refunds, reports).
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const TURNISCAN_API_KEY = Deno.env.get("TURNISCAN_API_KEY") ?? "";
const TURNISCAN_BASE = "https://turniscan.com/v1";
const FINAL = ["completed", "error", "rejected", "failed_invalid", "cancelled"];
const PUBLIC_BASE = "https://www.pkchecker.com/v1";
const MAX_BYTES = 50 * 1024 * 1024;
const FORMATS = ["pdf", "docx", "doc", "txt", "odt"];
// AI Highlights report. TurniScan makes it for completed checks whose AI score is *% or 1-19% and that
// are under 22,000 words. false = the option is ignored and the link is always null.
// Off (Dec 28, 2026): TurniScan dropped it (its AI report shows the score directly); hidden on the site too.
const AI_HIGHLIGHTS_READY = false;

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type, x-sandbox",
  "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
const fail = (status: number, error: string, extra: Record<string, unknown> = {}) => json({ success: false, error, ...extra }, status);

const isOn = (v: FormDataEntryValue | null) => v != null && ["1", "true", "yes", "on"].includes(String(v).toLowerCase());
const epoch = (t: string | null) => (t ? Math.floor(new Date(t).getTime() / 1000) : null);

// A webhook address we are willing to call: https, a host name (no IP literal, no local names).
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

// deno-lint-ignore no-explicit-any
type Db = any;

function publicStatus(status: string): string {
  if (status === "completed") return "Completed";
  if (["error", "failed_invalid", "rejected", "cancelled"].includes(status)) return "Failed";
  if (["run", "processing", "checking"].includes(status)) return "Processing";
  return "Pending";   // floating, uploading, pending, queued (waiting to be sent)
}

async function balanceOf(db: Db, userId: string) {
  const { data } = await db.rpc("api_balance", { p_user: userId });
  return (data || {}) as Record<string, number>;
}

// ── POST /v1/scan/submit ──
async function submit(req: Request, db: Db, userId: string, keyId: string, sandbox: boolean) {
  let fd: FormData;
  try { fd = await req.formData(); } catch { return fail(400, "Send the request as multipart/form-data."); }

  let file = fd.get("file") as File | null;
  const text = fd.get("text");
  if (!(file instanceof File) || !file.size) file = null;
  if (!file && typeof text === "string" && text.trim()) {
    const words = (text.match(/\S+/g) || []).length;
    if (words < 40) return fail(400, "Text must have at least 40 words.");
    file = new File([text], "document.txt", { type: "text/plain" });
  }
  if (!file) return fail(400, "Missing required parameters: send a file or text.");
  if (file.size > MAX_BYTES) return fail(400, "The file is larger than 50 MB.");
  const ext = ((file.name.match(/\.([A-Za-z0-9]+)$/) || [])[1] || "").toLowerCase();
  if (!FORMATS.includes(ext)) return fail(400, "Unsupported file format. Use PDF, DOCX, DOC, TXT or ODT.");

  // service_type: our packages are Plagiarism + AI, so "Both" is the default here.
  const service = String(fd.get("service_type") || "Both").trim();
  const map: Record<string, string> = { "both": "sim_ai", "turnitin ai": "sim_ai", "turnitin plagiarism": "sim_only" };
  const checkType = map[service.toLowerCase()];
  if (!checkType) return fail(400, 'service_type must be "Turnitin Plagiarism", "Turnitin AI" or "Both".');

  const smallOn = isOn(fd.get("exclude_small_matches"));
  // small_match_mode: "words" (8-250 words, the default) or "percent" (1-50% of the paper).
  const modeRaw = String(fd.get("small_match_mode") || "words").trim().toLowerCase();
  const smallMode = ["percent", "percentage", "%"].includes(modeRaw) ? "percent" : modeRaw === "words" || modeRaw === "word" ? "words" : null;
  if (smallOn && !smallMode) return fail(400, 'small_match_mode must be "words" or "percent".');
  const thrRaw = Number(fd.get("small_match_threshold") ?? fd.get("exclude_words") ?? (smallMode === "percent" ? 1 : 8));
  if (smallOn && smallMode === "words" && !(thrRaw >= 8 && thrRaw <= 250)) return fail(400, "small_match_threshold must be between 8 and 250 words.");
  if (smallOn && smallMode === "percent" && !(thrRaw >= 1 && thrRaw <= 50)) return fail(400, "small_match_threshold must be between 1 and 50 percent.");
  const threshold = smallOn ? Math.round(thrRaw) : null;
  // report_view: similarity report layout, "sources" (default) or "match_groups".
  const viewRaw = String(fd.get("report_view") || "sources").trim().toLowerCase().replace(/[\s-]+/g, "_");
  if (!["sources", "match_groups"].includes(viewRaw)) return fail(400, 'report_view must be "sources" or "match_groups".');
  const reportView = viewRaw === "match_groups" ? "match_groups" : null;
  const customId = fd.get("custom_id") ? String(fd.get("custom_id")).slice(0, 100) : null;
  const hookRaw = String(fd.get("webhook_url") || "").trim();
  const webhookUrl = hookRaw ? safeHookUrl(hookRaw) : null;
  if (hookRaw && !webhookUrl) return fail(400, "webhook_url must be a public https:// address.");

  // Sandbox: everything above was checked like a real file; it stops here (no credit, not sent to TurniScan).
  if (sandbox) {
    return await sbxSubmit(db, userId, keyId, {
      file, ext,
      checkType, customId, webhookUrl,
      wantHl: AI_HIGHLIGHTS_READY && checkType !== "sim_only" && isOn(fd.get("ai_highlights")),
      options: {
        report_view: reportView || "sources",
        exclude_bibliography: isOn(fd.get("exclude_biblio")) || isOn(fd.get("exclude_bibliography")),
        exclude_quotes: isOn(fd.get("exclude_quotes")),
        exclude_citations: isOn(fd.get("exclude_citations")),
        exclude_small_matches: !!threshold,
        small_match_mode: threshold ? smallMode : null,
        small_match_threshold: threshold,
      },
    });
  }

  // No check left of the needed type: refused before any order is made.
  const bal = await balanceOf(db, userId);
  const left = checkType === "sim_only" ? (bal.plag_only_available ?? 0) : (bal.plag_ai_available ?? 0);
  if (left < 1) return fail(402, "Insufficient scan credits.", { available_credits: bal.available_credits ?? 0 });

  const { data: order, error: insErr } = await db.from("orders").insert({
    user_id: userId, file_name: file.name.slice(0, 200), file_size: file.size, check_type: checkType,
    status: "uploading", processing_mode: "api",
    exclude_bibliography: isOn(fd.get("exclude_biblio")) || isOn(fd.get("exclude_bibliography")),
    exclude_quotes: isOn(fd.get("exclude_quotes")), exclude_abstract: false,
    exclude_citations: isOn(fd.get("exclude_citations")),
    exclude_small_matches_word_limit: threshold,
    small_match_mode: threshold ? smallMode : null,
    report_view: reportView,
    source: "api", api_key_id: keyId, custom_id: customId,
    ai_highlights: AI_HIGHLIGHTS_READY && checkType !== "sim_only" && isOn(fd.get("ai_highlights")),
    webhook_url: webhookUrl,
  }).select("id, display_id").single();
  if (insErr || !order) { console.error("pk-api: order insert failed", insErr?.message); return fail(500, "Could not create the order."); }

  // Sent exactly like a file from the site (submit-check), on the key owner's behalf.
  const { data: secret } = await db.rpc("get_internal_cron_secret");
  const form = new FormData();
  form.append("order_id", order.id);
  form.append("file", file, file.name);
  form.append("excludeQuotes", String(isOn(fd.get("exclude_quotes"))));
  form.append("excludeBibliography", String(isOn(fd.get("exclude_biblio")) || isOn(fd.get("exclude_bibliography"))));
  form.append("excludeCitations", String(isOn(fd.get("exclude_citations"))));
  if (threshold) form.append("excludeSmallMatchesWordLimit", String(threshold));
  let r: Record<string, unknown> = {};
  let httpStatus = 500;
  try {
    const res = await fetch(`${SUPABASE_URL}/functions/v1/submit-check`, {
      method: "POST",
      headers: { "x-internal-secret": String(secret || ""), "x-api-user": userId, Authorization: `Bearer ${SERVICE_KEY}` },
      body: form,
    });
    httpStatus = res.status;
    r = await res.json().catch(() => ({}));
  } catch (e) { console.error("pk-api: submit-check call failed", String(e)); }

  const base = { file_id: order.display_id, filename: file.name, custom_id: customId };
  const similarity_options = {
    report_view: reportView || "sources",
    exclude_bibliography: isOn(fd.get("exclude_biblio")) || isOn(fd.get("exclude_bibliography")),
    exclude_quotes: isOn(fd.get("exclude_quotes")),
    exclude_citations: isOn(fd.get("exclude_citations")),
    exclude_small_matches: !!threshold,
    small_match_mode: threshold ? smallMode : null,
    small_match_threshold: threshold,
  };
  if (r.success) {
    // Accepted: from now on this file's result is always sent to the webhook (see turnitin-webhook).
    await db.from("orders").update({ api_accepted_at: new Date().toISOString() }).eq("id", order.id);
    const after = await balanceOf(db, userId);
    const queued = !!r.queued;
    return json({ success: true, sandbox: false, ...base, status: "Pending",
      message: queued ? "File received. The check service is busy; it will be sent automatically as soon as possible."
        : "File submitted successfully and queued for Turnitin scanning",
      similarity_options,
      ai_highlights: AI_HIGHLIGHTS_READY && checkType !== "sim_only" && isOn(fd.get("ai_highlights")),
      slots_remaining: checkType === "sim_only" ? (after.plag_only_available ?? 0) : (after.plag_ai_available ?? 0) });
  }
  const code = String(r.code || "");
  if (code === "NO_SLOTS") return fail(402, "Insufficient scan credits.", base);
  if (code === "FILE_COOLDOWN") return fail(429, "This file just failed. Wait a minute before submitting it again.", base);
  if (code === "MAINTENANCE" || code === "PROVIDER_UNAVAILABLE" || httpStatus === 503)
    return fail(503, "The check service is temporarily unavailable. Please try again in a few minutes. No check was used.", base);
  return fail(httpStatus >= 400 && httpStatus < 500 ? 422 : 500, String(r.error || "The file could not be submitted for checking."), base);
}

// ── GET /v1/scan/status?file_id= ──
async function status(url: URL, db: Db, userId: string) {
  const fileId = url.searchParams.get("file_id");
  if (!fileId) return fail(400, "Missing required parameter: file_id");
  if (isSbx(fileId)) return await sbxStatus(db, userId, fileId);
  const { data: o } = await db.from("orders")
    .select("id, display_id, file_name, custom_id, status, similarity_score, ai_score, word_count, report_url, ai_report_url, completed_at, error_reason, purged_at, check_type, ai_highlights_url, ai_highlights, ai_highlights_tries, ai_highlights_requested_at")
    .eq("user_id", userId).eq("display_id", fileId).maybeSingle();
  if (!o) return fail(404, "File not found.");
  const st = publicStatus(o.status);
  const done = st === "Completed";
  const hlState = done && !o.purged_at ? await highlightsState(db, o) : null;
  const out: Record<string, unknown> = {
    success: true, sandbox: false, file_id: o.display_id, filename: o.file_name, custom_id: o.custom_id, status: st,
    similarity_score: o.similarity_score != null ? Number(o.similarity_score) : null,
    ai_score: o.ai_score != null ? Number(o.ai_score) : null,
    word_count: o.word_count ?? null,
    download_url: done && o.report_url && !o.purged_at ? `${PUBLIC_BASE}/scan/download?file_id=${encodeURIComponent(o.display_id)}` : null,
    ai_download_url: done && o.ai_report_url && !o.purged_at ? `${PUBLIC_BASE}/scan/download?file_id=${encodeURIComponent(o.display_id)}&report_type=ai` : null,
    ai_highlights_url: AI_HIGHLIGHTS_READY && done && o.ai_highlights_url && !o.purged_at ? `${PUBLIC_BASE}/scan/download?file_id=${encodeURIComponent(o.display_id)}&report_type=highlights` : null,
    ai_highlights_status: hlState,
    completed_at: done ? epoch(o.completed_at) : null,
  };
  if (st === "Failed") out.error = o.status === "cancelled" ? "Cancelled." : (o.error_reason || "The check could not be completed.");
  if (done && o.purged_at) out.message = "The reports were deleted (by /v1/scan/delete, or automatically 24 hours after delivery).";
  return json(out);
}

// AI Highlights state for a completed file: "Completed" (report ready), "Processing" (asked for, being made),
// "Available" (can be made with POST /v1/scan/highlights) or null (not possible for this file).
// deno-lint-ignore no-explicit-any
async function highlightsState(db: Db, o: any): Promise<string | null> {
  if (!AI_HIGHLIGHTS_READY || o.check_type === "sim_only") return null;
  if (o.ai_highlights_url) return "Completed";
  const { data: can } = await db.rpc("order_can_generate_highlights_by_id", { p_order_id: o.id });
  if (!can) return null;
  const since = Date.parse(o.ai_highlights_requested_at || o.completed_at || "") || 0;
  const asked = !!o.ai_highlights && Number(o.ai_highlights_tries || 0) < 8 && Date.now() - since < 2 * 3600 * 1000;
  return asked ? "Processing" : "Available";
}

// ── POST|GET /v1/scan/highlights  (file_id in the query, a form, or JSON) ──
// Asks TurniScan to make the AI Highlights report for a file already delivered (like the "Generate" button
// on the site). Free. The report is then fetched automatically; ai_highlights_url appears in /v1/scan/status.
async function highlights(req: Request, url: URL, db: Db, userId: string) {
  if (!AI_HIGHLIGHTS_READY) return fail(404, "The AI Highlights report is not available.");
  let fileId = url.searchParams.get("file_id");
  if (!fileId && req.method === "POST") {
    try {
      const ct = req.headers.get("content-type") || "";
      if (ct.includes("json")) fileId = String((await req.json())?.file_id || "");
      else if (ct.includes("form")) fileId = String((await req.formData()).get("file_id") || "");
    } catch { /* no body */ }
  }
  if (!fileId) return fail(400, "Missing required parameter: file_id");
  if (isSbx(fileId)) return await sbxHighlights(db, userId, fileId);
  const { data: o } = await db.from("orders")
    .select("id, display_id, file_name, status, purged_at, check_type, external_order_id, completed_at, ai_highlights, ai_highlights_url, ai_highlights_tries, ai_highlights_requested_at")
    .eq("user_id", userId).eq("display_id", fileId).maybeSingle();
  if (!o) return fail(404, "File not found.");
  if (o.status !== "completed") return fail(409, "The check is not completed yet.");
  if (o.purged_at) return fail(410, "The reports were deleted (by /v1/scan/delete, or automatically 24 hours after delivery).");
  const base = { file_id: o.display_id, filename: o.file_name };
  if (o.ai_highlights_url) {
    return json({ success: true, ...base, status: "Completed",
      ai_highlights_url: `${PUBLIC_BASE}/scan/download?file_id=${encodeURIComponent(o.display_id)}&report_type=highlights` });
  }
  const { data: can } = await db.rpc("order_can_generate_highlights_by_id", { p_order_id: o.id });
  if (!can) return fail(422, "AI Highlights is only made for completed AI checks whose AI score is *% or 1-19% and that are under 22,000 words.", base);
  const last = o.ai_highlights_requested_at ? Date.parse(o.ai_highlights_requested_at) : 0;
  if (Date.now() - last >= 5 * 60 * 1000) {
    await db.from("orders").update({ ai_highlights: true, ai_highlights_tries: 1, ai_highlights_requested_at: new Date().toISOString() }).eq("id", o.id);
    try {
      const res = await fetch(`${TURNISCAN_BASE}/scan/highlights`, {
        method: "POST", headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` },
        body: new URLSearchParams({ file_id: o.external_order_id }), signal: AbortSignal.timeout(20000),
      });
      console.log("pk-api: highlights requested", o.id, res.status, (await res.text()).slice(0, 200));
    } catch (e) { console.error("pk-api: highlights request failed", o.id, String(e)); }
  }
  return json({ success: true, ...base, status: "Processing", ai_highlights_url: null,
    message: "AI Highlights requested. Check /v1/scan/status: ai_highlights_url appears when the report is ready (usually within 15 minutes)." }, 202);
}

// ── GET /v1/scan/download?file_id=&report_type=plagiarism|ai|highlights ──
async function download(url: URL, db: Db, userId: string) {
  const fileId = url.searchParams.get("file_id");
  if (!fileId) return fail(400, "Missing required parameter: file_id");
  const type = (url.searchParams.get("report_type") || "plagiarism").toLowerCase();
  const hl = ["highlights", "ai_highlights"].includes(type);
  if (!hl && !["plagiarism", "similarity", "ai"].includes(type)) return fail(400, 'report_type must be "plagiarism", "ai" or "highlights".');
  if (hl && !AI_HIGHLIGHTS_READY) return fail(404, "The AI Highlights report is not available.");
  if (isSbx(fileId)) return await sbxDownload(db, userId, fileId, type);
  const { data: o } = await db.from("orders").select("display_id, status, report_url, ai_report_url, ai_highlights_url, purged_at")
    .eq("user_id", userId).eq("display_id", fileId).maybeSingle();
  if (!o) return fail(404, "File not found.");
  if (o.status !== "completed") return fail(409, "The report is not ready yet.");
  if (o.purged_at) return fail(410, "The reports were deleted (by /v1/scan/delete, or automatically 24 hours after delivery).");
  const link = String((hl ? o.ai_highlights_url : type === "ai" ? o.ai_report_url : o.report_url) || "");
  if (!link) return fail(404, hl ? "There is no AI highlights report for this file." : type === "ai" ? "There is no AI report for this file." : "The report is not available.");
  const m = link.match(/\/storage\/(.+)$/);
  if (!m) return fail(404, "The report is not available.");
  const path = m[1].split("/").map(decodeURIComponent).join("/");
  const { data: blob, error } = await db.storage.from("order-reports").download(path);
  if (error || !blob) return fail(404, "The report is not available.");
  const name = `${o.display_id}-${hl ? "AI-Highlights" : type === "ai" ? "AI" : "Similarity"}-Report.pdf`;
  return new Response(blob, { headers: { ...CORS, "Content-Type": "application/pdf", "Content-Disposition": `attachment; filename="${name}"` } });
}

// ── POST|DELETE /v1/scan/delete  (file_id in the query, a form, or JSON) ──
// Removes the file's reports from our storage now (as the 24-hour clean-up would) and the copy at TurniScan.
async function removeFile(req: Request, url: URL, db: Db, userId: string) {
  let fileId = url.searchParams.get("file_id");
  if (!fileId) {
    try {
      const ct = req.headers.get("content-type") || "";
      if (ct.includes("json")) fileId = String((await req.json())?.file_id || "");
      else if (ct.includes("form")) fileId = String((await req.formData()).get("file_id") || "");
    } catch { /* no body */ }
  }
  if (!fileId) return fail(400, "Missing required parameter: file_id");
  if (isSbx(fileId)) return await sbxDelete(db, userId, fileId);
  const { data: o } = await db.from("orders")
    .select("id, display_id, file_name, status, purged_at, external_order_id, provider_deleted_at, source_file_path")
    .eq("user_id", userId).eq("display_id", fileId).maybeSingle();
  if (!o) return fail(404, "File not found.");
  if (!FINAL.includes(o.status)) return fail(409, "The file is still being checked. Delete it once it is completed or failed.");
  if (!o.purged_at) {
    if (o.source_file_path) {
      await db.storage.from("order-source-files").remove([o.source_file_path]);
      await db.from("orders").update({ source_file_path: null }).eq("id", o.id);
    }
    const paths: string[] = [];
    for (const folder of ["sim-reports", "ai-reports", "ai-highlights", ""]) {
      const dir = folder ? `${folder}/${o.id}` : o.id;
      const { data } = await db.storage.from("order-reports").list(dir, { limit: 100 });
      for (const f of data ?? []) if (f.name && f.id) paths.push(`${dir}/${f.name}`);
    }
    if (paths.length) {
      const { error } = await db.storage.from("order-reports").remove(paths);
      if (error) { console.error("pk-api: delete failed", o.id, error.message); return fail(500, "The file could not be deleted. Please try again."); }
    }
    const { error: markErr } = await db.rpc("mark_order_purged", { p_order_id: o.id });
    if (markErr) { console.error("pk-api: mark purged failed", markErr.message); return fail(500, "The file could not be deleted. Please try again."); }
  }
  if (o.external_order_id && !o.provider_deleted_at && TURNISCAN_API_KEY) {
    try {
      const res = await fetch(`${TURNISCAN_BASE}/scan/delete`, {
        method: "POST", headers: { Authorization: `Bearer ${TURNISCAN_API_KEY}` },
        body: new URLSearchParams({ file_id: o.external_order_id }), signal: AbortSignal.timeout(15000),
      });
      await res.text();
      if (res.ok || res.status === 404 || res.status === 410) {
        await db.from("orders").update({ provider_deleted_at: new Date().toISOString() }).eq("id", o.id);
      }
    } catch (e) { console.error("pk-api: provider delete failed", String(e)); }
  }
  return json({ success: true, file_id: o.display_id, filename: o.file_name, status: "Deleted",
    message: "File and generated reports permanently deleted from server storage.",
    // Asking again returns the time it was first deleted, not a new one.
    deleted_at: o.purged_at ? Math.floor(new Date(o.purged_at).getTime() / 1000) : Math.floor(Date.now() / 1000) });
}

// Every request is logged (api_requests, kept 30 days) after it is answered, for the admin Dev API tab:
// customer, key, endpoint, answer code, time taken, error, IP and file. Never stores the key itself.
type Ctx = { userId: string | null; keyId: string | null; keyPrefix: string | null; path: string; sandbox: boolean };

async function handle(req: Request, ctx: Ctx): Promise<Response> {
  const url = new URL(req.url);
  const path = (url.pathname.replace(/^.*?\/pk-api/, "") || "/").replace(/\/+$/, "");
  ctx.path = path || "/";

  const key = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "").trim();
  if (!key) return fail(401, "Missing or invalid Bearer API key");
  ctx.keyPrefix = key.slice(0, 14);
  const db = createClient(SUPABASE_URL, SERVICE_KEY);
  const { data: chk } = await db.rpc("api_key_check", { p_key: key });
  if (!chk) return fail(401, "Missing or invalid Bearer API key");
  ctx.userId = String(chk.user_id); ctx.keyId = String(chk.key_id);
  if (chk.paused) return fail(403, "This API key is paused. Please contact support.");
  if (chk.rate) return fail(429, `Too many requests. Your limit is ${Number(chk.limit) || 60} req/min`);
  const userId = String(chk.user_id), keyId = String(chk.key_id);
  // Sandbox: the "X-Sandbox" header decides when sent (1 = Sandbox, 0 = Production), else the customer's switch.
  const hdr = (req.headers.get("x-sandbox") || "").trim().toLowerCase();
  const sandbox = ["1", "true", "yes", "on"].includes(hdr) ? true : ["0", "false", "no", "off"].includes(hdr) ? false : !!chk.sandbox;
  // Logged as Sandbox: a Sandbox submit, a SBX- file, or an answer that says "sandbox": true.
  ctx.sandbox = (sandbox && path === "/v1/scan/submit") || isSbx(url.searchParams.get("file_id") || "");

  if (path === "/v1/account/balance" && req.method === "GET") {
    const b = await balanceOf(db, userId);
    return json({ success: true, sandbox, status: "Active", available_credits: b.available_credits ?? 0,
      total_credits: b.total_credits ?? 0, used_credits: b.used_credits ?? 0 });
  }
  if (path === "/v1/scan/submit" && req.method === "POST") return await submit(req, db, userId, keyId, sandbox);
  if (path === "/v1/scan/status" && req.method === "GET") return await status(url, db, userId);
  if (path === "/v1/scan/download" && req.method === "GET") return await download(url, db, userId);
  if (path === "/v1/scan/delete" && (req.method === "POST" || req.method === "DELETE")) return await removeFile(req, url, db, userId);
  if (path === "/v1/scan/highlights" && (req.method === "POST" || req.method === "GET")) return await highlights(req, url, db, userId);
  return fail(404, "Unknown endpoint.");
}

async function logRequest(req: Request, ctx: Ctx, res: Response, ms: number) {
  try {
    let error: string | null = null, fileId: string | null = null, customId: string | null = null;
    if ((res.headers.get("content-type") || "").includes("application/json")) {
      const body = await res.clone().json().catch(() => null) as Record<string, unknown> | null;
      if (body) {
        if (body.success === false && body.error) error = String(body.error).slice(0, 300);
        if (body.file_id) fileId = String(body.file_id).slice(0, 60);
        if (body.sandbox === true) ctx.sandbox = true;
        if (body.custom_id) customId = String(body.custom_id).slice(0, 100);
      }
    }
    const url = new URL(req.url);
    if (!fileId && url.searchParams.get("file_id")) fileId = String(url.searchParams.get("file_id")).slice(0, 60);
    const ip = (req.headers.get("x-forwarded-for") || req.headers.get("cf-connecting-ip") || "").split(",")[0].trim() || null;
    const db = createClient(SUPABASE_URL, SERVICE_KEY);
    const { error: insErr } = await db.from("api_requests").insert({
      user_id: ctx.userId, key_id: ctx.keyId, key_prefix: ctx.keyPrefix, method: req.method,
      endpoint: ctx.path.slice(0, 80), status: res.status, ms: Math.round(ms), error, ip, file_id: fileId, custom_id: customId, sandbox: ctx.sandbox,
    });
    if (insErr) console.error("pk-api: request log failed", insErr.message);
  } catch (e) { console.error("pk-api: request log failed", String(e)); }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const t0 = performance.now();
  const ctx: Ctx = { userId: null, keyId: null, keyPrefix: null, path: "/", sandbox: false };
  let res: Response;
  try {
    res = await handle(req, ctx);
  } catch (e) {
    console.error("pk-api error", e);
    res = fail(500, "Internal server error");
  }
  // Logged after the answer is ready; the customer does not wait for it.
  const job = logRequest(req, ctx, res, performance.now() - t0);
  // deno-lint-ignore no-explicit-any
  const rt = (globalThis as any).EdgeRuntime;
  if (rt && typeof rt.waitUntil === "function") rt.waitUntil(job); else await job;
  return res;
});

// ════════════════════════ Sandbox (test mode) ════════════════════════
// A Sandbox file is checked by this API like a real one (key, fields, format, size) but is never sent to
// TurniScan, uses no credit and is not stored. Only a small record is kept (api_sandbox_files, 7 days) so
// status, download, highlights, delete and the webhook answer like a real file, with fixed sample results:
// Pending (first 5 s), Processing (until 30 s), then Completed. File ids start with "SBX-".
const SBX_PENDING_MS = 5_000, SBX_DONE_MS = 30_000, SBX_HL_MS = 20_000;
const SBX_SIM = 14, SBX_AI = 12;
const isSbx = (id: string) => /^SBX-/i.test(id);

function sbxId(): string {
  const d = new Date(), p = (n: number) => String(n).padStart(2, "0");
  const abc = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789", r = crypto.getRandomValues(new Uint8Array(6));
  return `SBX-${String(d.getUTCFullYear()).slice(2)}${p(d.getUTCMonth() + 1)}${p(d.getUTCDate())}-${[...r].map((b) => abc[b % abc.length]).join("")}`;
}

// deno-lint-ignore no-explicit-any
function sbxState(s: any) {
  const age = Date.now() - Date.parse(s.created_at);
  const status = age < SBX_PENDING_MS ? "Pending" : age < SBX_DONE_MS ? "Processing" : "Completed";
  const done = status === "Completed";
  const ai = s.check_type !== "sim_only";
  let hl: string | null = null;
  if (done && ai && AI_HIGHLIGHTS_READY) {
    if (s.ai_highlights) hl = "Completed";
    else if (s.highlights_requested_at) hl = Date.now() - Date.parse(s.highlights_requested_at) < SBX_HL_MS ? "Processing" : "Completed";
    else hl = "Available";
  }
  return { status, done, ai, hl };
}

// deno-lint-ignore no-explicit-any
function sbxResult(s: any) {
  const st = sbxState(s), fid = encodeURIComponent(s.display_id), live = st.done && !s.deleted_at;
  return {
    st,
    body: {
      file_id: s.display_id, filename: s.file_name, custom_id: s.custom_id, status: st.status,
      similarity_score: st.done ? SBX_SIM : null,
      ai_score: st.done && st.ai ? SBX_AI : null,
      word_count: st.done ? s.word_count : null,
      download_url: live ? `${PUBLIC_BASE}/scan/download?file_id=${fid}` : null,
      ai_download_url: live && st.ai ? `${PUBLIC_BASE}/scan/download?file_id=${fid}&report_type=ai` : null,
      ai_highlights_url: live && st.hl === "Completed" ? `${PUBLIC_BASE}/scan/download?file_id=${fid}&report_type=highlights` : null,
    } as Record<string, unknown>,
  };
}

// deno-lint-ignore no-explicit-any
async function sbxSubmit(db: Db, userId: string, keyId: string, f: any) {
  // Word count: counted for text and .txt files; a fixed sample (1,000) for other formats.
  const words = f.ext === "txt" ? (String(await f.file.text()).match(/\S+/g) || []).length : 1000;
  const row = {
    display_id: sbxId(), user_id: userId, key_id: keyId, file_name: f.file.name.slice(0, 200), custom_id: f.customId,
    check_type: f.checkType, word_count: words, options: f.options, ai_highlights: f.wantHl, webhook_url: f.webhookUrl,
  };
  const { data: s, error } = await db.from("api_sandbox_files").insert(row).select("*").single();
  if (error || !s) { console.error("pk-api: sandbox insert failed", error?.message); return fail(500, "Could not create the order."); }
  // The webhook goes out once the file is Completed (30 s), like a real result.
  const job = (async () => { await new Promise((r) => setTimeout(r, SBX_DONE_MS + 500)); await sbxWebhook(db, s.id); })();
  // deno-lint-ignore no-explicit-any
  const rt = (globalThis as any).EdgeRuntime;
  if (rt && typeof rt.waitUntil === "function") rt.waitUntil(job);
  const bal = await balanceOf(db, userId);
  return json({ success: true, sandbox: true, file_id: s.display_id, filename: s.file_name, custom_id: s.custom_id, status: "Pending",
    message: "Sandbox: file received. It is not checked and no credit was used; sample results are ready in about 30 seconds.",
    similarity_options: f.options, ai_highlights: f.wantHl,
    slots_remaining: f.checkType === "sim_only" ? (bal.plag_only_available ?? 0) : (bal.plag_ai_available ?? 0) });
}

async function sbxGet(db: Db, userId: string, fileId: string) {
  const { data } = await db.from("api_sandbox_files").select("*").eq("user_id", userId).eq("display_id", fileId.toUpperCase()).maybeSingle();
  return data;
}

async function sbxStatus(db: Db, userId: string, fileId: string) {
  const s = await sbxGet(db, userId, fileId);
  if (!s) return fail(404, "File not found.");
  const { st, body } = sbxResult(s);
  const out: Record<string, unknown> = { success: true, sandbox: true, ...body,
    ai_highlights_status: st.done && !s.deleted_at ? st.hl : null,
    completed_at: st.done ? Math.floor((Date.parse(s.created_at) + SBX_DONE_MS) / 1000) : null };
  if (st.done && s.deleted_at) out.message = "The reports were deleted (by /v1/scan/delete, or automatically 24 hours after delivery).";
  // The webhook, if the background send did not run.
  if (st.done && !s.webhook_sent_at) {
    const job = sbxWebhook(db, s.id);
    // deno-lint-ignore no-explicit-any
    const rt = (globalThis as any).EdgeRuntime;
    if (rt && typeof rt.waitUntil === "function") rt.waitUntil(job); else await job;
  }
  return json(out);
}

async function sbxDownload(db: Db, userId: string, fileId: string, type: string) {
  const s = await sbxGet(db, userId, fileId);
  if (!s) return fail(404, "File not found.");
  const { st } = sbxResult(s);
  if (!st.done) return fail(409, "The report is not ready yet.");
  if (s.deleted_at) return fail(410, "The reports were deleted (by /v1/scan/delete, or automatically 24 hours after delivery).");
  const hl = ["highlights", "ai_highlights"].includes(type);
  if (type === "ai" && !st.ai) return fail(404, "There is no AI report for this file.");
  if (hl && st.hl !== "Completed") return fail(404, "There is no AI highlights report for this file.");
  const kind = hl ? "AI Highlights Report" : type === "ai" ? "AI Writing Report" : "Similarity Report";
  const score = hl ? `AI score: ${SBX_AI}% (sample value)` : type === "ai" ? `AI score: ${SBX_AI}% (sample value)` : `Similarity: ${SBX_SIM}% (sample value)`;
  const pdf = sbxPdf([
    ["PK Checker - Sandbox Test Report", 20],
    ["", 12],
    [`Report type: ${kind}`, 12],
    [`File: ${s.file_name}`, 12],
    [`File ID: ${s.display_id}`, 12],
    [score, 12],
    ["", 12],
    ["This is a sample file from Sandbox mode. It is not a real Turnitin report:", 11],
    ["the document was not checked and no credit was used.", 11],
    ["Switch to Production mode on the Developer API page to check real files.", 11],
  ]);
  const name = `${s.display_id}-${hl ? "AI-Highlights" : type === "ai" ? "AI" : "Similarity"}-Report.pdf`;
  return new Response(pdf, { headers: { ...CORS, "Content-Type": "application/pdf", "Content-Disposition": `attachment; filename="${name}"` } });
}

async function sbxHighlights(db: Db, userId: string, fileId: string) {
  const s = await sbxGet(db, userId, fileId);
  if (!s) return fail(404, "File not found.");
  const { st } = sbxResult(s);
  if (!st.done) return fail(409, "The check is not completed yet.");
  if (s.deleted_at) return fail(410, "The reports were deleted (by /v1/scan/delete, or automatically 24 hours after delivery).");
  const base = { sandbox: true, file_id: s.display_id, filename: s.file_name };
  if (!st.ai || !st.hl) return fail(422, "AI Highlights is only made for completed AI checks whose AI score is *% or 1-19% and that are under 22,000 words.", base);
  if (st.hl === "Completed") {
    return json({ success: true, ...base, status: "Completed",
      ai_highlights_url: `${PUBLIC_BASE}/scan/download?file_id=${encodeURIComponent(s.display_id)}&report_type=highlights` });
  }
  if (st.hl === "Available") await db.from("api_sandbox_files").update({ highlights_requested_at: new Date().toISOString() }).eq("id", s.id);
  return json({ success: true, ...base, status: "Processing", ai_highlights_url: null,
    message: "AI Highlights requested. Check /v1/scan/status: ai_highlights_url appears when the report is ready (usually within 15 minutes)." }, 202);
}

async function sbxDelete(db: Db, userId: string, fileId: string) {
  const s = await sbxGet(db, userId, fileId);
  if (!s) return fail(404, "File not found.");
  if (!sbxResult(s).st.done) return fail(409, "The file is still being checked. Delete it once it is completed or failed.");
  let at = s.deleted_at;
  if (!at) { at = new Date().toISOString(); await db.from("api_sandbox_files").update({ deleted_at: at }).eq("id", s.id); }
  return json({ success: true, sandbox: true, file_id: s.display_id, filename: s.file_name, status: "Deleted",
    message: "File and generated reports permanently deleted from server storage.", deleted_at: Math.floor(Date.parse(at) / 1000) });
}

// Sent once (no retries in Sandbox), signed like a real delivery, with "sandbox": true.
async function sbxWebhook(db: Db, id: string) {
  try {
    // Claimed first, so the background send and a status call never both send it.
    const { data: s } = await db.from("api_sandbox_files").update({ webhook_sent_at: new Date().toISOString() })
      .eq("id", id).is("webhook_sent_at", null).select("*").maybeSingle();
    if (!s) return;
    const { data: w } = await db.from("api_webhooks").select("webhook_url, signing_secret").eq("user_id", s.user_id).maybeSingle();
    const target = safeHookUrl(s.webhook_url || w?.webhook_url || "");
    if (!target) return;
    const { body: res } = sbxResult(s);
    const payload = { event: "scan.completed", sandbox: true, ...res, filename: undefined, sent_at: Math.floor(Date.now() / 1000) };
    const body = JSON.stringify(payload);
    const headers: Record<string, string> = { "Content-Type": "application/json", "X-PKChecker-Event": "scan.completed",
      "X-PKChecker-Delivery": `${s.display_id}-1`, "X-PKChecker-Sandbox": "1", "User-Agent": "PKChecker-Webhook/1.0" };
    if (w?.signing_secret) {
      const ts = Math.floor(Date.now() / 1000);
      const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(w.signing_secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
      const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${ts}.${body}`));
      headers["X-PKChecker-Signature"] = `t=${ts},v1=${[...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, "0")).join("")}`;
    }
    let code = 0;
    try {
      const r = await fetch(target, { method: "POST", redirect: "manual", headers, body, signal: AbortSignal.timeout(10000) });
      code = r.status; await r.body?.cancel();
    } catch (e) { console.error("pk-api: sandbox webhook failed", s.display_id, String(e)); }
    await db.from("api_sandbox_files").update({ webhook_status: code }).eq("id", s.id);
  } catch (e) { console.error("pk-api: sandbox webhook error", id, String(e)); }
}

// A small one-page PDF (Helvetica, A4). Text outside Latin-1 is shown as "?".
function sbxPdf(lines: [string, number][]): Uint8Array {
  const esc = (t: string) => t.replace(/[^\x20-\x7e]/g, "?").replace(/([\\()])/g, "\\$1");
  let y = 780;
  const ops = lines.map(([t, size]) => { const s = `BT /F1 ${size} Tf 56 ${y} Td (${esc(t)}) Tj ET`; y -= size + 10; return s; }).join("\n");
  const content = `0.93 0.95 1 rg 0 742 595 100 re f 0 0 0 rg\n${ops}`;
  const objs = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    `<< /Length ${content.length} >>\nstream\n${content}\nendstream`,
  ];
  let out = "%PDF-1.4\n";
  const offs: number[] = [];
  objs.forEach((o, i) => { offs.push(out.length); out += `${i + 1} 0 obj\n${o}\nendobj\n`; });
  const xref = out.length;
  out += `xref\n0 ${objs.length + 1}\n0000000000 65535 f \n${offs.map((o) => String(o).padStart(10, "0") + " 00000 n \n").join("")}`;
  out += `trailer\n<< /Size ${objs.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return new TextEncoder().encode(out);
}
