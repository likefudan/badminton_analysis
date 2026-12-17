import { HttpError, json } from "./index";
import type { Who } from "./team";

// iPhone App 的分析模型：App 本身不带模型，第一次在手机上分析前从这里下载（ios/BadmintonAnalysis/Analysis/ModelStore.swift）。
// 文件放在 R2 的 models/<版本>/<路径>，比如 models/20261209-1a2b3c4d/yolox_m_….mlpackage/Data/com.apple.CoreML/model.mlmodel。
// 当前版本的清单在 models/manifest.json：{version, created, files: [{path, size, sha256}]}，App 按 sha256 校验每个文件。
// 发布：Mac 上运行 scripts/publish_app_models.py（用节点钥匙 = 超级管理员），先传文件，最后 PUT 清单（清单里的文件必须都传好了）。
// 只能放可以商用的模型（NOTICE 里「Models shipped in the iPhone app」那张表）。
//
//   GET /models/manifest                      不用登录：当前清单；还没发布过就 404
//   GET /models/android/manifest              不用登录：安卓 App 的当前清单（.tflite，scripts/android/publish_android_models.py），
//                                             和 iPhone 的分开，互不影响；版本名以 android- 开头
//   GET /models/files/<版本>/<路径>             不用登录：文件本身，支持 Range（App 断点续传）
// 下载不用登录（2026-12-09 用户定：App 不登录就能用，隐私政策也这么写），按 IP 限速（wrangler.toml 的 MODEL_LIMITER）。
//   PUT /models/files/<版本>/<路径>             超级管理员：传一个文件（每个文件小于 95 MB，Worker 单个请求上限约 100 MB）
//   PUT /models/manifest                      超级管理员：发布这个版本
//   PUT /models/android/manifest              超级管理员：发布安卓的版本
// 发布记录（scripts/model_release.py，仓库里 models/releases/<版本>.json）：每个版本有哪些模型、各自的版本、来源和许可证、
// 怎么转换的、测速、和上一版比怎样。放在 R2 的 models/releases/<版本>.json，给网站的「模型管理」页看。
// 用户 2026-12-10 定：模型细节不给普通用户看，所以只有超级管理员和管理员能读。
//   PUT /models/releases/<版本>                超级管理员：传一个版本的发布记录（发布脚本在 PUT 清单之前传）
//   GET /models/releases                      超级管理员、管理员：所有发布记录（新的在前）和线上当前的版本
//   GET /models/releases/<版本>                超级管理员、管理员：一个版本的发布记录

export interface ModelsEnv {
  BUCKET: R2Bucket;
  MODEL_LIMITER?: { limit(options: { key: string }): Promise<{ success: boolean }> }; // 没有绑定（本地测试）就不限速
}

const MANIFEST_KEY = "models/manifest.json";
const ANDROID_MANIFEST_KEY = "models/android/manifest.json";
const manifestKey = (path: string) => (path === "/models/android/manifest" ? ANDROID_MANIFEST_KEY : path === "/models/manifest" ? MANIFEST_KEY : null);
const RELEASES = "models/releases/";
const MAX_RECORD = 512 * 1024;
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

const isModelPath = (path: string) => manifestKey(path) !== null || path.startsWith("/models/files/");
const isReleasePath = (path: string) => path === "/models/releases" || path.startsWith("/models/releases/");

function cleanRecord(raw: unknown, version: string): Record<string, unknown> {
  const o = (raw && typeof raw === "object" && !Array.isArray(raw) ? raw : null) as Record<string, unknown> | null;
  if (!o || o.format !== 1) throw new HttpError(400, "发布记录的 format 不对");
  if (o.version !== version) throw new HttpError(400, "发布记录里的 version 和地址不一样");
  if (typeof o.note !== "string" || !o.note.trim()) throw new HttpError(400, "发布记录要有说明（note）");
  if (typeof o.created !== "string" || !Array.isArray(o.kinds)) throw new HttpError(400, "发布记录缺少 created 或 kinds");
  for (const k of o.kinds as unknown[]) {
    const kind = (k && typeof k === "object" ? k : {}) as Record<string, unknown>;
    if (typeof kind.kind !== "string" || !Array.isArray(kind.models)) throw new HttpError(400, "发布记录的 kinds 不对");
    for (const m of kind.models as unknown[]) {
      const x = (m && typeof m === "object" ? m : {}) as Record<string, unknown>;
      if (typeof x.name !== "string" || typeof x.version !== "string") throw new HttpError(400, "发布记录里的模型缺少 name 或 version");
    }
  }
  return o;
}

/** GET / PUT /models/releases…: the release records (scripts/model_release.py). */
async function releasesApi(req: Request, env: ModelsEnv, path: string, who: Who): Promise<Response> {
  const admin = who.role === "admin" && who.status === "active" && !who.mediaOnly;
  if (!admin) throw new HttpError(403, "只有管理员能看模型的发布记录");
  const version = path.startsWith("/models/releases/") ? path.slice("/models/releases/".length) : "";
  if (version && !VERSION.test(version)) throw new HttpError(400, "模型版本不对");
  if (req.method === "PUT") {
    if (!who.owner) throw new HttpError(403, "只有超级管理员可以发布模型");
    if (!version) throw new HttpError(405, "不支持这个方法");
    const text = await req.text();
    if (text.length > MAX_RECORD) throw new HttpError(413, "发布记录太大");
    let raw: unknown;
    try { raw = JSON.parse(text); } catch { throw new HttpError(400, "发布记录不是 JSON"); }
    const rec = cleanRecord(raw, version);
    await env.BUCKET.put(RELEASES + version + ".json", JSON.stringify(rec), { httpMetadata: { contentType: "application/json" } });
    return json({ version, bytes: text.length });
  }
  if (req.method !== "GET") throw new HttpError(405, "不支持这个方法");
  if (version) {
    const object = await env.BUCKET.get(RELEASES + version + ".json");
    if (!object) throw new HttpError(404, "没有这个版本的发布记录");
    return new Response(object.body, { headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } });
  }
  const keys: string[] = [];
  let cursor: string | undefined;
  do {
    const page = await env.BUCKET.list({ prefix: RELEASES, cursor });
    keys.push(...page.objects.map((o) => o.key));
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  const records = (await Promise.all(keys.map(async (k) => {
    const o = await env.BUCKET.get(k);
    return o ? (await o.json().catch(() => null)) as Record<string, unknown> | null : null;
  }))).filter((r): r is Record<string, unknown> => Boolean(r));
  records.sort((a, b) => String(b.created).localeCompare(String(a.created)));
  const manifest = await env.BUCKET.get(MANIFEST_KEY);
  const current = manifest ? ((await manifest.json().catch(() => null)) as { version?: string } | null)?.version ?? null : null;
  return json({ current, releases: records });
}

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
  const mk = manifestKey(path);
  if (mk) {
    const object = await env.BUCKET.get(mk);
    if (!object) throw new HttpError(404, "还没有发布分析模型");
    return new Response(object.body, { headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } });
  }
  const rest = path.slice("/models/files/".length);
  const slash = rest.indexOf("/");
  if (slash < 0) throw new HttpError(404, "没有这个模型文件");
  return serveModelFile(req, env, fileKey(rest.slice(0, slash), decode(rest.slice(slash + 1))));
}

/** PUT /models/… (the super admin publishes) and the release records; null when the path is not one of these. */
export async function modelsApi(req: Request, env: ModelsEnv, path: string, who: Who): Promise<Response | null> {
  if (isReleasePath(path)) return releasesApi(req, env, path, who);
  if (!isModelPath(path)) return null;
  const m = req.method;
  if (m !== "PUT") throw new HttpError(405, "不支持这个方法");
  if (!who.owner || who.mediaOnly) throw new HttpError(403, "只有超级管理员可以发布模型");
  const mk = manifestKey(path);
  if (mk) {
    const manifest = cleanManifest(await req.json().catch(() => null));
    // 安卓和 iPhone 的版本分开放，不会把一边的版本发布成另一边的
    if ((mk === ANDROID_MANIFEST_KEY) !== manifest.version.startsWith("android-")) {
      throw new HttpError(400, mk === ANDROID_MANIFEST_KEY ? "安卓模型的版本要以 android- 开头" : "android- 开头的版本要发布到 /models/android/manifest");
    }
    for (const f of manifest.files) {
      const head = await env.BUCKET.head(fileKey(manifest.version, f.path));
      if (!head) throw new HttpError(409, `${f.path} 还没有传`);
      if (head.size !== f.size) throw new HttpError(409, `${f.path} 传上来的大小（${head.size}）和清单（${f.size}）不一样`);
    }
    const body = JSON.stringify(manifest, null, 1);
    await env.BUCKET.put(`models/${manifest.version}/manifest.json`, body, { httpMetadata: { contentType: "application/json" } });
    await env.BUCKET.put(mk, body, { httpMetadata: { contentType: "application/json" } });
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
