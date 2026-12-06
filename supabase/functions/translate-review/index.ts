import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// Translates reviews between Arabic and English (Google Translate's public endpoint, no key) and stores the
// result next to the original, so each visitor reads a review in their own language.
// Called by the database (trigger on public_reviews, internal secret) and once to translate older reviews.

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

type Lang = "ar" | "en";

// Arabic letters against Latin letters decides the review's language.
function detect(text: string): Lang | null {
  const ar = (text.match(/[\u0600-\u06FF]/g) ?? []).length;
  const en = (text.match(/[A-Za-z]/g) ?? []).length;
  if (!ar && !en) return null;
  return ar >= en ? "ar" : "en";
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

// Google's public translate addresses. Supabase's shared servers are rate-limited (429) on some of them
// (clients5 answered, the other two did not), so they are tried in turn, then again after a pause.
const ENDPOINTS: Array<(t: string, from: Lang, to: Lang) => Promise<Response>> = [
  (t, from, to) => fetch(`https://clients5.google.com/translate_a/t?client=dict-chrome-ex&sl=${from}&tl=${to}&q=${encodeURIComponent(t)}`,
    { signal: AbortSignal.timeout(15000) }),
  (t, from, to) => fetch(`https://translate.googleapis.com/translate_a/single?client=gtx&dt=t&sl=${from}&tl=${to}`, {
    method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded;charset=UTF-8" },
    body: new URLSearchParams({ q: t }), signal: AbortSignal.timeout(15000) }),
  (t, from, to) => fetch(`https://translate.google.com/translate_a/single?client=gtx&dt=t&sl=${from}&tl=${to}&q=${encodeURIComponent(t)}`,
    { signal: AbortSignal.timeout(15000) }),
];

// Both answer shapes: [[["part","src",...],...],...] and [["text","lang"]] / ["text"].
function parseGt(data: unknown): string {
  if (Array.isArray(data) && Array.isArray(data[0]) && Array.isArray(data[0][0])) {
    return (data[0] as unknown[][]).map((p) => String(p?.[0] ?? "")).join("");
  }
  if (Array.isArray(data)) {
    const first = data[0];
    if (Array.isArray(first)) return String(first[0] ?? "");
    if (typeof first === "string") return first;
  }
  return "";
}

async function gt(text: string, from: Lang, to: Lang): Promise<string | null> {
  const t = (text ?? "").trim();
  if (!t) return null;
  let last = "";
  for (let round = 0; round < 2; round++) {
    for (const call of ENDPOINTS) {
      try {
        const res = await call(t, from, to);
        if (!res.ok) { last = `translate ${res.status}`; continue; }
        const out = parseGt(await res.json()).trim();
        return out && out !== t ? out : null;
      } catch (e) { last = String(e); }
    }
    await sleep(2500);
  }
  throw new Error(last || "translate failed");
}

// deno-lint-ignore no-explicit-any
async function translateRow(admin: any, id: string) {
  const { data: r, error } = await admin.from("public_reviews")
    .select("id, title, comment, about, about_en").eq("id", id).maybeSingle();
  if (error) throw error;
  if (!r) return { id, skipped: "not found" };
  const patch: Record<string, unknown> = { translated_at: new Date().toISOString() };

  const main = `${r.title ?? ""} ${r.comment ?? ""}`;
  const orig = detect(main);
  if (orig) {
    const to: Lang = orig === "ar" ? "en" : "ar";
    patch.orig_lang = orig;
    patch.title_tr = r.title ? await gt(r.title, orig, to) : null;
    patch.comment_tr = r.comment ? await gt(r.comment, orig, to) : null;
  } else {
    patch.orig_lang = null; patch.title_tr = null; patch.comment_tr = null;
  }

  // "About" has an Arabic and an English column: one typed value fills the other.
  const about = (r.about ?? "").trim();
  if (about && !(r.about_en ?? "").trim()) {
    const al = detect(about);
    if (al === "en") { patch.about_en = about; patch.about = (await gt(about, "en", "ar")) ?? about; }
    else if (al === "ar") { patch.about_en = (await gt(about, "ar", "en")) ?? about; }
    else patch.about_en = about;
  }

  const { error: upErr } = await admin.from("public_reviews").update(patch).eq("id", id);
  if (upErr) throw upErr;
  return { id, orig_lang: patch.orig_lang };
}

Deno.serve(async (req: Request) => {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
  try {
    const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
    const sent = req.headers.get("x-internal-secret") ?? "";
    const { data: expected } = await admin.rpc("get_internal_cron_secret");
    if (!expected || sent !== expected) return json({ success: false, error: "Forbidden" }, 403);
    const body = await req.json().catch(() => ({}));

    // Which translate address answers from here (for checking a rate limit).
    if (body.action === "probe") {
      const out: Record<string, unknown> = {};
      for (let i = 0; i < ENDPOINTS.length; i++) {
        try { const r = await ENDPOINTS[i]("خدمة ممتازة", "ar", "en"); out[i] = r.status + " " + (r.ok ? parseGt(await r.json()) : ""); }
        catch (e) { out[i] = String(e); }
      }
      return json({ success: true, out });
    }
    if (body.action === "one" && typeof body.id === "string") {
      return json({ success: true, result: await translateRow(admin, body.id) });
    }
    // Older reviews (and any that failed before): everything not translated yet.
    if (body.action === "backfill") {
      const { data: rows, error } = await admin.from("public_reviews").select("id").is("translated_at", null).limit(40);
      if (error) throw error;
      const done: unknown[] = [], failed: string[] = [];
      for (const r of rows ?? []) {
        try { done.push(await translateRow(admin, r.id)); }
        catch (e) { failed.push(`${r.id}: ${String(e)}`); }
        await sleep(1200);   // gentle on the rate limit
      }
      return json({ success: true, translated: done.length, failed });
    }
    return json({ success: false, error: "Unknown action" }, 400);
  } catch (err) {
    console.error("translate-review error:", err);
    return json({ success: false, error: "Internal server error" }, 500);
  }
});
