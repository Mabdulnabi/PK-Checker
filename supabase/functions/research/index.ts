// Research Assistant: the customer's tools run on the SciSpace API (search + agent tasks).
// The API key stays here (secret SCISPACE_API_KEY). Points are taken by rs_start and given back by rs_finish on failure.
// Actions:
//   start (JSON or multipart with "file"): {tool, query, style, lang} -> {run_id, status}
//   poll  {run_id}: follows the SciSpace task and closes the run when it ends -> the run
//   file  {run_id, file_id}: downloads a file the task produced (table, PDF...)
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const SCISPACE_API_KEY = Deno.env.get("SCISPACE_API_KEY") || "";
const BASE = "https://api.scispace.com/v1";
const VERSION = "2026-10-19";
const MAX_FILE = 20 * 1024 * 1024;

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Expose-Headers": "content-disposition",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

const TOOLS = new Set(["search", "summary", "compare", "review", "litreview", "cite", "journal", "chat", "flash", "verify", "claim"]);
const FILE_TOOLS = new Set(["summary", "review", "chat", "flash", "verify"]);
// Tools that need the customer's text as well as (or instead of) a file.
const NEEDS_QUERY = new Set(["chat", "journal", "claim"]);

// deno-lint-ignore no-explicit-any
type J = any;

async function sci(path: string, init: RequestInit = {}): Promise<{ ok: boolean; status: number; body: J; code?: string }> {
  const headers = new Headers(init.headers || {});
  headers.set("api-key", SCISPACE_API_KEY);
  headers.set("SciSpace-Version", VERSION);
  for (let attempt = 0; attempt < 3; attempt++) {
    let res: Response;
    try {
      res = await fetch(BASE + path, { ...init, headers, signal: AbortSignal.timeout(60_000) });
    } catch (_e) {
      if (attempt < 2 && (init.method || "GET") === "GET") { await new Promise((r) => setTimeout(r, 1500 * (attempt + 1))); continue; }
      return { ok: false, status: 0, body: null, code: "NETWORK_ERROR" };
    }
    const body = await res.json().catch(() => null);
    if (res.ok) return { ok: true, status: res.status, body };
    const code = String(body?.error?.code || `HTTP_${res.status}`);
    const retry = ["rate_limit_exceeded", "internal_error", "service_unavailable"].includes(code);
    if (retry && attempt < 2) {
      const wait = Math.min(10, Number(res.headers.get("Retry-After")) || 2 * (attempt + 1));
      await new Promise((r) => setTimeout(r, wait * 1000)); continue;
    }
    console.error("scispace", path, res.status, code, res.headers.get("Request-Id"));
    return { ok: false, status: res.status, body, code };
  }
  return { ok: false, status: 0, body: null, code: "FAILED" };
}

const LANG_LINE: Record<string, string> = {
  ar: "Write the whole answer in formal Modern Standard Arabic. Keep paper titles, author names and the reference list in their original language.",
  en: "Write the whole answer in clear academic English.",
};

function taskBody(tool: string, q: string, lang: string, style: string, filePath: string | null, runId: string, prev = ""): J {
  const filePaths = [filePath];
  const L = LANG_LINE[lang] || LANG_LINE.en;
  const params: J = { citation_style: style === "apa" ? "apa" : "ieee" };
  let query = ""; let sources: J[] | undefined;
  if (tool === "summary") {
    query = `Summarise the uploaded document for a university student. Use these headings: Overview; Aims and research questions; Methodology; Key findings; Limitations; Key takeaways (5 to 8 bullet points). Base everything on the document only.${q ? `\nThe reader's note: ${q}` : ""}\n${L}`;
    sources = [{ type: "files", paths: [filePath] }];
  } else if (tool === "review") {
    query = `Act as three independent peer reviewers of the uploaded manuscript before it is submitted. For each reviewer give: summary of the work, strengths, weaknesses, comments on methodology, on the use of sources and references, and on clarity and structure. Then give one combined list of concrete revisions ordered by priority, and an overall verdict (accept / minor revisions / major revisions). Do not rewrite the manuscript.${q ? `\nThe author's note: ${q}` : ""}\n${L}`;
    sources = [{ type: "files", paths: [filePath] }];
  } else if (tool === "compare") {
    query = `Find the most relevant peer-reviewed papers on this topic and compare them: ${q}\nGive a short synthesis of where they agree and disagree, and the research gaps.\n${L}`;
    sources = [{ type: "papers", paper_count: 30 }];
    params.extraction_fields = [
      { name: "Method", description: "Study design and methods" },
      { name: "Data", description: "Sample, data set or population" },
      { name: "Key findings", description: "Main results in one or two sentences" },
      { name: "Limitations", description: "Main limitations stated or evident" },
    ];
  } else if (tool === "litreview") {
    query = `Write a structured literature review on: ${q}\nUse these sections: Introduction; thematic sections that group the literature; Research gaps; Conclusion. Cite the papers in the text and end with the reference list.\n${L}`;
    sources = [{ type: "papers", paper_count: 120 }];
  } else if (tool === "journal") {
    query = `Recommend the most suitable peer-reviewed journals to submit the manuscript described by this abstract. Look at where closely related work has been published recently.\nAbstract:\n${q}\nGive a ranked markdown table of 8 to 10 journals with the columns: Journal; Publisher; Why it fits (one sentence); Example related paper published there [cite it]; Open access (yes/no/hybrid). Then give 3 short tips for choosing between the top choices. Do not invent impact factors or acceptance rates.\n${L}`;
    sources = [{ type: "papers", paper_count: 40 }];
  } else if (tool === "claim") {
    query = `Evaluate this claim against the published research: "${q}"\nStart with a one-line verdict: Supported, Partly supported, Contested, or Not supported. Then give a markdown table of the most relevant studies with the columns: Study [cite it]; Design and sample; Finding; Supports / Contradicts / Mixed. End with a short paragraph on the strength of the evidence and its limits.\n${L}`;
    sources = [{ type: "papers", paper_count: 30 }];
  } else if (tool === "chat") {
    query = `Answer the question below using only the uploaded document(s). Cite the document and page for every point. If the answer is not in the document, say so plainly.${prev ? `\nEarlier in this conversation:\n${prev}` : ""}\nQuestion: ${q}\n${L}`;
    sources = [{ type: "files", paths: filePaths }];
  } else if (tool === "flash") {
    query = `Turn the uploaded paper into 12 to 16 study flashcards covering: the research question, background, methods, sample and data, key findings with their numbers, limitations and implications. Write every card on two lines exactly like this, keeping the markers "Q:" and "A:" in English even when the text is in another language:\nQ: the question\nA: a short answer (one to three sentences) with a brief supporting quote from the paper\nLeave one empty line between cards. Do not add anything before or after the cards.\n${L}`;
    sources = [{ type: "files", paths: filePaths }];
  } else if (tool === "verify") {
    query = `Check every reference in the uploaded manuscript. For each reference find out: (1) does the cited work really exist; (2) are its details correct (authors, year, title, journal, DOI); (3) does it support the sentence where the manuscript cites it. Give a markdown table with the columns: #; Reference (short); Exists (Yes/No/Unclear); Details correct (Yes / what is wrong); Supports the claim (Yes/Partly/No/Not checked); Note. After the table, list the references that need fixing, with the corrected details where you found them.${q ? `\nThe author's note: ${q}` : ""}\n${L}`;
    sources = [{ type: "files", paths: filePaths }];
  } else if (tool === "cite") {
    query = `Find peer-reviewed papers that support the claims in the passage below. For each claim, quote it briefly and list the 1 to 3 best supporting papers, citing them.\nPassage:\n${q}\n${L}`;
    sources = [{ type: "papers", paper_count: 20 }];
  }
  return { input: { query, parameters: params }, sources, metadata: { pk_run: runId } };
}

// Search API result -> the fields the page shows and formats references from.
function slimPaper(p: J) {
  const authors = (p?.authors?.data || []).map((a: J) => a?.name).filter(Boolean);
  return {
    id: p?.id, title: p?.title || "", year: p?.year ?? null, doi: p?.doi || null,
    journal: p?.journal?.name || p?.conference?.name || null, authors,
    url: p?.open_access_url || p?.fulltext_url || (p?.doi ? `https://doi.org/${p.doi}` : null),
    tldr: p?.tldr || null, abstract: typeof p?.abstract === "string" ? p.abstract.slice(0, 1500) : null,
    citations: p?.citation_count ?? null, oa: !!p?.is_open_access, type: p?.publication_type || null,
  };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "METHOD_NOT_ALLOWED" }, 405);

  const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, { auth: { persistSession: false } });
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  const { data: auth } = await admin.auth.getUser(token);
  const user = auth?.user;
  if (!user) return json({ error: "UNAUTHORIZED" }, 401);

  // Body: multipart (a file tool) or JSON.
  let body: J = {}; let file: File | null = null;
  const ct = req.headers.get("content-type") || "";
  if (ct.includes("multipart/form-data")) {
    const fd = await req.formData().catch(() => null);
    if (!fd) return json({ error: "BAD_REQUEST" }, 400);
    for (const [k, v] of fd.entries()) { if (k === "file" && v instanceof File) file = v; else body[k] = String(v); }
  } else body = await req.json().catch(() => ({}));
  const action = String(body.action || "start");

  // ---- poll: follow a run that is still open ----
  if (action === "poll") {
    const { data: run } = await admin.from("rs_runs").select("id,user_id,status,provider_task_id,created_at").eq("id", body.run_id).maybeSingle();
    if (!run || run.user_id !== user.id) return json({ error: "NOT_FOUND" }, 404);
    if (run.status === "running" && run.provider_task_id) {
      const r = await sci(`/tasks/${encodeURIComponent(run.provider_task_id)}`);
      if (r.ok) {
        const st = String(r.body?.status || "");
        const last = r.body?.runs?.data?.[0] || {};
        const cost = Number(r.body?.usage?.cost ?? last?.usage?.cost ?? NaN);
        const out = last?.output || {};
        const text = typeof out.text === "string" ? out.text : "";
        const meta = {
          citations: Array.isArray(out.citations) ? out.citations : [],
          artifacts: (Array.isArray(out.artifacts) ? out.artifacts : []).map((a: J) => ({ id: a.id, name: a.name, mime: a.mime_type, size: a.size_bytes })),
          stop_reason: last?.stop_reason || null,
        };
        if (st === "completed" || (st === "incomplete" && text.trim() && last?.stop_reason !== "content_blocked")) {
          await admin.rpc("rs_finish", { p_run: run.id, p_ok: true, p_text: text, p_output: { ...meta, partial: st === "incomplete" }, p_cost: isNaN(cost) ? null : cost, p_error: null });
        } else if (["failed", "cancelled", "incomplete"].includes(st)) {
          const code = st === "incomplete" ? (last?.stop_reason === "content_blocked" ? "CONTENT_BLOCKED" : "INCOMPLETE") : String(last?.error?.code || st).toUpperCase();
          await admin.rpc("rs_finish", { p_run: run.id, p_ok: false, p_text: null, p_output: meta, p_cost: isNaN(cost) ? null : cost, p_error: code });
        }
      } else if (r.status === 404) {
        await admin.rpc("rs_finish", { p_run: run.id, p_ok: false, p_text: null, p_output: null, p_cost: null, p_error: "TASK_NOT_FOUND" });
      }
    } else if (run.status === "running" && Date.now() - new Date(run.created_at).getTime() > 10 * 60_000) {
      // Never reached SciSpace (no task id) and is old: close it and give the points back.
      await admin.rpc("rs_finish", { p_run: run.id, p_ok: false, p_text: null, p_output: null, p_cost: null, p_error: "STALE" });
    }
    const { data: full } = await admin.from("rs_runs")
      .select("id,display_id,tool,status,title,input,points,refunded,error_code,output_text,output,created_at,finished_at").eq("id", run.id).maybeSingle();
    return json(full);
  }

  // ---- file: download something the task produced ----
  if (action === "file") {
    const { data: run } = await admin.from("rs_runs").select("user_id,output").eq("id", body.run_id).maybeSingle();
    if (!run || run.user_id !== user.id) return json({ error: "NOT_FOUND" }, 404);
    const a = (run.output?.artifacts || []).find((x: J) => x.id === body.file_id);
    if (!a) return json({ error: "NOT_FOUND" }, 404);
    const res = await fetch(`${BASE}/files/${encodeURIComponent(a.id)}/content`, { headers: { "api-key": SCISPACE_API_KEY, "SciSpace-Version": VERSION } });
    if (!res.ok) return json({ error: res.status === 404 ? "FILE_EXPIRED" : "FAILED" }, res.status === 404 ? 404 : 502);
    return new Response(res.body, { headers: { ...CORS, "Content-Type": a.mime || "application/octet-stream",
      "Content-Disposition": `attachment; filename*=UTF-8''${encodeURIComponent(a.name || "file")}` } });
  }

  // ---- start ----
  if (!SCISPACE_API_KEY) return json({ error: "NOT_CONFIGURED" }, 503);
  const { data: cfg } = await admin.from("rs_settings").select("is_public").eq("id", 1).maybeSingle();
  if (!cfg?.is_public) {
    const { data: tester } = await admin.from("tester_accounts").select("user_id").eq("user_id", user.id).maybeSingle();
    if (!tester) return json({ error: "NOT_AVAILABLE" }, 403);
  }
  const tool = String(body.tool || "");
  if (!TOOLS.has(tool)) return json({ error: "BAD_TOOL" }, 400);
  const q = typeof body.query === "string" ? body.query.replace(/\r\n/g, "\n").trim().slice(0, 6000) : "";
  const lang = body.lang === "ar" ? "ar" : "en";
  const style = body.style === "apa" ? "apa" : "ieee";
  // Chat follow-up: ask again about the file of an earlier chat run (no new upload).
  let reusePath: string | null = null, prevTurns = "", fromName: string | null = null;
  if (tool === "chat" && body.from_run && !file) {
    const { data: pr } = await admin.from("rs_runs").select("user_id,tool,input,output_text,title").eq("id", body.from_run).maybeSingle();
    if (!pr || pr.user_id !== user.id || pr.tool !== "chat" || !pr.input?.file_path) return json({ error: "NO_FILE" }, 400);
    reusePath = pr.input.file_path; fromName = pr.input.file_name || null;
    prevTurns = `Q: ${String(pr.input.query || "").slice(0, 500)}\nA: ${String(pr.output_text || "").slice(0, 1500)}`;
  }
  if (NEEDS_QUERY.has(tool) && q.length < (tool === "journal" ? 80 : 3)) return json({ error: "EMPTY_QUERY" }, 400);
  if (FILE_TOOLS.has(tool) && !reusePath) {
    if (!file) return json({ error: "NO_FILE" }, 400);
    if (file.size > MAX_FILE) return json({ error: "FILE_TOO_LARGE", max_mb: MAX_FILE / 1048576 }, 400);
    if (!/\.(pdf|docx?|txt|md|rtf|odt)$/i.test(file.name)) return json({ error: "BAD_FILE_TYPE" }, 400);
  } else if (q.length < 3) return json({ error: "EMPTY_QUERY" }, 400);

  const title = (tool === "chat" ? q : FILE_TOOLS.has(tool) ? (file?.name || fromName || q) : q).replace(/\s+/g, " ").slice(0, 200);
  const input = { query: q || null, lang, style, file_name: file?.name || fromName || null, from_run: reusePath ? body.from_run : null, ...(reusePath ? { file_path: reusePath } : {}), year_from: Number(body.year_from) || null, oa: body.oa === "true" || body.oa === true };
  const { data: start, error } = await admin.rpc("rs_start", { p_user: user.id, p_tool: tool, p_title: title, p_input: input });
  if (error) { console.error("rs_start", error.message); return json({ error: "SERVER_ERROR" }, 500); }
  if (start?.error) return json(start, start.error === "RUN_IN_PROGRESS" ? 429 : 400);
  const runId = start.run_id as string;
  const fail = async (code: string, cost: number | null = null) => {
    await admin.rpc("rs_finish", { p_run: runId, p_ok: false, p_text: null, p_output: null, p_cost: cost, p_error: code });
    return json({ error: code === "insufficient_balance" || code === "spend_limit_exceeded" ? "SERVICE_PAUSED" : "FAILED", run_id: runId }, 502);
  };

  // Search: answered at once ($0.015 a call).
  if (tool === "search") {
    const filters: J = {};
    if (input.year_from) filters.year = { gte: input.year_from };
    if (input.oa) filters.is_open_access = true;
    const r = await sci("/search", { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ query: q.slice(0, 2000), page_size: 10, ...(Object.keys(filters).length ? { filters } : {}) }) });
    if (!r.ok) return await fail(r.code || "FAILED");
    const papers = (r.body?.data || []).map(slimPaper);
    await admin.rpc("rs_finish", { p_run: runId, p_ok: true, p_text: null, p_output: { papers, total: r.body?.total ?? papers.length }, p_cost: 0.015, p_error: null });
    return json({ run_id: runId, status: "done" });
  }

  // Agent task: upload the file first when the tool needs one.
  let filePath: string | null = reusePath;
  if (file) {
    const safe = file.name.replace(/[\\/:*?"<>|]+/g, "_").slice(-120);
    filePath = `/pk/${runId}/${safe}`;
    const fd = new FormData();
    fd.append("path", filePath);
    fd.append("file", file, safe);
    const up = await sci("/files", { method: "POST", body: fd });
    if (!up.ok) return await fail(up.code || "UPLOAD_FAILED");
  }
  const t = await sci("/tasks", { method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify(taskBody(tool, q, lang, style, filePath, runId, prevTurns)) });
  if (!t.ok || !t.body?.id) return await fail(t.code || "TASK_FAILED");
  await admin.rpc("rs_set_task", { p_run: runId, p_task: t.body.id, p_input: filePath && !reusePath ? { file_path: filePath } : {} });
  return json({ run_id: runId, status: "running" });
});
