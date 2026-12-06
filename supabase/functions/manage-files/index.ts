import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const BUCKET = "order-reports";
const SOURCE_BUCKET = "order-source-files";
const SOURCE_RETENTION_MS = 24 * 60 * 60 * 1000;   // the original upload is kept 24 hours
const FINAL_STATUSES = ["completed", "error", "rejected", "failed_invalid", "cancelled"];
const TURNISCAN_API_KEY = Deno.env.get("TURNISCAN_API_KEY") ?? "";
const TURNISCAN_BASE = "https://turniscan.com/v1";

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


const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// Removes an order's report files from storage, then marks the order purged.
// The order row stays, for billing history.
async function purgeOrder(admin: ReturnType<typeof createClient>, orderId: string): Promise<number> {
  // The customer's original upload (source copy) goes too.
  const { data: srcRow } = await admin.from("orders").select("source_file_path").eq("id", orderId).maybeSingle();
  if (srcRow?.source_file_path) {
    const { error: srcErr } = await admin.storage.from(SOURCE_BUCKET).remove([srcRow.source_file_path]);
    if (srcErr) throw srcErr;
    const { error: srcDbErr } = await admin.from("orders").update({ source_file_path: null }).eq("id", orderId);
    if (srcDbErr) throw srcDbErr;
  }
  const paths: string[] = [];
  // "" = reports an admin uploaded before they were filed with the API ones (<order>/<file>).
  for (const folder of ["sim-reports", "ai-reports", "ai-highlights", ""]) {
    const dir = folder ? `${folder}/${orderId}` : orderId;
    const { data, error } = await admin.storage.from(BUCKET).list(dir, { limit: 100 });
    if (error) throw error;
    for (const f of data ?? []) {
      if (f.name && f.id) paths.push(`${dir}/${f.name}`);   // f.id is null for sub-folders
    }
  }
  if (paths.length) {
    const { error } = await admin.storage.from(BUCKET).remove(paths);
    if (error) throw error;
  }
  const { error: markErr } = await admin.rpc("mark_order_purged", { p_order_id: orderId });
  if (markErr) throw markErr;
  return paths.length;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });

  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

  try {
    const body = await req.json();
    const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

    // Scheduled purge: only touches orders finished more than 24 hours ago.
    if (body.action === "purge_due") {
      // Only the database's own scheduler may call this (it sends the internal secret).
      const sent = req.headers.get("x-internal-secret") ?? "";
      const { data: expected } = await admin.rpc("get_internal_cron_secret");
      if (!expected || sent !== expected) return json({ success: false, error: "Forbidden" }, 403);
      const { data: due, error } = await admin.rpc("orders_due_for_purge");
      if (error) throw error;
      let purgedFiles = 0;
      for (const row of due ?? []) {
        purgedFiles += await purgeOrder(admin, row.id);
      }
      return json({ success: true, orders: (due ?? []).length, files: purgedFiles });
    }

    // Scheduled cleanup of the original uploads older than 24 hours (internal secret, as purge_due).
    if (body.action === "purge_sources") {
      const sent = req.headers.get("x-internal-secret") ?? "";
      const { data: expected } = await admin.rpc("get_internal_cron_secret");
      if (!expected || sent !== expected) return json({ success: false, error: "Forbidden" }, 403);
      const cutoff = new Date(Date.now() - SOURCE_RETENTION_MS).toISOString();
      const { data: rows, error } = await admin
        .from("orders")
        .select("id, source_file_path")
        .not("source_file_path", "is", null)
        .in("status", FINAL_STATUSES)
        .lt("submitted_at", cutoff)
        .limit(500);
      if (error) throw error;
      let removed = 0;
      for (const r of rows ?? []) {
        const { error: rmErr } = await admin.storage.from(SOURCE_BUCKET).remove([r.source_file_path]);
        if (rmErr) { console.error("manage-files: source remove failed", r.id, rmErr.message); continue; }
        const { error: upErr } = await admin.from("orders").update({ source_file_path: null }).eq("id", r.id);
        if (upErr) { console.error("manage-files: source path not cleared", r.id, upErr.message); continue; }
        removed++;
      }
      return json({ success: true, found: (rows ?? []).length, removed });
    }

    // Moves report folders of orders that no longer exist into Deleted/<folder>/ (nothing is deleted).
    // Internal secret only; each folder must be an order id with no order row.
    if (body.action === "move_orphans_to_deleted") {
      const sent = req.headers.get("x-internal-secret") ?? "";
      const { data: expected } = await admin.rpc("get_internal_cron_secret");
      if (!expected || sent !== expected) return json({ success: false, error: "Forbidden" }, 403);
      const folders: string[] = Array.isArray(body.folders) ? body.folders.filter((f: unknown) => typeof f === "string" && /^[0-9a-f-]{36}$/.test(f)) : [];
      const moved: string[] = [], skipped: string[] = [];
      for (const folder of folders) {
        const { data: exists } = await admin.from("orders").select("id").eq("id", folder).maybeSingle();
        if (exists) { skipped.push(folder + " (order exists)"); continue; }
        const { data: files, error } = await admin.storage.from(BUCKET).list(folder, { limit: 100 });
        if (error) throw error;
        for (const f of files ?? []) {
          if (!f.name || !f.id) continue;
          const { error: mvErr } = await admin.storage.from(BUCKET).move(`${folder}/${f.name}`, `Deleted/${folder}/${f.name}`);
          if (mvErr) skipped.push(`${folder}/${f.name}: ${mvErr.message}`); else moved.push(`${folder}/${f.name}`);
        }
      }
      return json({ success: true, moved, skipped });
    }

    // Permanently removes original uploads that no order points to (approved by the owner).
    // Internal secret only; each path is checked again before it is removed.
    if (body.action === "delete_orphan_sources") {
      const sent = req.headers.get("x-internal-secret") ?? "";
      const { data: expected } = await admin.rpc("get_internal_cron_secret");
      if (!expected || sent !== expected) return json({ success: false, error: "Forbidden" }, 403);
      const paths: string[] = Array.isArray(body.paths) ? body.paths.filter((p: unknown) => typeof p === "string" && /^[0-9a-f-]{36}\/[^/]+$/.test(p)) : [];
      const removed: string[] = [], skipped: string[] = [];
      for (const p of paths) {
        const { data: used, error: qErr } = await admin.from("orders").select("id").eq("source_file_path", p).limit(1);
        if (qErr || !used || used.length) { skipped.push(p + (qErr ? `: ${qErr.message}` : " (order uses it)")); continue; }
        const { error: rmErr } = await admin.storage.from(SOURCE_BUCKET).remove([p]);
        if (rmErr) skipped.push(`${p}: ${rmErr.message}`); else removed.push(p);
      }
      return json({ success: true, removed: removed.length, skipped });
    }

    // Customer delete: only their own order, and only once the check has finished.
    if (body.action === "delete") {
      const authHeader = req.headers.get("Authorization");
      if (!authHeader) return json({ success: false, error: "Unauthorized" }, 401);
      const caller = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
        global: { headers: { Authorization: authHeader } },
      });
      const { data: userData, error: userErr } = await caller.auth.getUser();
      if (userErr || !userData?.user) return json({ success: false, error: "Unauthorized" }, 401);

      const { data: order } = await admin
        .from("orders")
        .select("id, user_id, status, purged_at, external_order_id, provider_deleted_at")
        .eq("id", body.order_id)
        .maybeSingle();
      if (!order || order.user_id !== userData.user.id) return json({ success: false, error: "Not found" }, 404);
      // Remembered so the file stays out of My Files (testing accounts still list auto-removed ones).
      const markDeleted = () => admin.from("orders").update({ customer_deleted_at: new Date().toISOString() }).eq("id", order.id);
      if (order.purged_at) {
        // Reports already gone: make sure the original upload is gone too.
        const { data: src } = await admin.from("orders").select("source_file_path").eq("id", order.id).maybeSingle();
        if (src?.source_file_path) {
          const { error: rmErr } = await admin.storage.from(SOURCE_BUCKET).remove([src.source_file_path]);
          if (!rmErr) await admin.from("orders").update({ source_file_path: null }).eq("id", order.id);
        }
        await markDeleted();
        return json({ success: true, alreadyDeleted: true });
      }
      if (!FINAL_STATUSES.includes(order.status)) {
        return json({ success: false, code: "STILL_PROCESSING" }, 409);
      }

      await purgeOrder(admin, order.id);
      await markDeleted();
      // The customer deleted it: the copy at TurniScan goes too (best effort, never blocks the delete).
      if (order.external_order_id && !order.provider_deleted_at && TURNISCAN_API_KEY) {
        if (await deleteAtProvider(order.external_order_id)) {
          await admin.from("orders").update({ provider_deleted_at: new Date().toISOString() }).eq("id", order.id);
        }
      }
      return json({ success: true });
    }

    return json({ success: false, error: "Unknown action" }, 400);
  } catch (err) {
    console.error("manage-files error:", err);
    return json({ success: false, error: "Internal server error" }, 500);
  }
});
