// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

export default {
    async fetch(request, env, ctx) {
      const url = new URL(request.url);
  
      // Settings come from [vars] in wrangler.toml; the values here are fallbacks.
      const OWNER = (env.GH_OWNER || "yuzeguitarist").trim();
      const REPO  = (env.GH_REPO  || "Deck").trim();
      const UA    = env.USER_AGENT || "DeckUpdateProxy/1.0";
      const API_CACHE_TTL = parseNumberInRange(env.API_CACHE_TTL, 120, 0, 86400); // seconds
      const API_CACHE_STALE_TTL = parseNumberInRange(env.API_CACHE_STALE_TTL, 600, 0, 86400); // seconds
      const DOWNLOAD_CACHE_TTL = parseNumberInRange(env.DOWNLOAD_CACHE_TTL, 30, 0, 3600); // seconds
      const DOWNLOAD_CACHE_STALE_TTL = parseNumberInRange(
        env.DOWNLOAD_CACHE_STALE_TTL,
        300,
        0,
        86400
      ); // seconds
      const UPSTREAM_TIMEOUT_MS = parseNumberInRange(env.UPSTREAM_TIMEOUT_MS, 7000, 500, 30000);
      const UPSTREAM_RETRIES = parseNumberInRange(env.UPSTREAM_RETRIES, 2, 0, 5);
      // Allow the configured retries/backoff and the Workers waitUntil disconnect grace.
      const RELEASE_FLIGHT_LIFETIME_MS = (UPSTREAM_RETRIES + 1) * (UPSTREAM_TIMEOUT_MS + 1600) + 30000;
      const RATE_LIMIT_TIMEOUT_MS = parseNumberInRange(env.RATE_LIMIT_TIMEOUT_MS, 1200, 200, 10000);
      const UPDATE_WINDOWS_BJT = parseBeijingUpdateTimes(env.UPDATE_WINDOWS_BJT || "04:00,12:00,20:00");
      const UPDATE_WINDOW_STRICT_MINUTES = parseNumberInRange(
        env.UPDATE_WINDOW_STRICT_MINUTES,
        60,
        1,
        240
      );
      const inUpdateWindow = isInBeijingUpdateWindow(UPDATE_WINDOWS_BJT, UPDATE_WINDOW_STRICT_MINUTES);
      const STRICT_LATEST_REVALIDATE = parseBooleanEnv(env.STRICT_LATEST_REVALIDATE, true) || inUpdateWindow;
      const SERVE_STALE_ON_UPSTREAM_ERROR = parseBooleanEnv(env.SERVE_STALE_ON_UPSTREAM_ERROR, false)
        && !inUpdateWindow;
      const EXPECTED_DMG_NAME = (env.EXPECTED_DMG_NAME || "Deck.dmg").trim();
      const CORS_ALLOW_ORIGINS = parseCorsAllowOrigins(env); // Browser CORS only; the app is not affected
      const cache = caches.default;
      const githubToken = env.GITHUB_TOKEN && env.GITHUB_TOKEN.trim()
        ? env.GITHUB_TOKEN.trim()
        : "";
  
      const origin = request.headers.get("Origin");
      const corsAllowOrigin = getCorsAllowOrigin(origin, CORS_ALLOW_ORIGINS);
      const corsAllowed = Boolean(corsAllowOrigin);

      // CORS preflight
      if (request.method === "OPTIONS") {
        // Preflight only for endpoints that web pages fetch (downloads under /gh/ are redirects or direct links and usually need none)
        const isCorsTarget =
          url.pathname === "/download/deck.dmg" ||
          url.pathname.startsWith("/download/asset/") ||
          url.pathname.startsWith("/repos/");
        if (!isCorsTarget) {
          const notFoundResp = new Response("Not Found", { status: 404 });
          return withCORS(notFoundResp, corsAllowOrigin, corsAllowed);
        }

        const headers = new Headers();
        if (corsAllowed) {
          headers.set("Access-Control-Allow-Origin", corsAllowOrigin);
          headers.set("Access-Control-Allow-Methods", "GET, OPTIONS");
          headers.set("Access-Control-Allow-Headers", "Content-Type, Accept");
          headers.set("Access-Control-Max-Age", "600");
          appendVaryHeader(headers, "Origin");
        }
        return new Response(null, { status: 204, headers });
      }

      if (request.method !== "GET" && request.method !== "HEAD") {
        const resp = new Response("Method Not Allowed", { status: 405 });
        return withCORS(resp, corsAllowOrigin, corsAllowed);
      }
  
      // Health check
      if (url.pathname === "/" || url.pathname === "/healthz") {
        const resp = new Response("ok");
        return withCORS(resp, corsAllowOrigin, corsAllowed);
      }

      // Rate limit per IP per Beijing-time day
      // Only GET is rate limited, so HEAD and probe requests do not load the Durable Object
      const rateTarget = getRateLimitTarget(url.pathname, OWNER, REPO);
      if (request.method === "GET" && rateTarget) {
        const ip = getClientIp(request);
        const limitResult = await checkRateLimit(
          env,
          ip,
          rateTarget.bucket,
          rateTarget.max,
          RATE_LIMIT_TIMEOUT_MS
        );
        if (!limitResult.allowed) {
          const status = limitResult.reason === "limited" ? 403 : 503;
          const message =
            status === 403 ? "Forbidden" : "Rate limiter unavailable";
          const resp = new Response(message, { status });
          return withCORS(resp, corsAllowOrigin, corsAllowed);
        }
      }

      // 0) Permanent download entry: /download/deck.dmg -> 302 to the latest DMG
      if (url.pathname === "/download/deck.dmg") {
        const cacheKey = new Request(
          buildCorsAwareCacheKey(url, origin, corsAllowed),
          { method: "GET" }
        );
        const redirect = await runReleaseFlight(ctx, cache, cacheKey, RELEASE_FLIGHT_LIFETIME_MS, async (putInCache) => {
          let cached = null;
          let cachedState = "expired";
          if (DOWNLOAD_CACHE_TTL > 0) {
            cached = await cache.match(cacheKey);
            if (cached) {
              cachedState = getCacheState(cached);
            }
          }
          if (cached && !STRICT_LATEST_REVALIDATE && cachedState === "fresh") {
            return stripInternalCacheHeaders(cached);
          }

          const cachedReleaseEtag = cached?.headers.get(EDGE_RELEASE_ETAG_HEADER) || "";
          const upstreamResp = await buildLatestDmgRedirectResponse({
            owner: OWNER,
            repo: REPO,
            expectedDmgName: EXPECTED_DMG_NAME,
            userAgent: UA,
            githubToken,
            workerOrigin: url.origin,
            timeoutMs: UPSTREAM_TIMEOUT_MS,
            retries: UPSTREAM_RETRIES,
            ifNoneMatch: cachedReleaseEtag,
            cacheControl: `public, max-age=${DOWNLOAD_CACHE_TTL}, stale-while-revalidate=${DOWNLOAD_CACHE_STALE_TTL}`,
          });

          if (upstreamResp.status === 304 && cached) {
            let refreshedCached = addInternalCacheMetadata(
              cached,
              DOWNLOAD_CACHE_TTL,
              DOWNLOAD_CACHE_STALE_TTL
            );
            if (corsAllowed) {
              refreshedCached = withCORS(refreshedCached, corsAllowOrigin, corsAllowed);
            }
            if (DOWNLOAD_CACHE_TTL > 0) {
              await putInCache(refreshedCached);
            }
            return stripInternalCacheHeaders(refreshedCached);
          }

          const withCorsResp = withCORS(upstreamResp, corsAllowOrigin, corsAllowed);
          if (!isCacheableStatus(withCorsResp.status) || DOWNLOAD_CACHE_TTL <= 0) {
            const canServeStale = cached && (cachedState === "fresh" || cachedState === "stale");
            if (canServeStale && SERVE_STALE_ON_UPSTREAM_ERROR) {
              return stripInternalCacheHeaders(withCORS(cached, corsAllowOrigin, corsAllowed));
            }
            return withCorsResp;
          }

          const cacheable = addInternalCacheMetadata(
            withCorsResp,
            DOWNLOAD_CACHE_TTL,
            DOWNLOAD_CACHE_STALE_TTL
          );
          await putInCache(cacheable);
          return stripInternalCacheHeaders(cacheable);
        });
        return withCORS(redirect, corsAllowOrigin, corsAllowed);
      }

      // 0.5) Legacy download entry: /download/asset/:tag/:assetName -> /gh/.../releases/download/:tag/:assetName
      //      DigitalOcean Spaces is retired; this only redirects into the current GitHub proxy path.
      if (url.pathname.startsWith("/download/asset/")) {
        const redirectResp = buildLegacyAssetRedirectResponse(url, OWNER, REPO);
        return withCORS(redirectResp, corsAllowOrigin, corsAllowed);
      }
  
      // 1) GitHub API proxy: /repos/:owner/:repo/releases
      if (url.pathname.startsWith("/repos/")) {
        const parts = url.pathname.split("/").filter(Boolean); // ["repos", owner, repo, ...]
        // Only these are allowed:
        //   /repos/{OWNER}/{REPO}/releases
        //   /repos/{OWNER}/{REPO}/releases/latest
        //   /repos/{OWNER}/{REPO}/releases/latest/sha256
        //   /repos/{OWNER}/{REPO}/releases/{VERSION}/sha256
        if (parts.length < 4 || parts[0] !== "repos" || parts[3] !== "releases") {
            const notFoundResp = new Response("Not Found", { status: 404 });
            return withCORS(notFoundResp, corsAllowOrigin, corsAllowed);
        }
        const isList = parts.length === 4;
        const isLatest = parts.length === 5 && parts[4] === "latest";
        const isLatestSHA = parts.length === 6 && parts[4] === "latest" && parts[5] === "sha256";
        const isVersionSHA = parts.length === 6 && parts[5] === "sha256" && parts[4] !== "latest";
        if (!isList && !isLatest && !isLatestSHA && !isVersionSHA) {
            const notFoundResp = new Response("Not Found", { status: 404 });
            return withCORS(notFoundResp, corsAllowOrigin, corsAllowed);
        }
  
        const owner = parts[1];
        const repo = parts[2];
  
        if (owner !== OWNER || repo !== REPO) {
          const forbiddenResp = new Response("Forbidden", { status: 403 });
          return withCORS(forbiddenResp, corsAllowOrigin, corsAllowed);
        }

        if (isLatestSHA || isVersionSHA) {
          let version = null;
          if (isVersionSHA) {
            try {
              version = decodeURIComponent(parts[4]);
            } catch {
              const badRequestResp = new Response("Invalid version", { status: 400 });
              return withCORS(badRequestResp, corsAllowOrigin, corsAllowed);
            }
          }
          const hashResp = await buildReleaseShaJsonResponse({
            owner: OWNER,
            repo: REPO,
            expectedDmgName: EXPECTED_DMG_NAME,
            userAgent: UA,
            githubToken,
            timeoutMs: UPSTREAM_TIMEOUT_MS,
            retries: UPSTREAM_RETRIES,
            version,
            cacheControl: `public, max-age=${API_CACHE_TTL}, stale-while-revalidate=${API_CACHE_STALE_TTL}`,
          });
          return withCORS(hashResp, corsAllowOrigin, corsAllowed);
        }
  
        // Version the transformed metadata cache so a deployment never refreshes an older
        // representation in place. Keep responses with different CORS headers separate.
        const cacheURL = new URL(url);
        cacheURL.pathname = `/__deck-release-cache-v2${url.pathname}`;
        const cacheKey = new Request(
          buildCorsAwareCacheKey(cacheURL, origin, corsAllowed),
          { method: "GET" }
        );
        const shouldStrictLatest = isLatest && STRICT_LATEST_REVALIDATE;
        const loadResponse = async (putInCache) => {
          let staleCached = null;

          if (API_CACHE_TTL > 0) {
            const cached = await cache.match(cacheKey);
            if (cached) {
              const state = getCacheState(cached);
              if (!shouldStrictLatest && state === "fresh") {
                return cached;
              }
              if (state === "fresh" || state === "stale") {
                staleCached = cached;
              }
            }
          }

          // Cache and fetch response bodies belong to this invocation.
          const ghApiUrl = `https://api.github.com${url.pathname}${url.search}`;
          const upstreamEtag = staleCached?.headers.get(EDGE_RELEASE_ETAG_HEADER) || "";
          const headers = buildGithubApiHeaders(UA, githubToken, upstreamEtag);
          let resp;
          try {
            resp = await fetchWithRetry(
              ghApiUrl,
              { method: "GET", headers, redirect: "follow" },
              { timeoutMs: UPSTREAM_TIMEOUT_MS, retries: UPSTREAM_RETRIES }
            );
          } catch {
            if (staleCached && SERVE_STALE_ON_UPSTREAM_ERROR) {
              return staleCached;
            }
            const out = new Response("Upstream unavailable", {
              status: 502,
              headers: { "content-type": "text/plain; charset=utf-8" },
            });
            return withCORS(out, corsAllowOrigin, corsAllowed);
          }

          if (resp.status === 304 && staleCached) {
            const refreshedCache = addInternalCacheMetadata(staleCached, API_CACHE_TTL, API_CACHE_STALE_TTL);
            const refreshedEtag = resp.headers.get("etag");
            if (refreshedEtag) refreshedCache.headers.set(EDGE_RELEASE_ETAG_HEADER, refreshedEtag);
            await putInCache(refreshedCache);
            return refreshedCache;
          }

          if (!resp.ok) {
            if (staleCached && SERVE_STALE_ON_UPSTREAM_ERROR) {
              return staleCached;
            }
            const out = new Response(await safeReadText(resp), {
              status: resp.status,
              headers: { "content-type": "text/plain; charset=utf-8" },
            });
            return withCORS(out, corsAllowOrigin, corsAllowed);
          }

          let body;
          try {
            const data = isLatest
              ? JSON.parse(new TextDecoder().decode(await readReleaseFlightBytes(resp.body)))
              : await resp.json();
            body = new TextEncoder().encode(JSON.stringify(rewriteReleaseJson(data, url.origin)));
            if (isLatest && body.byteLength > MAX_RELEASE_FLIGHT_BYTES) {
              throw new Error("Rewritten release exceeds the shared body limit");
            }
          } catch {
            if (staleCached && SERVE_STALE_ON_UPSTREAM_ERROR) {
              return staleCached;
            }
            const out = new Response("Invalid upstream JSON", {
              status: 502,
              headers: { "content-type": "text/plain; charset=utf-8" },
            });
            return withCORS(out, corsAllowOrigin, corsAllowed);
          }

          const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", body));
          const digestHex = Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
          const outHeaders = new Headers({
            "content-type": "application/json; charset=utf-8",
            "cache-control": `public, max-age=${API_CACHE_TTL}, stale-while-revalidate=${API_CACHE_STALE_TTL}`,
            etag: `W/"${digestHex}"`,
          });
          const sourceEtag = resp.headers.get("etag");
          if (sourceEtag) outHeaders.set(EDGE_RELEASE_ETAG_HEADER, sourceEtag);

          let outWithCors = withCORS(
            new Response(body, { status: 200, headers: outHeaders }),
            corsAllowOrigin,
            corsAllowed
          );
          if (API_CACHE_TTL > 0) {
            outWithCors = addInternalCacheMetadata(outWithCors, API_CACHE_TTL, API_CACHE_STALE_TTL);
            await putInCache(outWithCors);
          }
          return outWithCors;
        };
        const release = shouldStrictLatest
          ? await runReleaseFlight(ctx, cache, cacheKey, RELEASE_FLIGHT_LIFETIME_MS, loadResponse)
          : await loadResponse((response) => cache.put(cacheKey, response.clone()));
        return release.status === 200
          ? respondWithClientCache(release, request)
          : withCORS(release, corsAllowOrigin, corsAllowed);
      }

      // 2) GitHub download/page proxy: /gh/*
      if (url.pathname.startsWith("/gh/")) {
        const pathAfter = url.pathname.slice("/gh".length); // includes the leading "/"
        // Only the configured repo, so this never becomes an open proxy
        if (!pathAfter.startsWith(`/${OWNER}/${REPO}/`)) {
          const forbiddenResp = new Response("Forbidden", { status: 403 });
          return withCORS(forbiddenResp, corsAllowOrigin, corsAllowed);
        }
  
        const target = new URL(`https://github.com${pathAfter}${url.search}`);
  
        // Forward only the headers needed (mainly Range/If-Range, for resumable downloads)
        const fwd = new Headers();
        const range = request.headers.get("Range");
        const ifRange = request.headers.get("If-Range");
        if (range) fwd.set("Range", range);
        if (ifRange) fwd.set("If-Range", ifRange);
        fwd.set("User-Agent", UA);
  
        // Follow redirects manually so Range survives every hop
        let finalResp;
        try {
          finalResp = await fetchFollowRedirects(target.toString(), {
            method: request.method,
            headers: fwd,
          }, {
            maxRedirects: 5,
            timeoutMs: UPSTREAM_TIMEOUT_MS,
            retries: UPSTREAM_RETRIES,
          });
        } catch {
          const out = new Response("Upstream unavailable", {
            status: 502,
            headers: { "content-type": "text/plain; charset=utf-8" },
          });
          return withCORS(out, corsAllowOrigin, corsAllowed);
        }
  
        // Drop headers that can cause caching or compatibility problems (optional)
        const outHeaders = new Headers(finalResp.headers);
        outHeaders.delete("set-cookie");
  
        const proxiedResp = new Response(finalResp.body, {
          status: finalResp.status,
          headers: outHeaders,
        });
        return withCORS(proxiedResp, corsAllowOrigin, corsAllowed);
      }
  
      const resp = new Response("Not Found", { status: 404 });
      return withCORS(resp, corsAllowOrigin, corsAllowed);
    },
  };

  const RATE_LIMITER_DO_NAME = "global";
  const EDGE_CACHE_EXPIRES_AT_HEADER = "x-deck-cache-expires-at";
  const EDGE_CACHE_STALE_UNTIL_HEADER = "x-deck-cache-stale-until";
  const EDGE_RELEASE_ETAG_HEADER = "x-deck-release-etag";
  const RETRYABLE_STATUS = new Set([408, 425, 429, 500, 502, 503, 504]);
  const MAX_RELEASE_FLIGHT_BYTES = 4 * 1024 * 1024;
  const MAX_RELEASE_FLIGHTS = 16;
  const releaseFlights = new Map();

  function getRateLimitTarget(pathname, owner, repo) {
    if (isDmgRequest(pathname, owner, repo)) {
      return { bucket: "dmg", max: 5 };
    }
    if (isDmgRedirectRequest(pathname)) {
      // Count redirect entrypoints separately so a single /download/deck.dmg -> /gh/.../*.dmg
      // download does not consume two slots of the dmg bucket.
      return { bucket: "dmg_redirect", max: 30 };
    }
    if (isReleasePageRequest(pathname, owner, repo)) {
      return { bucket: "release_page", max: 30 };
    }
    return null;
  }

  function isDmgRequest(pathname, owner, repo) {
    if (!pathname.startsWith("/gh/")) return false;
    const lower = pathname.toLowerCase();
    const prefix = `/gh/${owner}/${repo}/releases/download/`.toLowerCase();
    return lower.startsWith(prefix) && lower.endsWith(".dmg");
  }

  function isDmgRedirectRequest(pathname) {
    return pathname === "/download/deck.dmg" || isLegacyDmgAssetRequest(pathname);
  }

  function isLegacyDmgAssetRequest(pathname) {
    if (!pathname.startsWith("/download/asset/")) return false;
    return pathname.toLowerCase().endsWith(".dmg");
  }

  function isReleasePageRequest(pathname, owner, repo) {
    if (!pathname.startsWith("/gh/")) return false;
    const prefix = `/gh/${owner}/${repo}/releases`;
    if (!pathname.startsWith(prefix)) return false;
    if (pathname.startsWith(`${prefix}/download/`)) return false;
    if (pathname === prefix) return true;
    if (pathname === `${prefix}/latest`) return true;
    return pathname.startsWith(`${prefix}/tag/`);
  }

  function getClientIp(request) {
    const cfIp = request.headers.get("CF-Connecting-IP");
    if (cfIp && cfIp.trim()) return cfIp.trim();
    const xff = request.headers.get("x-forwarded-for");
    if (xff && xff.trim()) return xff.split(",")[0].trim();
    const realIp = request.headers.get("x-real-ip");
    if (realIp && realIp.trim()) return realIp.trim();
    return "0.0.0.0";
  }

  function getBeijingDayKeyAndExpiry() {
    const formatter = new Intl.DateTimeFormat("en-CA", {
      timeZone: "Asia/Shanghai",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    });
    const dayKey = formatter.format(new Date());
    const [year, month, day] = dayKey.split("-").map((v) => parseInt(v, 10));
    const nextMidnightUtcMs =
      Date.UTC(year, month - 1, day + 1, 0, 0, 0) - 8 * 3600 * 1000;
    const expiresAt = Math.floor(nextMidnightUtcMs / 1000);
    return { dayKey, expiresAt };
  }

  function shouldFailClosed(env) {
    const raw = String(env.RATE_LIMIT_FAIL_CLOSED || "")
      .trim()
      .toLowerCase();
    return raw === "1" || raw === "true" || raw === "yes";
  }

  async function checkRateLimit(env, ip, bucket, max, timeoutMs) {
    const failClosed = shouldFailClosed(env);

    if (!env.RATE_LIMITER) {
      return failClosed
        ? { allowed: false, reason: "not_configured" }
        : { allowed: true, reason: "not_configured" };
    }
    try {
      const id = env.RATE_LIMITER.idFromName(RATE_LIMITER_DO_NAME);
      const stub = env.RATE_LIMITER.get(id);
      const controller = new AbortController();
      const timeoutId = setTimeout(() => controller.abort("timeout"), timeoutMs);
      let resp;
      try {
        resp = await stub.fetch("https://rate-limiter/check", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ ip, bucket, max }),
          signal: controller.signal,
        });
      } finally {
        clearTimeout(timeoutId);
      }
      if (!resp.ok) {
        return failClosed
          ? { allowed: false, reason: "limiter_error" }
          : { allowed: true, reason: "limiter_error" };
      }
      const data = await resp.json();
      if (data && data.allowed === true) return { allowed: true };
      return { allowed: false, reason: "limited" };
    } catch {
      return failClosed
        ? { allowed: false, reason: "limiter_error" }
        : { allowed: true, reason: "limiter_error" };
    }
  }

  function parseCorsAllowOrigins(env) {
    const raw = (env.CORS_ALLOW_ORIGINS || "https://deckclip.app,https://yuzeguitarist.github.io").trim();
    if (!raw) return [];
    return raw
      .split(",")
      .map((s) => s.trim())
      .filter(Boolean);
  }

  function getCorsAllowOrigin(origin, allowed) {
    if (!origin || !allowed || allowed.length === 0) return "";
    if (allowed.includes("*")) return "*";
    return allowed.includes(origin) ? origin : "";
  }

  function withCORS(resp, corsAllowOrigin, corsAllowed) {
    if (!corsAllowed || !corsAllowOrigin) return resp;
    const headers = new Headers(resp.headers);
    headers.set("Access-Control-Allow-Origin", corsAllowOrigin);
    appendVaryHeader(headers, "Origin");
    return new Response(resp.body, { status: resp.status, statusText: resp.statusText, headers });
  }
  
  // Rewrites github.com links in the releases JSON to this Worker's /gh/ links.
  function rewriteReleaseJson(data, workerOrigin) {
    // list: /releases -> array (never expose draft releases)
    if (Array.isArray(data)) {
      return data
        .filter((r) => !r || typeof r !== "object" || r.draft !== true)
        .map((r) => rewriteOneRelease(r, workerOrigin));
    }
  
    // latest: /releases/latest -> object
    if (data && typeof data === "object") {
      return rewriteOneRelease(data, workerOrigin);
    }
  
    return data;
  }
  
  function rewriteOneRelease(r, workerOrigin) {
    const rr = { ...r };
  
    if (typeof rr.html_url === "string") {
      rr.html_url = proxyGithubUrl(rr.html_url, workerOrigin);
    }
  
    if (Array.isArray(rr.assets)) {
      rr.assets = rr.assets.map((a) => {
        const aa = { ...a };
        if (typeof aa.browser_download_url === "string") {
          aa.browser_download_url = proxyGithubUrl(aa.browser_download_url, workerOrigin);
        }
        return aa;
      });
    }
  
    if (typeof rr.zipball_url === "string") {
      rr.zipball_url = proxyApiOrGithubUrl(rr.zipball_url, workerOrigin);
    }
    if (typeof rr.tarball_url === "string") {
      rr.tarball_url = proxyApiOrGithubUrl(rr.tarball_url, workerOrigin);
    }
  
    return rr;
  }
  
  
  function proxyGithubUrl(original, workerOrigin) {
    try {
      const u = new URL(original);
      if (u.hostname === "github.com") {
        return `${workerOrigin}/gh${u.pathname}${u.search}`;
      }
      return original;
    } catch {
      return original;
    }
  }
  
  // Some fields may point at api.github.com (not always used)
  function proxyApiOrGithubUrl(original, workerOrigin) {
    try {
      const u = new URL(original);
      if (u.hostname === "github.com") {
        return `${workerOrigin}/gh${u.pathname}${u.search}`;
      }
      if (u.hostname === "api.github.com") {
        return `${workerOrigin}${u.pathname}${u.search}`;
      }
      return original;
    } catch {
      return original;
    }
  }

  function buildLegacyAssetRedirectResponse(url, owner, repo) {
    const legacyAsset = parseLegacyAssetDownloadPath(url.pathname);
    if (!legacyAsset) {
      return new Response("Invalid download asset request", {
        status: 400,
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    }

    const location =
      `${url.origin}/gh/${owner}/${repo}/releases/download/` +
      `${legacyAsset.tag}/${legacyAsset.assetName}${url.search}`;

    return new Response(null, {
      status: 302,
      headers: {
        location,
        "cache-control": "public, max-age=300",
      },
    });
  }

  function parseLegacyAssetDownloadPath(pathname) {
    const prefix = "/download/asset/";
    if (!pathname.startsWith(prefix)) return null;

    const parts = pathname.slice(prefix.length).split("/");
    if (parts.length !== 2) return null;

    const [tag, assetName] = parts;
    if (!isSafeLegacyDownloadSegment(tag) || !isSafeLegacyDownloadSegment(assetName)) {
      return null;
    }

    return { tag, assetName };
  }

  function isSafeLegacyDownloadSegment(value) {
    if (!value || value === "." || value === "..") return false;
    if (/%2f|%5c/i.test(value)) return false;

    try {
      const decoded = decodeURIComponent(value);
      if (!decoded || decoded === "." || decoded === "..") return false;
      if (decoded.includes("/") || decoded.includes("\\")) return false;
    } catch {
      return false;
    }

    return true;
  }
  
  // Follows 30x redirects manually so Range is not lost.
  async function fetchFollowRedirects(url, init, options = {}) {
    const max = Number.isFinite(options?.maxRedirects)
      ? Math.max(1, Math.floor(options.maxRedirects))
      : 5;
    const timeoutMs = Number.isFinite(options?.timeoutMs)
      ? Math.max(100, Math.floor(options.timeoutMs))
      : 7000;
    const retries = Number.isFinite(options?.retries)
      ? Math.max(0, Math.floor(options.retries))
      : 2;

    let current = url;
    let method = init?.method || "GET";
    for (let i = 0; i < max; i++) {
      const resp = await fetchWithRetry(
        current,
        { ...init, method, redirect: "manual" },
        { timeoutMs, retries }
      );
      if (![301, 302, 303, 307, 308].includes(resp.status)) return resp;
  
      const loc = resp.headers.get("Location");
      if (!loc) return resp;

      if (resp.status === 303 && method !== "HEAD") {
        method = "GET";
      }
  
      // GitHub usually answers 302 to a signed release-assets.githubusercontent.com URL
      current = new URL(loc, current).toString();
    }
    return fetchWithRetry(
      current,
      { ...init, method, redirect: "follow" },
      { timeoutMs, retries }
    );
  }

  function parseNumberInRange(value, fallback, min, max) {
    const n = Number.parseInt(String(value ?? fallback), 10);
    if (!Number.isFinite(n)) return fallback;
    return Math.min(max, Math.max(min, n));
  }

  function parseBooleanEnv(value, fallback) {
    if (value === undefined || value === null || value === "") return fallback;
    const v = String(value).trim().toLowerCase();
    if (["1", "true", "yes", "on"].includes(v)) return true;
    if (["0", "false", "no", "off"].includes(v)) return false;
    return fallback;
  }

  function parseBeijingUpdateTimes(raw) {
    const out = [];
    const text = String(raw || "").trim();
    if (!text) return out;
    for (const item of text.split(",")) {
      const v = item.trim();
      if (!v) continue;
      const m = /^(\d{1,2}):(\d{2})$/.exec(v);
      if (!m) continue;
      const hour = Number.parseInt(m[1], 10);
      const minute = Number.parseInt(m[2], 10);
      if (!Number.isFinite(hour) || !Number.isFinite(minute)) continue;
      if (hour < 0 || hour > 23 || minute < 0 || minute > 59) continue;
      out.push(hour * 60 + minute);
    }
    return out;
  }

  function isInBeijingUpdateWindow(windowsInMinutes, windowLengthMinutes) {
    if (!Array.isArray(windowsInMinutes) || windowsInMinutes.length === 0) return false;
    const now = getBeijingHourAndMinute();
    const nowMin = now.hour * 60 + now.minute;
    const span = Math.max(1, Math.floor(windowLengthMinutes));
    for (const start of windowsInMinutes) {
      const end = (start + span) % 1440;
      if (start <= end) {
        if (nowMin >= start && nowMin < end) return true;
      } else if (nowMin >= start || nowMin < end) {
        return true;
      }
    }
    return false;
  }

  function getBeijingHourAndMinute() {
    const formatter = new Intl.DateTimeFormat("en-GB", {
      timeZone: "Asia/Shanghai",
      hour12: false,
      hour: "2-digit",
      minute: "2-digit",
    });
    const parts = formatter.formatToParts(new Date());
    const hourStr = parts.find((p) => p.type === "hour")?.value || "00";
    const minuteStr = parts.find((p) => p.type === "minute")?.value || "00";
    const hour = Number.parseInt(hourStr, 10);
    const minute = Number.parseInt(minuteStr, 10);
    return {
      hour: Number.isFinite(hour) ? hour : 0,
      minute: Number.isFinite(minute) ? minute : 0,
    };
  }

  function buildCorsAwareCacheKey(url, origin, corsAllowed) {
    if (!corsAllowed || !origin) return url.toString();
    return `${url.toString()}${url.search ? "&" : "?"}__cors_origin=${encodeURIComponent(origin)}`;
  }

  function getCacheState(resp) {
    const expiresAt = Number(resp.headers.get(EDGE_CACHE_EXPIRES_AT_HEADER) || 0);
    const staleUntil = Number(resp.headers.get(EDGE_CACHE_STALE_UNTIL_HEADER) || 0);
    if (!expiresAt && !staleUntil) return "fresh"; // compatible with old cache entries
    const now = Date.now();
    if (expiresAt > now) return "fresh";
    if (staleUntil > now) return "stale";
    return "expired";
  }

  function addInternalCacheMetadata(resp, freshTtlSec, staleTtlSec) {
    const headers = new Headers(resp.headers);
    const now = Date.now();
    const freshMs = Math.max(0, freshTtlSec) * 1000;
    const staleMs = Math.max(0, staleTtlSec) * 1000;
    headers.set(EDGE_CACHE_EXPIRES_AT_HEADER, String(now + freshMs));
    headers.set(EDGE_CACHE_STALE_UNTIL_HEADER, String(now + freshMs + staleMs));
    return new Response(resp.body, {
      status: resp.status,
      statusText: resp.statusText,
      headers,
    });
  }

  function stripInternalCacheHeaders(resp) {
    const headers = new Headers(resp.headers);
    headers.delete(EDGE_CACHE_EXPIRES_AT_HEADER);
    headers.delete(EDGE_CACHE_STALE_UNTIL_HEADER);
    headers.delete(EDGE_RELEASE_ETAG_HEADER);
    return new Response(resp.body, {
      status: resp.status,
      statusText: resp.statusText,
      headers,
    });
  }

  function make304Response(sourceResp) {
    const headers = new Headers(sourceResp.headers);
    headers.delete("content-length");
    headers.delete("content-type");
    headers.delete(EDGE_CACHE_EXPIRES_AT_HEADER);
    headers.delete(EDGE_CACHE_STALE_UNTIL_HEADER);
    headers.delete(EDGE_RELEASE_ETAG_HEADER);
    return new Response(null, { status: 304, headers });
  }

  function respondWithClientCache(cachedResp, request) {
    if (isNotModifiedRequest(request, cachedResp.headers.get("etag"))) {
      return make304Response(cachedResp);
    }
    return stripInternalCacheHeaders(cachedResp);
  }

  function isNotModifiedRequest(request, etag) {
    if (!etag) return false;
    const inm = request.headers.get("if-none-match");
    if (!inm) return false;
    if (inm.trim() === "*") return true;
    // RFC 9110 requires weak comparison here. An opaque tag can contain a comma.
    const expected = etag.replace(/^W\//, "");
    for (const [, candidate] of inm.matchAll(/(?:^|,)[\t ]*(?:W\/)?("[\x21\x23-\x7e\x80-\xff]*")[\t ]*(?=,|$)/g)) {
      if (candidate === expected) return true;
    }
    return false;
  }

  function isCacheableStatus(status) {
    return status >= 200 && status < 400;
  }

  function buildGithubApiHeaders(userAgent, token, ifNoneMatch = "") {
    const headers = new Headers();
    headers.set("Accept", "application/vnd.github+json");
    headers.set("User-Agent", userAgent);
    if (token) headers.set("Authorization", `Bearer ${token}`);
    if (ifNoneMatch) headers.set("If-None-Match", ifNoneMatch);
    return headers;
  }

  async function buildLatestDmgRedirectResponse({
    owner,
    repo,
    expectedDmgName,
    userAgent,
    githubToken,
    workerOrigin,
    timeoutMs,
    retries,
    ifNoneMatch = "",
    cacheControl = "public, max-age=30, stale-while-revalidate=300",
  }) {
    const ghApiUrl = `https://api.github.com/repos/${owner}/${repo}/releases/latest`;
    const headers = buildGithubApiHeaders(userAgent, githubToken, ifNoneMatch);
    let resp;
    try {
      resp = await fetchWithRetry(
        ghApiUrl,
        {
          method: "GET",
          headers,
          redirect: "follow",
        },
        { timeoutMs, retries }
      );
    } catch {
      return new Response("Upstream unavailable", {
        status: 502,
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    }

    if (resp.status === 304) {
      const outHeaders = new Headers();
      const etag = resp.headers.get("etag");
      if (etag) outHeaders.set(EDGE_RELEASE_ETAG_HEADER, etag);
      return new Response(null, { status: 304, headers: outHeaders });
    }
    if (!resp.ok) {
      return new Response(await safeReadText(resp), {
        status: resp.status,
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    }

    let release;
    try {
      release = await resp.json();
    } catch {
      return new Response("Invalid upstream JSON", {
        status: 502,
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    }
    const assets = Array.isArray(release?.assets) ? release.assets : [];
    const expectedLower = expectedDmgName.toLowerCase();
    const dmg =
      assets.find((a) => (a?.name || "").toLowerCase() === expectedLower) ||
      assets.find((a) => (a?.name || "").toLowerCase().endsWith(".dmg"));

    const original = dmg?.browser_download_url;
    if (!original || typeof original !== "string") {
      return new Response("DMG Not Found", { status: 404 });
    }

    const proxied = proxyGithubUrl(original, workerOrigin);
    const outHeaders = new Headers({
      location: proxied,
      "cache-control": cacheControl,
    });
    const releaseEtag = resp.headers.get("etag");
    if (releaseEtag) outHeaders.set(EDGE_RELEASE_ETAG_HEADER, releaseEtag);

    return new Response(null, {
      status: 302,
      headers: outHeaders,
    });
  }

  async function buildReleaseShaJsonResponse({
    owner,
    repo,
    expectedDmgName,
    userAgent,
    githubToken,
    timeoutMs,
    retries,
    version = null,
    cacheControl = "public, max-age=120, stale-while-revalidate=600",
  }) {
    const release = version
      ? await fetchReleaseByVersion({
          owner,
          repo,
          version,
          userAgent,
          githubToken,
          timeoutMs,
          retries,
        })
      : await fetchLatestReleaseObject({
          owner,
          repo,
          userAgent,
          githubToken,
          timeoutMs,
          retries,
        });

    if (release.errorResponse) return release.errorResponse;

    const normalizedVersion = normalizeReleaseVersion(release.payload);
    if (!normalizedVersion) {
      return new Response("Version Not Found", { status: 404 });
    }

    const asset = selectDmgAsset(release.payload, expectedDmgName);
    if (!asset) {
      return new Response("DMG Not Found", { status: 404 });
    }

    const sha256 = extractSha256(asset);
    if (!sha256) {
      return new Response("SHA256 Not Found", {
        status: 502,
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    }

    const body = {
      version: normalizedVersion,
      sha256,
      size: normalizeSize(asset.size),
      assetName: typeof asset.name === "string" ? asset.name : expectedDmgName,
    };

    return new Response(JSON.stringify(body), {
      status: 200,
      headers: {
        "content-type": "application/json; charset=utf-8",
        "cache-control": cacheControl,
      },
    });
  }

  async function fetchLatestReleaseObject({
    owner,
    repo,
    userAgent,
    githubToken,
    timeoutMs,
    retries,
  }) {
    const ghApiUrl = `https://api.github.com/repos/${owner}/${repo}/releases/latest`;
    const headers = buildGithubApiHeaders(userAgent, githubToken);
    let resp;
    try {
      resp = await fetchWithRetry(
        ghApiUrl,
        { method: "GET", headers, redirect: "follow" },
        { timeoutMs, retries }
      );
    } catch {
      return {
        errorResponse: new Response("Upstream unavailable", {
          status: 502,
          headers: { "content-type": "text/plain; charset=utf-8" },
        }),
      };
    }

    if (!resp.ok) {
      return {
        errorResponse: new Response(await safeReadText(resp), {
          status: resp.status,
          headers: { "content-type": "text/plain; charset=utf-8" },
        }),
      };
    }

    try {
      const payload = await resp.json();
      return { payload };
    } catch {
      return {
        errorResponse: new Response("Invalid upstream JSON", {
          status: 502,
          headers: { "content-type": "text/plain; charset=utf-8" },
        }),
      };
    }
  }

  async function fetchReleaseByVersion({
    owner,
    repo,
    version,
    userAgent,
    githubToken,
    timeoutMs,
    retries,
  }) {
    const normalizedTarget = normalizeVersion(version);
    if (!normalizedTarget) {
      return {
        errorResponse: new Response("Invalid version", {
          status: 400,
          headers: { "content-type": "text/plain; charset=utf-8" },
        }),
      };
    }

    const headers = buildGithubApiHeaders(userAgent, githubToken);
    const perPage = 100;
    const maxPages = 10;

    for (let page = 1; page <= maxPages; page++) {
      const ghApiUrl = `https://api.github.com/repos/${owner}/${repo}/releases?per_page=${perPage}&page=${page}`;
      let resp;
      try {
        resp = await fetchWithRetry(
          ghApiUrl,
          { method: "GET", headers, redirect: "follow" },
          { timeoutMs, retries }
        );
      } catch {
        return {
          errorResponse: new Response("Upstream unavailable", {
            status: 502,
            headers: { "content-type": "text/plain; charset=utf-8" },
          }),
        };
      }

      if (!resp.ok) {
        return {
          errorResponse: new Response(await safeReadText(resp), {
            status: resp.status,
            headers: { "content-type": "text/plain; charset=utf-8" },
          }),
        };
      }

      let releases;
      try {
        releases = await resp.json();
      } catch {
        return {
          errorResponse: new Response("Invalid upstream JSON", {
            status: 502,
            headers: { "content-type": "text/plain; charset=utf-8" },
          }),
        };
      }

      if (!Array.isArray(releases)) {
        return {
          errorResponse: new Response("Invalid upstream JSON", {
            status: 502,
            headers: { "content-type": "text/plain; charset=utf-8" },
          }),
        };
      }

      const candidate = releases.find((item) => {
        if (!item || typeof item !== "object") return false;
        if (item.draft === true) return false;
        return normalizeReleaseVersion(item) === normalizedTarget;
      });
      if (candidate) {
        return { payload: candidate };
      }

      if (releases.length < perPage) break;
    }

    return {
      errorResponse: new Response("Version Not Found", {
        status: 404,
        headers: { "content-type": "text/plain; charset=utf-8" },
      }),
    };
  }

  function selectDmgAsset(release, expectedDmgName) {
    const assets = Array.isArray(release?.assets) ? release.assets : [];
    const expectedLower = String(expectedDmgName || "").toLowerCase();
    return (
      assets.find((a) => (a?.name || "").toLowerCase() === expectedLower) ||
      assets.find((a) => (a?.name || "").toLowerCase().endsWith(".dmg")) ||
      null
    );
  }

  function extractSha256(asset) {
    if (!asset || typeof asset !== "object") return "";

    const direct = normalizeSha256(asset.sha256);
    if (direct) return direct;

    const digest = normalizeSha256(asset.digest);
    if (digest) return digest;

    const checksum = normalizeSha256(asset.checksum);
    if (checksum) return checksum;

    return "";
  }

  function normalizeSha256(value) {
    if (typeof value !== "string") return "";
    let text = value.trim().toLowerCase();
    if (!text) return "";
    if (text.startsWith("sha256:")) {
      text = text.slice("sha256:".length);
    }
    return /^[0-9a-f]{64}$/.test(text) ? text : "";
  }

  function normalizeSize(value) {
    if (typeof value === "number" && Number.isFinite(value) && value >= 0) {
      return Math.floor(value);
    }
    if (typeof value === "string") {
      const parsed = Number.parseInt(value, 10);
      if (Number.isFinite(parsed) && parsed >= 0) {
        return parsed;
      }
    }
    return null;
  }

  function normalizeReleaseVersion(release) {
    if (!release || typeof release !== "object") return "";
    const tagVersion = normalizeVersion(release.tag_name);
    if (tagVersion) return tagVersion;
    return normalizeVersion(release.name);
  }

  function normalizeVersion(raw) {
    if (typeof raw !== "string") return "";
    const text = raw.trim();
    if (!text) return "";
    const match = text.match(/(\d+)\.(\d+)(?:\.(\d+))?/);
    if (!match) return "";
    const major = Number.parseInt(match[1], 10);
    const minor = Number.parseInt(match[2], 10);
    const patch = Number.parseInt(match[3] || "0", 10);
    if (![major, minor, patch].every((n) => Number.isFinite(n) && n >= 0)) {
      return "";
    }
    return `${major}.${minor}.${patch}`;
  }

  async function runReleaseFlight(ctx, cache, cacheKey, lifetimeMs, load) {
    const key = cacheKey.url;
    const now = Date.now();
    let flight = releaseFlights.get(key);
    if (!flight || flight.expiresAt <= now) {
      for (const [pendingKey, pending] of releaseFlights) {
        if (pending.expiresAt <= now && !pending.writingCache) releaseFlights.delete(pendingKey);
      }
      if (flight?.writingCache || releaseFlights.size >= MAX_RELEASE_FLIGHTS) {
        // Keep serving while ownership is uncertain, without opening a second cache writer.
        return load(() => {});
      }

      const owner = { expiresAt: now + lifetimeMs, writingCache: false };
      flight = owner;
      releaseFlights.set(key, owner);
      owner.result = (async () => {
        try {
          const response = await load(async (cacheable) => {
            if (releaseFlights.get(key) !== owner || Date.now() >= owner.expiresAt) return;
            owner.writingCache = true;
            try {
              await cache.put(cacheKey, cacheable.clone());
            } finally {
              owner.writingCache = false;
            }
          });
          // Keep the stream in the owner's invocation. Joiners receive only ordinary data.
          const bytes = await readReleaseFlightBytes(response.body);
          return {
            bytes,
            status: response.status,
            statusText: response.statusText,
            headers: [...response.headers],
          };
        } catch {
          return null;
        } finally {
          if (releaseFlights.get(key) === owner) releaseFlights.delete(key);
        }
      })();
      ctx.waitUntil?.(owner.result);
    }

    let timer;
    try {
      const deadline = new Promise((resolve) => {
        timer = setTimeout(() => resolve(null), Math.max(0, flight.expiresAt - Date.now()));
      });
      const result = await Promise.race([flight.result, deadline]);
      if (result) return new Response(result.bytes, result);
      return new Response("Upstream unavailable", {
        status: 502,
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    } finally {
      clearTimeout(timer);
    }
  }

  async function readReleaseFlightBytes(body) {
    if (!body) return null;
    const reader = body.getReader();
    const chunks = [];
    let length = 0;
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        length += value.byteLength;
        if (length > MAX_RELEASE_FLIGHT_BYTES) {
          await reader.cancel();
          throw new Error("Release response exceeded the shared body limit");
        }
        chunks.push(value);
      }
    } finally {
      reader.releaseLock();
    }

    const bytes = new Uint8Array(length);
    let offset = 0;
    for (const chunk of chunks) {
      bytes.set(chunk, offset);
      offset += chunk.byteLength;
    }
    return bytes;
  }

  async function fetchWithRetry(url, init, options = {}) {
    const timeoutMs = Number.isFinite(options?.timeoutMs)
      ? Math.max(100, Math.floor(options.timeoutMs))
      : 7000;
    const retries = Number.isFinite(options?.retries)
      ? Math.max(0, Math.floor(options.retries))
      : 2;
    let lastError = null;
    for (let i = 0; i <= retries; i++) {
      try {
        const resp = await fetchWithTimeout(url, init, timeoutMs);
        if (!RETRYABLE_STATUS.has(resp.status) || i >= retries) {
          return resp;
        }
        try {
          if (resp.body) await resp.body.cancel();
        } catch {
          // ignore
        }
      } catch (err) {
        lastError = err;
        if (i >= retries) break;
      }
      await sleep(backoffDelayMs(i));
    }
    throw lastError || new Error("fetch failed");
  }

  async function fetchWithTimeout(url, init, timeoutMs) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort("timeout"), timeoutMs);
    try {
      return await fetch(url, { ...init, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  function backoffDelayMs(attempt) {
    const base = Math.min(1200, 200 * (2 ** attempt));
    return base + Math.floor(Math.random() * 120);
  }

  function sleep(ms) {
    return new Promise((resolve) => setTimeout(resolve, ms));
  }

  async function safeReadText(resp) {
    try {
      return await resp.text();
    } catch {
      return "Upstream error";
    }
  }

  function appendVaryHeader(headers, value) {
    const current = headers.get("Vary");
    if (!current) {
      headers.set("Vary", value);
      return;
    }
    const parts = current
      .split(",")
      .map((v) => v.trim())
      .filter(Boolean);
    if (!parts.includes(value)) parts.push(value);
    headers.set("Vary", parts.join(", "));
  }

  export class RateLimiter {
    constructor(state, env) {
      this.state = state;
      this.env = env;
    }

    async fetch(request) {
      if (request.method !== "POST") {
        return new Response("Method Not Allowed", { status: 405 });
      }
      let payload;
      try {
        payload = await request.json();
      } catch {
        return new Response("Bad Request", { status: 400 });
      }

      const ip = typeof payload?.ip === "string" ? payload.ip : "";
      const bucket = typeof payload?.bucket === "string" ? payload.bucket : "";
      const max = Number(payload?.max);

      if (!ip || !bucket || !Number.isFinite(max) || max <= 0) {
        return new Response("Bad Request", { status: 400 });
      }

      // The day is read here, by the clock that the alarm deletes by: a request sent before
      // midnight and counted after it belongs to the new day and leaves nothing of the old one.
      const { dayKey, expiresAt } = getBeijingDayKeyAndExpiry();
      const key = `d:${dayKey}:${bucket}:${ip}`;
      const limit = Math.floor(max);
      const result = await this.state.storage.transaction(async (txn) => {
        const current = (await txn.get(key)) || 0;
        if (current >= limit) {
          return {
            allowed: false,
            remaining: 0,
            limit,
            reset: expiresAt,
          };
        }
        const next = current + 1;
        await txn.put(key, next);
        return {
          allowed: true,
          remaining: Math.max(limit - next, 0),
          limit,
          reset: expiresAt,
        };
      });

      // The counts hold IP addresses: an alarm at the day's end deletes them.
      if ((await this.state.storage.getAlarm()) === null) {
        await this.state.storage.setAlarm(expiresAt * 1000);
      }

      return new Response(JSON.stringify(result), {
        status: 200,
        headers: { "content-type": "application/json; charset=utf-8" },
      });
    }

    // Deletes the counts of every day but the current one, and comes back when that day ends
    // if it has counts of its own.
    async alarm() {
      const { dayKey, expiresAt } = getBeijingDayKeyAndExpiry();
      const current = `d:${dayKey}:`;
      const keys = [...(await this.state.storage.list({ prefix: "d:" })).keys()];
      const stale = keys.filter((key) => !key.startsWith(current));
      for (let i = 0; i < stale.length; i += 128) {
        await this.state.storage.delete(stale.slice(i, i + 128));
      }
      if (stale.length < keys.length) {
        await this.state.storage.setAlarm(expiresAt * 1000);
      }
    }
  }
  
