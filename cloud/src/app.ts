// iPhone App 用的登录和账号接口：
//   POST   /api/v1/auth/apple          通过 Apple 登录（App 把 identityToken 交上来，这里验签名）
//   POST   /api/v1/auth/google/native  用 Google 登录（GoogleSignIn iOS SDK 的 idToken，这里验签名）
//   DELETE /api/v1/me                  在 App 里删除自己的账号（App Store 5.1.1(v)）
//   POST   /api/v1/auth/demo           App Store 审核员用的演示账号（邮箱 + 密码，密码由超级管理员在网站设置页生成）
// 两个登录接口都返回一个 App 用的登录令牌（bas_ 开头），App 存在 Keychain 里，以后用 Authorization: Bearer 带上。
// 令牌的权限和网页上的 Google 登录完全一样（同一套成员、角色、等批准）。接口说明见 cloud/README.md「iPhone App 接口」。

import { type Env, HttpError, json, sha256, hex, deleteVideo, sameSecret, getVideo } from "./index";

const USER_ID = "owner"; // 和 index.ts 一样（第一版只有一个用户）。入口模块只能导出函数，所以这里另写一份
import { type Who, upsertLogin, newSession, sessionUser, meJson, APP_SESSION_MS } from "./team";

export const DEFAULT_BUNDLE_ID = "dev.llmat.badmintonanalysis";
const APPLE_ISS = "https://appleid.apple.com";
const DELETED = "(deleted)"; // 删除账号后，他标过的东西记在这个名字下（匿名）

const superAdmin = (env: Env) => (env.ADMIN_GOOGLE_EMAIL ?? "").trim().toLowerCase();
const bundleId = (env: Env) => env.APPLE_BUNDLE_ID || DEFAULT_BUNDLE_ID;
// App 的 Google 登录：idToken 的 aud 是 iOS 客户端 ID；App 设了 serverClientID 时是网页客户端 ID。两个都认。
const googleAudiences = (env: Env) =>
  [...(env.GOOGLE_IOS_CLIENT_ID ?? "").split(","), env.GOOGLE_CLIENT_ID ?? ""].map((s) => s.trim()).filter(Boolean);
// googleIosClientId：App 的 Google 登录（ASWebAuthenticationSession + PKCE）要用 iOS 客户端 ID，从这里拿，不写死在 App 里。不是秘密
const iosClientId = (env: Env) => (env.GOOGLE_IOS_CLIENT_ID ?? "").split(",").map((s) => s.trim()).find(Boolean);
export const nativeConfig = (env: Env) => ({
  apple: true,
  googleNative: googleAudiences(env).length > 0,
  ...(iosClientId(env) ? { googleIosClientId: iosClientId(env) } : {}),
});

// ---------- JWT（RS256）验签 ----------

type Jwk = JsonWebKey & { kid?: string };
const jwksCache = new Map<string, { at: number; keys: Jwk[] }>();

const b64urlBytes = (s: string) => {
  const b = atob(s.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (s.length % 4)) % 4));
  return Uint8Array.from(b, (c) => c.charCodeAt(0));
};
const b64urlJson = (s: string) => JSON.parse(new TextDecoder().decode(b64urlBytes(s)));
const b64url = (data: Uint8Array | string) => {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

async function jwks(url: string, fresh: boolean): Promise<Jwk[]> {
  const hit = jwksCache.get(url);
  // 找不到 kid 时重新取一次（对方换了钥匙），但一分钟最多一次
  if (hit && (!fresh ? Date.now() - hit.at < 3600_000 : Date.now() - hit.at < 60_000)) return hit.keys;
  const res = await fetch(url);
  const data = (await res.json().catch(() => null)) as { keys?: Jwk[] } | null;
  if (!res.ok || !Array.isArray(data?.keys)) {
    if (hit) return hit.keys;
    throw new HttpError(502, "取不到登录服务的公钥，请稍后再试");
  }
  jwksCache.set(url, { at: Date.now(), keys: data.keys });
  return data.keys;
}

// 验 RS256 签名和时间，返回 claims；任何一步不对都返回 null
export async function verifyJwt(token: string, jwksUrl: string): Promise<Record<string, unknown> | null> {
  const parts = typeof token === "string" ? token.split(".") : [];
  if (parts.length !== 3 || token.length > 8000) return null;
  let header: { alg?: string; kid?: string }, claims: Record<string, unknown>;
  try {
    header = b64urlJson(parts[0]);
    claims = b64urlJson(parts[1]);
  } catch {
    return null;
  }
  if (header.alg !== "RS256" || !header.kid || !claims || typeof claims !== "object") return null;
  let jwk = (await jwks(jwksUrl, false)).find((k) => k.kid === header.kid);
  if (!jwk) jwk = (await jwks(jwksUrl, true)).find((k) => k.kid === header.kid);
  if (!jwk || jwk.kty !== "RSA") return null;
  try {
    const key = await crypto.subtle.importKey("jwk", { kty: "RSA", n: jwk.n, e: jwk.e, alg: "RS256", ext: true }, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
    const ok = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, b64urlBytes(parts[2]), new TextEncoder().encode(parts[0] + "." + parts[1]));
    if (!ok) return null;
  } catch {
    return null;
  }
  const now = Date.now() / 1000;
  if (typeof claims.exp !== "number" || claims.exp < now - 60) return null; // 允许一分钟的时钟误差
  if (typeof claims.iat === "number" && claims.iat > now + 300) return null;
  return claims;
}

const audOk = (aud: unknown, want: string[]) => (Array.isArray(aud) ? aud.some((a) => want.includes(a)) : typeof aud === "string" && want.includes(aud));
const truthy = (v: unknown) => v === true || v === "true";

async function loginResponse(env: Env, email: string, provider: "google" | "apple"): Promise<Response> {
  const token = await newSession(env, email, "app", provider);
  const who = (await sessionUser(env, token, "app")) as Who;
  return json({ token, expiresAt: new Date(Date.now() + APP_SESSION_MS).toISOString(), ...meJson(who) });
}

const loginFull = () => new HttpError(403, "等待批准的人太多了，请稍后再试或者联系管理员");

// ---------- 通过 Apple 登录 ----------
// body: { identityToken, nonce, authorizationCode?, name? }
//   nonce：App 生成的随机串原文；App 发给 Apple 的是它的 SHA-256（十六进制小写），identityToken 里的 nonce 就是这个哈希。
//   name：Apple 只在第一次登录时给名字，App 拿到就带上。

async function appleLogin(req: Request, env: Env): Promise<Response> {
  const body = (await req.json().catch(() => null)) as Record<string, unknown> | null;
  const idToken = typeof body?.identityToken === "string" ? body.identityToken : "";
  const nonce = typeof body?.nonce === "string" ? body.nonce : "";
  if (!idToken || !nonce) throw new HttpError(400, "缺少 identityToken 或 nonce");
  const claims = await verifyJwt(idToken, env.APPLE_JWKS_URL || "https://appleid.apple.com/auth/keys");
  if (!claims || claims.iss !== APPLE_ISS || !audOk(claims.aud, [bundleId(env)])) throw new HttpError(401, "Apple 登录没有通过验证");
  if (claims.nonce !== hex(await sha256(nonce))) throw new HttpError(401, "Apple 登录没有通过验证（nonce 不对）");
  const sub = typeof claims.sub === "string" ? claims.sub : "";
  if (!sub || sub.length > 255) throw new HttpError(401, "Apple 登录没有通过验证");
  const tokenEmail = typeof claims.email === "string" && truthy(claims.email_verified) ? claims.email.trim().toLowerCase() : "";
  const name = typeof body?.name === "string" ? body.name.trim().slice(0, 80) : "";

  // 先按 sub 找人（邮箱可能是中继邮箱，也可能以后变了）；没有就按 Apple 给的邮箱建成员或接上已有的成员
  const linked = await env.DB.prepare("SELECT email FROM users WHERE apple_sub = ?").bind(sub).first<{ email: string }>();
  let email = linked?.email ?? "";
  if (!email) {
    if (!tokenEmail) throw new HttpError(400, "Apple 没有给邮箱，请在 iPhone 的「设置 › Apple 账户 › 通过 Apple 登录」里删掉这个 App 后重新登录");
    const other = await env.DB.prepare("SELECT apple_sub FROM users WHERE email = ?").bind(tokenEmail).first<{ apple_sub: string | null }>();
    if (other?.apple_sub && other.apple_sub !== sub) throw new HttpError(409, "这个邮箱已经绑定了另一个 Apple 账号");
    email = tokenEmail;
  }
  if (await upsertLogin(env, email, name, null)) throw loginFull();
  await env.DB.prepare("UPDATE users SET apple_sub = ? WHERE email = ?").bind(sub, email).run();
  const code = typeof body?.authorizationCode === "string" ? body.authorizationCode : "";
  if (code) await saveAppleRefreshToken(env, email, code);
  return loginResponse(env, email, "apple");
}

// ---------- 用 Google 登录（App） ----------
// body: { idToken, nonce? }。和网页回调不一样：token 是 App 交上来的，所以必须验签名。

async function googleNativeLogin(req: Request, env: Env): Promise<Response> {
  const audiences = googleAudiences(env);
  if (!audiences.length) throw new HttpError(503, "服务器还没有配置 App 的 Google 登录");
  const body = (await req.json().catch(() => null)) as Record<string, unknown> | null;
  const idToken = typeof body?.idToken === "string" ? body.idToken : "";
  if (!idToken) throw new HttpError(400, "缺少 idToken");
  const claims = await verifyJwt(idToken, env.GOOGLE_JWKS_URL || "https://www.googleapis.com/oauth2/v3/certs");
  const issOk = claims?.iss === "https://accounts.google.com" || claims?.iss === "accounts.google.com";
  if (!claims || !issOk || !audOk(claims.aud, audiences)) throw new HttpError(401, "Google 登录没有通过验证");
  // App 传了 nonce（或者 token 里有 nonce）就必须对得上
  const nonce = typeof body?.nonce === "string" ? body.nonce : "";
  if ((nonce || claims.nonce !== undefined) && claims.nonce !== nonce) throw new HttpError(401, "Google 登录没有通过验证（nonce 不对）");
  const email = typeof claims.email === "string" ? claims.email.trim().toLowerCase() : "";
  if (!email || !truthy(claims.email_verified)) throw new HttpError(401, "这个 Google 账号的邮箱没有验证过");
  const name = typeof claims.name === "string" ? claims.name.slice(0, 80) : "";
  const picture = typeof claims.picture === "string" && claims.picture.startsWith("https://") ? claims.picture.slice(0, 500) : "";
  if (await upsertLogin(env, email, name, picture)) throw loginFull();
  return loginResponse(env, email, "google");
}

// ---------- 向 Apple 撤销授权（删除账号时，App Store 要求） ----------
// 需要 Apple 开发者后台建的「Sign in with Apple」密钥：APPLE_TEAM_ID、APPLE_KEY_ID、APPLE_PRIVATE_KEY（.p8 文件内容）。
// 没配置时登录照常，只是不存 refresh token，删除账号时也不撤销（返回 appleRevoked: false）。

const appleKeysReady = (env: Env) => Boolean(env.APPLE_TEAM_ID && env.APPLE_KEY_ID && env.APPLE_PRIVATE_KEY);

async function appleClientSecret(env: Env): Promise<string> {
  const pem = env.APPLE_PRIVATE_KEY!.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey("pkcs8", b64urlBytes(pem.replace(/\+/g, "-").replace(/\//g, "_")), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: "ES256", kid: env.APPLE_KEY_ID }));
  const payload = b64url(JSON.stringify({ iss: env.APPLE_TEAM_ID, iat: now, exp: now + 300, aud: APPLE_ISS, sub: bundleId(env) }));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head + "." + payload)));
  return `${head}.${payload}.${b64url(sig)}`;
}

async function saveAppleRefreshToken(env: Env, email: string, code: string): Promise<void> {
  if (!appleKeysReady(env)) return;
  try {
    const res = await fetch(env.APPLE_TOKEN_URL || "https://appleid.apple.com/auth/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ client_id: bundleId(env), client_secret: await appleClientSecret(env), code, grant_type: "authorization_code" }),
    });
    const data = (await res.json().catch(() => null)) as { refresh_token?: string } | null;
    if (res.ok && data?.refresh_token) await env.DB.prepare("UPDATE users SET apple_refresh_token = ? WHERE email = ?").bind(data.refresh_token, email).run();
    else console.error("apple code exchange failed", res.status);
  } catch (e) {
    console.error("apple code exchange failed", e);
  }
}

async function revokeApple(env: Env, refreshToken: string): Promise<boolean> {
  if (!appleKeysReady(env)) return false;
  try {
    const res = await fetch(env.APPLE_REVOKE_URL || "https://appleid.apple.com/auth/revoke", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ client_id: bundleId(env), client_secret: await appleClientSecret(env), token: refreshToken, token_type_hint: "refresh_token" }),
    });
    if (!res.ok) console.error("apple revoke failed", res.status);
    return res.ok;
  } catch (e) {
    console.error("apple revoke failed", e);
    return false;
  }
}

// ---------- 删除账号 ----------
// 删掉：成员记录、所有登录会话（网页和 App）、他传的录像和结果。他标过的球和击球、做完的任务改成匿名（(deleted)），
// 手上没做完的任务放回大厅。超级管理员不能删自己。

async function deleteMe(env: Env, who: Who): Promise<Response> {
  if (!who.email) throw new HttpError(400, "用口令登录的没有账号可以删除");
  if (who.email === superAdmin(env)) throw new HttpError(409, "超级管理员不能删除自己的账号");
  if (who.role === "admin" && who.status === "active") {
    const admins = await env.DB.prepare("SELECT COUNT(*) AS n FROM users WHERE role = 'admin' AND status = 'active'").first<{ n: number }>();
    if ((admins?.n ?? 0) <= 1) throw new HttpError(409, "你是最后一个管理员，不能删除账号");
  }
  const user = await env.DB.prepare("SELECT apple_refresh_token FROM users WHERE email = ?").bind(who.email).first<{ apple_refresh_token: string | null }>();
  const appleRevoked = user?.apple_refresh_token ? await revokeApple(env, user.apple_refresh_token) : false;
  const videos = await env.DB.prepare("SELECT id FROM videos WHERE uploader = ?").bind(who.email).all<{ id: string }>();
  for (const v of videos.results) await deleteVideo(env, v.id);
  const now = new Date().toISOString();
  await env.DB.batch([
    env.DB.prepare("UPDATE labels SET annotator = ? WHERE annotator = ?").bind(DELETED, who.email),
    env.DB.prepare("UPDATE stroke_labels SET annotator = ? WHERE annotator = ?").bind(DELETED, who.email),
    env.DB.prepare("UPDATE tasks SET status = 'open', assignee = '', lease_until = NULL, updated_at = ? WHERE assignee = ? AND status = 'claimed'").bind(now, who.email),
    env.DB.prepare("UPDATE tasks SET assignee = ? WHERE assignee = ?").bind(DELETED, who.email),
    env.DB.prepare("UPDATE ai_usage SET actor = ? WHERE actor = ?").bind(DELETED, who.email),
    env.DB.prepare("DELETE FROM sessions WHERE email = ?").bind(who.email),
    env.DB.prepare("DELETE FROM users WHERE email = ?").bind(who.email),
  ]);
  return json({ deleted: true, videos: videos.results.length, appleRevoked });
}

// ---------- App Store 审核员的演示账号 ----------
// 新账号要管理员批准，审核员等不了，所以 App 登录页下面有「演示账号登录」（邮箱 + 密码）。
// 密码由超级管理员在网站「设置 › App 审核员账号」里生成（只显示一次，库里只存加盐的 SHA-256；密码是随机的 20 位，
// 不怕猜），可以随时换或关掉。关掉后登录页不显示这个入口，已经登录的演示令牌也作废。
// 演示账号是只读的普通用户（users.demo = 1），只看得到超级管理员在「处理」页勾了「给 App 审核员看」的录像（videos.demo = 1），
// 看不到别的真人录像。它也能在 App 里删除自己（下次用密码登录会重新建）。

export const REVIEW_DEMO_EMAIL = "appreview@ba.llmat.dev";
const DEMO_KEY = "review_demo";
const DEMO_ALPHABET = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // 去掉了容易看错的 0 O 1 l I

type DemoSettings = { salt: string; hash: string; createdAt: string };

async function demoSettings(env: Env): Promise<DemoSettings | null> {
  const row = await env.DB.prepare("SELECT value FROM settings WHERE user_id = ? AND key = ?").bind(USER_ID, DEMO_KEY).first<{ value: string }>();
  try {
    const v = row ? (JSON.parse(row.value) as DemoSettings) : null;
    return v?.salt && v?.hash ? v : null;
  } catch {
    return null;
  }
}

export const reviewDemoReady = async (env: Env) => Boolean(await demoSettings(env));

async function demoLogin(req: Request, env: Env): Promise<Response> {
  const settings = await demoSettings(env);
  if (!settings) throw new HttpError(404, "没有开放演示账号");
  const body = (await req.json().catch(() => null)) as Record<string, unknown> | null;
  const email = typeof body?.email === "string" ? body.email.trim().toLowerCase() : "";
  const password = typeof body?.password === "string" ? body.password.trim() : "";
  const okPass = await sameSecret(hex(await sha256(settings.salt + password)), settings.hash);
  if (email !== REVIEW_DEMO_EMAIL || !password || !okPass) throw new HttpError(401, "邮箱或密码不对");
  const now = new Date().toISOString();
  await env.DB.prepare(
    `INSERT INTO users (email, name, picture, role, status, created_at, last_login_at, demo) VALUES (?, 'App Review', '', 'viewer', 'active', ?, ?, 1)
     ON CONFLICT (email) DO UPDATE SET role = 'viewer', status = 'active', demo = 1, can_analyze = 0, last_login_at = excluded.last_login_at`,
  )
    .bind(REVIEW_DEMO_EMAIL, now, now)
    .run();
  const token = await newSession(env, REVIEW_DEMO_EMAIL, "app", "demo");
  const who = (await sessionUser(env, token, "app")) as Who;
  return json({ token, expiresAt: new Date(Date.now() + APP_SESSION_MS).toISOString(), ...meJson(who) });
}

const demoPassword = () => {
  const bytes = crypto.getRandomValues(new Uint8Array(20));
  return [...bytes].map((b) => DEMO_ALPHABET[b % DEMO_ALPHABET.length]).join("");
};

async function demoInfo(env: Env): Promise<Response> {
  const settings = await demoSettings(env);
  const videos = await env.DB.prepare("SELECT id, title, filename FROM videos WHERE user_id = ? AND demo = 1 ORDER BY created_at DESC")
    .bind(USER_ID)
    .all<{ id: string; title: string | null; filename: string }>();
  return json({
    enabled: Boolean(settings),
    email: REVIEW_DEMO_EMAIL,
    createdAt: settings?.createdAt ?? null,
    videos: videos.results.map((v) => ({ id: v.id, title: v.title || v.filename })),
  });
}

// body: { enabled: true } 生成新密码（旧密码和已登录的演示令牌作废），返回明文一次；{ enabled: false } 关掉
async function saveDemo(req: Request, env: Env): Promise<Response> {
  const body = (await req.json().catch(() => null)) as { enabled?: unknown } | null;
  if (typeof body?.enabled !== "boolean") throw new HttpError(400, "要给 enabled: true 或 false");
  const dropSessions = env.DB.prepare("DELETE FROM sessions WHERE email = ?").bind(REVIEW_DEMO_EMAIL);
  if (!body.enabled) {
    await env.DB.batch([env.DB.prepare("DELETE FROM settings WHERE user_id = ? AND key = ?").bind(USER_ID, DEMO_KEY), dropSessions]);
    return demoInfo(env);
  }
  const password = demoPassword();
  const salt = hex(crypto.getRandomValues(new Uint8Array(16)));
  const value: DemoSettings = { salt, hash: hex(await sha256(salt + password)), createdAt: new Date().toISOString() };
  await env.DB.batch([
    env.DB.prepare("INSERT INTO settings (user_id, key, value) VALUES (?, ?, ?) ON CONFLICT (user_id, key) DO UPDATE SET value = excluded.value")
      .bind(USER_ID, DEMO_KEY, JSON.stringify(value)),
    dropSessions,
  ]);
  const info = await (await demoInfo(env)).json<Record<string, unknown>>();
  return json({ ...info, password });
}

// 一段录像给不给审核员看。body: { demo: true | false }
async function setVideoDemo(req: Request, env: Env, id: string): Promise<Response> {
  const body = (await req.json().catch(() => null)) as { demo?: unknown } | null;
  if (typeof body?.demo !== "boolean") throw new HttpError(400, "要给 demo: true 或 false");
  const v = await getVideo(env, id);
  if (v.uploader) throw new HttpError(409, "只能用超级管理员自己传的录像");
  await env.DB.prepare("UPDATE videos SET demo = ? WHERE id = ?").bind(body.demo ? 1 : 0, id).run();
  return json({ id, demo: body.demo });
}

// 只有超级管理员能用（index.ts 在确认是超级管理员之后调用）
export async function appOwnerApi(req: Request, env: Env, path: string): Promise<Response | null> {
  if (path === "/admin/review-demo" && req.method === "GET") return demoInfo(env);
  if (path === "/admin/review-demo" && req.method === "PUT") return saveDemo(req, env);
  const match = path.match(/^\/videos\/([0-9a-f-]{36})\/demo$/);
  if (match && req.method === "PUT") return setVideoDemo(req, env, match[1]);
  return null;
}

// 不用登录的 App 接口
export async function appPublicApi(req: Request, env: Env, path: string): Promise<Response | null> {
  if (path === "/auth/demo" && req.method === "POST") return demoLogin(req, env);
  if (path === "/auth/apple" && req.method === "POST") return appleLogin(req, env);
  if (path === "/auth/google/native" && req.method === "POST") return googleNativeLogin(req, env);
  return null;
}

// 登录后、在「等批准」检查之前：等批准和停用的账号也能删除自己
export async function appAccountApi(req: Request, env: Env, path: string, who: Who): Promise<Response | null> {
  if (path === "/me" && req.method === "DELETE") return deleteMe(env, who);
  return null;
}
