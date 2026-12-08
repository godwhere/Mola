import release from "./release-index.json" with { type: "json" };

const signingPath = "/v1/vocabulary/media-links";
const mediaPrefix = `/vocab/${release.version}/`;
const linkLifetime = 7200;
const maxBodyBytes = 16384;
const encoder = new TextEncoder();
const hex = (bytes) => Array.from(new Uint8Array(bytes), (byte) => byte.toString(16).padStart(2, "0")).join("");
const isDigest = (value) => typeof value === "string" && /^[a-f0-9]{64}$/.test(value);
const unhex = (value) => Uint8Array.from(value.match(/../g), (pair) => parseInt(pair, 16));

function response(status, code, extraHeaders = {}) {
    return Response.json({ code }, { status, headers: { "Cache-Control": "no-store", ...extraHeaders } });
}

function asset(name) {
    if (name.startsWith("packs/") && name.endsWith(".zip")) {
        const id = name.slice(6, -4);
        if (!Object.hasOwn(release.packs, id)) return null;
        const pack = release.packs[id];
        return { id, offset: 0, length: pack.bytes, kind: "application/zip", etag: `"${pack.sha256}"` };
    }
    if (name.startsWith("clips/")) {
        const filename = name.slice(6);
        if (!Object.hasOwn(release.clips, filename)) return null;
        const [id, offset, length] = release.clips[filename];
        const etag = `"${release.packs[id].sha256}-${offset}-${length}"`;
        return { id, offset, length, kind: "audio/mp4", etag };
    }
    return null;
}

async function signingKey(env) {
    if (!isDigest(env.MOLA_VOCAB_LINK_KEY)) return null;
    return crypto.subtle.importKey("raw", unhex(env.MOLA_VOCAB_LINK_KEY), { name: "HMAC", hash: "SHA-256" },
        false, ["sign", "verify"]);
}

function signedMessage(name, expires) {
    return encoder.encode(`${mediaPrefix}${name}\n${expires}`);
}

async function signedLinks(request, url, env) {
    if (request.method !== "POST") return response(405, "METHOD_NOT_ALLOWED", { Allow: "POST" });
    if (!isDigest(env.MOLA_VOCAB_ACCESS_DIGEST)) return response(503, "VOCABULARY_UNAVAILABLE");
    const authorization = /^Bearer ([A-Za-z0-9_-]{43})$/i.exec(request.headers.get("Authorization") || "");
    if (!authorization) return response(401, "VOCABULARY_ACCESS_REQUIRED");
    const supplied = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(authorization[1])));
    const expected = unhex(env.MOLA_VOCAB_ACCESS_DIGEST);
    let different = 0;
    for (let i = 0; i < expected.length; i++) different |= supplied[i] ^ expected[i];
    if (different) return response(401, "VOCABULARY_ACCESS_REQUIRED");

    let body;
    try {
        if (Number(request.headers.get("Content-Length")) > maxBodyBytes) throw new Error("size");
        const text = await request.text();
        if (encoder.encode(text).byteLength > maxBodyBytes) throw new Error("size");
        body = JSON.parse(text);
    } catch {
        return response(400, "INVALID_VOCABULARY_REQUEST");
    }
    if (!body || typeof body.version !== "string" || !Array.isArray(body.objects) ||
        body.objects.length < 1 || body.objects.length > 64 || new Set(body.objects).size !== body.objects.length ||
        body.objects.some((name) => typeof name !== "string" || name.length < 1 || name.length > 200)) {
        return response(400, "INVALID_VOCABULARY_REQUEST");
    }
    if (body.version !== release.version || body.objects.some((name) => !asset(name))) {
        return response(404, "VOCABULARY_OBJECT_NOT_FOUND");
    }

    const key = await signingKey(env);
    if (!key) return response(503, "VOCABULARY_UNAVAILABLE");
    const expires = Math.floor(Date.now() / 1000) + linkLifetime;
    const links = await Promise.all(body.objects.map(async (name) => {
        const target = new URL(mediaPrefix + name, url.origin);
        target.searchParams.set("expires", String(expires));
        target.searchParams.set("sig", hex(await crypto.subtle.sign("HMAC", key, signedMessage(name, expires))));
        return [name, target.href];
    }));
    return Response.json({ version: release.version, links: Object.fromEntries(links) },
        { headers: { "Cache-Control": "no-store" } });
}

function readRange(header, size) {
    const match = /^bytes=(\d*)-(\d*)$/.exec(header);
    if (!match || (!match[1] && !match[2])) return null;
    if (!match[1]) {
        const length = Math.min(Number(match[2]), size);
        return length > 0 ? { offset: size - length, length } : null;
    }
    const start = Number(match[1]);
    const end = match[2] ? Math.min(Number(match[2]), size - 1) : size - 1;
    return start < size && start <= end ? { offset: start, length: end - start + 1 } : null;
}

async function download(request, url, env) {
    if (request.method !== "GET" && request.method !== "HEAD") {
        return response(405, "METHOD_NOT_ALLOWED", { Allow: "GET, HEAD" });
    }
    const name = url.pathname.slice(mediaPrefix.length);
    const record = asset(name);
    if (!record) return response(404, "VOCABULARY_OBJECT_NOT_FOUND");
    const expiry = url.searchParams.get("expires") || "";
    const signature = url.searchParams.get("sig");
    const now = Math.floor(Date.now() / 1000);
    const expires = Number(expiry);
    if (!/^\d{10}$/.test(expiry) || expires <= now || expires > now + linkLifetime || !isDigest(signature)) {
        return response(403, "VOCABULARY_INVALID_LINK");
    }
    const key = await signingKey(env);
    if (!key) return response(503, "VOCABULARY_UNAVAILABLE");
    if (!await crypto.subtle.verify("HMAC", key, unhex(signature), signedMessage(name, expiry))) {
        return response(403, "VOCABULARY_INVALID_LINK");
    }

    const header = request.headers.get("Range");
    const validator = request.headers.get("If-Range");
    const partial = header && (!validator || validator === record.etag);
    const range = partial ? readRange(header, record.length) : { offset: 0, length: record.length };
    if (!range) return response(416, "INVALID_RANGE", { "Content-Range": `bytes */${record.length}` });
    const archive = `${mediaPrefix.slice(1)}packs/${record.id}.zip`;
    const object = request.method === "HEAD"
        ? await env.MOLA_AUDIO.head(archive)
        : await env.MOLA_AUDIO.get(archive, { range: { offset: record.offset + range.offset, length: range.length } });
    if (!object) return response(404, "VOCABULARY_OBJECT_NOT_FOUND");
    if (object.size !== release.packs[record.id].bytes) return response(503, "VOCABULARY_INVALID_ARCHIVE");

    const headers = new Headers({
        "Accept-Ranges": "bytes",
        "Content-Type": record.kind,
        "Content-Length": String(range.length),
        "Cache-Control": "private, no-store",
        ETag: record.etag,
    });
    if (partial) {
        headers.set("Content-Range", `bytes ${range.offset}-${range.offset + range.length - 1}/${record.length}`);
    }
    return new Response(request.method === "HEAD" ? null : object.body, { status: partial ? 206 : 200, headers });
}

export default {
    async fetch(request, env) {
        const url = new URL(request.url);
        if (url.pathname === signingPath) return signedLinks(request, url, env);
        if (url.pathname.startsWith(mediaPrefix)) return download(request, url, env);
        return response(404, "NOT_FOUND");
    },
};
