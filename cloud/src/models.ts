import { HttpError, json } from "./index";
import type { Who } from "./team";

// iPhone App 的分析模型：App 本身不带模型，第一次在手机上分析前从这里下载（ios/BadmintonAnalysis/Analysis/ModelStore.swift）。
// 文件放在 R2 的 models/<版本>/<路径>，比如 models/20261209-1a2b3c4d/yolox_m_….mlpackage/Data/com.apple.CoreML/model.mlmodel。
// 当前版本的清单在 models/manifest.json：{version, created, files: [{path, size, sha256}]}，App 按 sha256 校验每个文件。
// 发布：Mac 上运行 scripts/publish_app_models.py（用节点钥匙 = 超级管理员），先传文件，最后 PUT 清单（清单里的文件必须都传好了）。
// 只能放可以商用的模型（NOTICE 里「Models shipped in the iPhone app」那张表）。
//
//   GET /models/manifest                      不用登录：当前清单；还没发布过就 404
//   GET /models/files/<版本>/<路径>             不用登录：文件本身，支持 Range（App 断点续传）
// 下载不用登录（2026-12-09 用户定：App 不登录就能用，隐私政策也这么写），按 IP 限速（wrangler.toml 的 MODEL_LIMITER）。
//   PUT /models/files/<版本>/<路径>             超级管理员：传一个文件（每个文件小于 95 MB，Worker 单个请求上限约 100 MB）
//   PUT /models/manifest                      超级管理员：发布这个版本

export interface ModelsEnv {
  BUCKET: R2Bucket;
  MODEL_LIMITER?: { limit(options: { key: string }): Promise<{ success: boolean }> }; // 没有绑定（本地测试）就不限速
}

const MANIFEST_KEY = "models/manifest.json";
const MAX_FILE = 95 * 1024 * 1024;
const VERSION = /^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$/;
const SEGMENT = /^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$/;
const SHA256 = /^[0-9a-f]{64}$/;

export interface ModelFile {
  path: string;
  size: number;
  sha256: string;
}

export interface ModelManifest {
  version: string;
  created: string;
  files: ModelFile[];
  note?: string;
}

const decode = (s: string) => {
  try {
    return decodeURIComponent(s);
  } catch {
    throw new HttpError(400, "文件路径不对");
  }
};

const validPath = (p: string) => p.length <= 240 && p.split("/").every((s) => SEGMENT.test(s));

function fileKey(version: string, path: string): string {
  if (!VERSION.test(version) || !validPath(path)) throw new HttpError(400, "模型版本或文件路径不对");
  return `models/${version}/${path}`;
}

function cleanManifest(raw: unknown): ModelManifest {
  const o = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  if (typeof o.version !== "string" || !VERSION.test(o.version)) throw new HttpError(400, "清单里的 version 不对");
  if (!Array.isArray(o.files) || !o.files.length || o.files.length > 500) throw new HttpError(400, "清单里的 files 不对");
  const seen = new Set<string>();
  const files = o.files.map((f) => {
    const x = (f && typeof f === "object" ? f : {}) as Record<string, unknown>;
    if (typeof x.path !== "string" || !validPath(x.path) || seen.has(x.path)) throw new HttpError(400, "清单里有不对的文件路径");
    if (typeof x.size !== "number" || !Number.isInteger(x.size) || x.size < 0 || x.size > MAX_FILE) throw new HttpError(400, `${x.path} 的大小不对`);
    if (typeof x.sha256 !== "string" || !SHA256.test(x.sha256)) throw new HttpError(400, `${x.path} 的 sha256 不对`);
    seen.add(x.path);
    return { path: x.path, size: x.size, sha256: x.sha256 };
  });
  const m: ModelManifest = { version: o.version, created: new Date().toISOString(), files };
  if (typeof o.note === "string" && o.note.trim()) m.note = o.note.trim().slice(0, 500);
  return m;
}

async function serveModelFile(req: Request, env: ModelsEnv, key: string): Promise<Response> {
  const object = await env.BUCKET.get(key, { range: req.headers });
  if (!object) throw new HttpError(404, "没有这个模型文件");
  // 一个版本的文件发布后不再改，手机和中间的缓存可以一直留着
  const headers = new Headers({ "accept-ranges": "bytes", etag: object.httpEtag, "cache-control": "public, max-age=31536000, immutable",
    "content-type": "application/octet-stream" });
  const range = object.range as { offset?: number; length?: number } | undefined;
  if (req.headers.has("range") && range && range.offset !== undefined) {
    const length = range.length ?? object.size - range.offset;
    headers.set("content-range", `bytes ${range.offset}-${range.offset + length - 1}/${object.size}`);
    headers.set("content-length", String(length));
    return new Response(object.body, { status: 206, headers });
  }
  headers.set("content-length", String(object.size));
  return new Response(object.body, { headers });
}

const isModelPath = (path: string) => path === "/models/manifest" || path.startsWith("/models/files/");

/** GET / HEAD /models/…, without an account; null for anything else. */
export async function modelsPublicApi(req: Request, env: ModelsEnv, path: string): Promise<Response | null> {
  if (!isModelPath(path) || (req.method !== "GET" && req.method !== "HEAD")) return null;
  if (env.MODEL_LIMITER) {
    const ip = req.headers.get("cf-connecting-ip") || "unknown";
    if (!(await env.MODEL_LIMITER.limit({ key: ip })).success) {
      return new Response(JSON.stringify({ error: "下载得太频繁，请过一分钟再试" }), {
        status: 429, headers: { "content-type": "application/json; charset=utf-8", "retry-after": "60" },
      });
    }
  }
  if (path === "/models/manifest") {
    const object = await env.BUCKET.get(MANIFEST_KEY);
    if (!object) throw new HttpError(404, "还没有发布分析模型");
    return new Response(object.body, { headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } });
  }
  const rest = path.slice("/models/files/".length);
  const slash = rest.indexOf("/");
  if (slash < 0) throw new HttpError(404, "没有这个模型文件");
  return serveModelFile(req, env, fileKey(rest.slice(0, slash), decode(rest.slice(slash + 1))));
}

/** PUT /models/… (the super admin publishes); null when the path is not one of these. */
export async function modelsApi(req: Request, env: ModelsEnv, path: string, who: Who): Promise<Response | null> {
  if (!isModelPath(path)) return null;
  const m = req.method;
  if (m !== "PUT") throw new HttpError(405, "不支持这个方法");
  if (!who.owner || who.mediaOnly) throw new HttpError(403, "只有超级管理员可以发布模型");
  if (path === "/models/manifest") {
    const manifest = cleanManifest(await req.json().catch(() => null));
    for (const f of manifest.files) {
      const head = await env.BUCKET.head(fileKey(manifest.version, f.path));
      if (!head) throw new HttpError(409, `${f.path} 还没有传`);
      if (head.size !== f.size) throw new HttpError(409, `${f.path} 传上来的大小（${head.size}）和清单（${f.size}）不一样`);
    }
    const body = JSON.stringify(manifest, null, 1);
    await env.BUCKET.put(`models/${manifest.version}/manifest.json`, body, { httpMetadata: { contentType: "application/json" } });
    await env.BUCKET.put(MANIFEST_KEY, body, { httpMetadata: { contentType: "application/json" } });
    return json({ version: manifest.version, files: manifest.files.length, bytes: manifest.files.reduce((a, f) => a + f.size, 0) });
  }
  const rest = path.slice("/models/files/".length);
  const slash = rest.indexOf("/");
  if (slash < 0) throw new HttpError(400, "缺少文件路径");
  const key = fileKey(rest.slice(0, slash), decode(rest.slice(slash + 1)));
  const size = Number(req.headers.get("content-length"));
  if (!Number.isFinite(size) || size > MAX_FILE) throw new HttpError(413, "模型文件太大（每个最多 95 MB）或缺少 Content-Length");
  if (!req.body) throw new HttpError(400, "没有文件内容");
  const object = await env.BUCKET.put(key, req.body, { httpMetadata: { contentType: "application/octet-stream" } });
  return json({ key, size: object?.size ?? size });
}
