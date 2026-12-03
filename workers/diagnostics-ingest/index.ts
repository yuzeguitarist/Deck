// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

export interface Env {
  REPORTS: R2Bucket;
  UPLOAD_TOKEN: string; // Worker Secret
  READ_TOKEN?: string; // Optional secret for list/download APIs
}

const MAX_BYTES = 5 * 1024 * 1024; // 5 MB; raise if needed

function cleanId(raw: string): string {
  // Allow only safe characters to prevent key injection
  return (raw || "unknown")
    .trim()
    .replace(/[^a-zA-Z0-9._-]/g, "_")
    .slice(0, 80);
}

function parseLimit(raw: string | null, fallback = 50, max = 200): number {
  const n = Number.parseInt(raw || "", 10);
  if (!Number.isFinite(n) || n <= 0) return fallback;
  return Math.min(n, max);
}

function randomSuffix(size = 6): string {
  const arr = new Uint8Array(size);
  crypto.getRandomValues(arr);
  return Array.from(arr, (b) => b.toString(16).padStart(2, "0")).join("");
}

function safeDecodeURIComponent(raw: string): string | null {
  try {
    return decodeURIComponent(raw);
  } catch {
    return null;
  }
}

function json(data: unknown, status = 200): Response {
  // No pretty printing, to save CPU and response size
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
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

function isAuthorized(req: Request, expectedToken: string | undefined): boolean {
  const expected = (expectedToken || "").trim();
  if (!expected) return false;
  const provided = extractBearerToken(req.headers.get("Authorization"));
  return provided.length > 0 && provided === expected;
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
      if (req.method === "POST" && url.pathname === "/v1/report") {
        if (!isAuthorized(req, uploadToken)) return unauthorized();

        const cl = req.headers.get("content-length");
        const clNum = cl ? Number.parseInt(cl, 10) : NaN;
        if (Number.isFinite(clNum) && clNum > MAX_BYTES) {
          return new Response("Payload too large", { status: 413 });
        }

        let payload: ArrayBuffer | ReadableStream<Uint8Array>;
        if (Number.isFinite(clNum)) {
          // Known length: stream straight into R2 to keep memory low
          payload = req.body ?? new Uint8Array(0).buffer;
        } else {
          // Unknown length: read it all so the size limit can be enforced
          const body = await req.arrayBuffer();
          if (body.byteLength > MAX_BYTES) {
            return new Response("Payload too large", { status: 413 });
          }
          payload = body;
        }

        const clientId = cleanId(req.headers.get("X-Client-Id") || "unknown");
        const appVersion = cleanId(req.headers.get("X-App-Version") || "");
        const fromTs = cleanId(req.headers.get("X-Report-From") || "");
        const toTs = cleanId(req.headers.get("X-Report-To") || "");
        const encrypted = cleanId(req.headers.get("X-Encrypted") || "0");
        const schema = cleanId(req.headers.get("X-Schema-Version") || "1");

        // clientId/YYYY-MM-DD/ISO-random.bin; the random suffix keeps same-millisecond uploads apart
        const now = new Date();
        const day = now.toISOString().slice(0, 10);
        const isoSafe = now.toISOString().replace(/[:.]/g, "-");
        const key = `${clientId}/${day}/${isoSafe}-${randomSuffix()}.bin`;

        const contentType = req.headers.get("content-type") || "application/octet-stream";
        const contentEncoding = req.headers.get("content-encoding") || "";

        await env.REPORTS.put(key, payload, {
          httpMetadata: {
            contentType,
            contentEncoding, // Kept when the client uploads gzip
          },
          customMetadata: {
            clientId,
            appVersion,
            fromTs,
            toTs,
            encrypted,
            schema,
          },
        });

        return json({ ok: true, key }, 201);
      }

      // List
      if (req.method === "GET" && url.pathname === "/v1/list") {
        if (!readToken) return new Response("Not Found", { status: 404 });
        if (!isAuthorized(req, readToken)) return unauthorized();

        const prefix = url.searchParams.get("prefix") || "";
        if (prefix.length > 512) return badRequest("Bad prefix");
        const limit = parseLimit(url.searchParams.get("limit"), 50, 200);
        const cursor = url.searchParams.get("cursor") || undefined;

        const listed = await env.REPORTS.list({ prefix, limit, cursor });
        return json({
          ok: true,
          prefix,
          cursor: listed.cursor ?? null,
          truncated: Boolean(listed.truncated),
          objects: listed.objects.map((o) => ({
            key: o.key,
            size: o.size,
            uploaded: o.uploaded?.toISOString?.() ?? null,
          })),
        });
      }

      // Download
      if (req.method === "GET" && url.pathname.startsWith("/v1/report/")) {
        if (!readToken) return new Response("Not Found", { status: 404 });
        if (!isAuthorized(req, readToken)) return unauthorized();

        const rawKey = url.pathname.slice("/v1/report/".length);
        const key = safeDecodeURIComponent(rawKey);
        if (!key) return badRequest("Bad key");

        const obj = await env.REPORTS.get(key);
        if (!obj) return new Response("Not found", { status: 404 });

        const headers = new Headers();
        obj.writeHttpMetadata(headers);
        headers.set("etag", obj.httpEtag);
        headers.set("cache-control", "private, max-age=60");

        return new Response(obj.body, { headers });
      }

      return new Response("Not Found", { status: 404 });
    } catch (err) {
      console.error("deck_diagnostics_unhandled_error", err);
      return json({ ok: false, error: "Internal error" }, 500);
    }
  },
};
  
