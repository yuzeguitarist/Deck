// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import { validReport } from "./report.ts";

export interface Env {
  REPORTS: R2Bucket;
  UPLOAD_TOKEN: string; // Worker Secret
  READ_TOKEN?: string; // Optional secret for list/download APIs
}

const MAX_BYTES = 5 * 1024 * 1024; // 5 MB; raise if needed

function parseLimit(raw: string | null, fallback = 50, max = 200): number {
  const n = Number.parseInt(raw || "", 10);
  if (!Number.isFinite(n) || n <= 0) return fallback;
  return Math.min(n, max);
}

function safeDecodeURIComponent(raw: string): string | null {
  try {
    return decodeURIComponent(raw);
  } catch {
    return null;
  }
}

function isValidReportKey(key: string): boolean {
  if (!key || key.length > 512) return false;
  if (key.startsWith("/") || key.includes("\\")) return false;
  for (let i = 0; i < key.length; i++) {
    const code = key.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) return false;
  }
  const segments = key.split("/");
  return segments.every((seg) => seg.length > 0 && seg !== "." && seg !== "..");
}

function isPlainJSON(headers: Headers): boolean {
  const mediaType = (headers.get("content-type") || "").split(";", 1)[0].trim().toLowerCase();
  return mediaType === "application/json" && !headers.get("content-encoding");
}

function json(data: unknown, status = 200): Response {
  // No pretty printing, to save CPU and response size
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

function unauthorized(): Response {
  return new Response("Unauthorized", { status: 401 });
}

function badRequest(msg: string): Response {
  return new Response(msg, { status: 400 });
}

function extractBearerToken(authHeader: string | null): string {
  if (!authHeader) return "";
  const match = authHeader.match(/^Bearer\s+(.+)$/i);
  return match ? match[1].trim() : "";
}

async function timingSafeStringEqual(a: string, b: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [digestA, digestB] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(a)),
    crypto.subtle.digest("SHA-256", encoder.encode(b)),
  ]);
  const viewA = new Uint8Array(digestA);
  const viewB = new Uint8Array(digestB);
  let diff = 0;
  for (let i = 0; i < viewA.length; i++) {
    diff |= viewA[i] ^ viewB[i];
  }
  return diff === 0;
}

async function isAuthorized(req: Request, expectedToken: string | undefined): Promise<boolean> {
  const expected = (expectedToken || "").trim();
  if (!expected) return false;
  const provided = extractBearerToken(req.headers.get("Authorization"));
  const matched = await timingSafeStringEqual(provided, expected);
  return provided.length > 0 && matched;
}

async function readBodyWithLimit(req: Request, maxBytes: number): Promise<Uint8Array | "too_large"> {
  if (!req.body) return new Uint8Array(0);
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value || value.byteLength === 0) continue;
      total += value.byteLength;
      if (total > maxBytes) {
        try {
          await reader.cancel();
        } catch {
          // ignore
        }
        return "too_large";
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return out;
}

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    try {
      const url = new URL(req.url);
      const uploadToken = (env.UPLOAD_TOKEN || "").trim();
      const readToken = (env.READ_TOKEN || "").trim();

      // Unauthenticated: it only answers "ok".
      if (url.pathname === "/health") {
        return new Response("ok", {
          headers: { "cache-control": "no-store" },
        });
      }

      // Upload
      if (req.method === "POST" && url.pathname === "/report") {
        if (!(await isAuthorized(req, uploadToken))) return unauthorized();

        if (!isPlainJSON(req.headers)) return new Response("Expected JSON", { status: 415 });

        const clHeader = req.headers.get("content-length");
        let declaredLength: number | null = null;
        if (clHeader !== null) {
          const trimmed = clHeader.trim();
          if (!/^\d+$/.test(trimmed)) {
            return badRequest("Invalid Content-Length");
          }
          const parsed = Number(trimmed);
          if (!Number.isSafeInteger(parsed) || parsed < 0) {
            return badRequest("Invalid Content-Length");
          }
          if (parsed > MAX_BYTES) {
            return new Response("Payload too large", { status: 413 });
          }
          declaredLength = parsed;
        }

        // Always enforce MAX_BYTES on actual streamed bytes, even when Content-Length is omitted or forged.
        const payload = await readBodyWithLimit(req, MAX_BYTES);
        if (payload === "too_large") {
          return new Response("Payload too large", { status: 413 });
        }
        if (declaredLength !== null && payload.byteLength !== declaredLength) {
          return badRequest("Content-Length mismatch");
        }

        let report: unknown;
        try {
          report = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(payload));
        } catch {
          return badRequest("Invalid JSON");
        }
        if (!validReport(report)) return badRequest("Invalid diagnostics report");
        // Never store raw bytes or caller-provided metadata. A replay must not reset retention.
        const key = `${report.day}/${report.reportId.toLowerCase()}.json`;
        const stored = await env.REPORTS.put(key, JSON.stringify(report), {
          onlyIf: new Headers({ "If-None-Match": "*" }),
          httpMetadata: { contentType: "application/json" },
          customMetadata: { clientId: report.clientId },
        });
        return json({ reportId: report.reportId }, stored ? 201 : 200);
      }

      // List
      if (req.method === "GET" && url.pathname === "/list") {
        if (!readToken) return new Response("Not Found", { status: 404 });
        if (!(await isAuthorized(req, readToken))) return unauthorized();

        const prefix = url.searchParams.get("prefix") || "";
        if (prefix.length > 512) return badRequest("Bad prefix");
        const limit = parseLimit(url.searchParams.get("limit"), 50, 200);
        const cursor = url.searchParams.get("cursor") || undefined;

        const listed = await env.REPORTS.list({ prefix, limit, cursor });
        return json({
          ok: true,
          prefix,
          cursor: listed.truncated ? listed.cursor : null,
          truncated: listed.truncated,
          objects: listed.objects.map((o) => ({
            key: o.key,
            size: o.size,
            uploaded: o.uploaded?.toISOString?.() ?? null,
          })),
        });
      }

      // Download
      if (req.method === "GET" && url.pathname.startsWith("/report/")) {
        if (!readToken) return new Response("Not Found", { status: 404 });
        if (!(await isAuthorized(req, readToken))) return unauthorized();

        const rawKey = url.pathname.slice("/report/".length);
        const key = safeDecodeURIComponent(rawKey);
        if (!key || !isValidReportKey(key)) return badRequest("Bad key");

        const obj = await env.REPORTS.get(key);
        if (!obj) return new Response("Not found", { status: 404 });

        const headers = new Headers();
        headers.set("content-type", "application/json");
        headers.set("etag", obj.httpEtag);
        headers.set("cache-control", "no-store");
        headers.set("content-disposition", "attachment");
        headers.set("x-content-type-options", "nosniff");
        headers.set("content-security-policy", "default-src 'none'; sandbox");

        return new Response(obj.body, { headers });
      }

      return new Response("Not Found", { status: 404 });
    } catch (err) {
      console.error("deck_diagnostics_unhandled_error", err);
      return json({ ok: false, error: "Internal error" }, 500);
    }
  },
};
  
