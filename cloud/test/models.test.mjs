// 集成测试：App 的分析模型（发布、下载、断点续传、谁能用）。
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { spawn, execFileSync } from "node:child_process";
import { randomBytes, createHash } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createServer } from "node:http";

const PORT = 8789;
const ORIGIN = `http://127.0.0.1:${PORT}`;
const BASE = `${ORIGIN}/api/v1`;
// wrangler dev 把请求的域名换成 wrangler.toml 里的网站域名，所以回调地址是它
const CALLBACK = "http://ba.llmat.dev/api/v1/auth/google/callback";
const TOKEN = "test-token";
const state = mkdtempSync(join(tmpdir(), "ba-models-"));
let server;

// 假的 Google：授权码就是邮箱，换回来的 id_token 里写着这个邮箱
const G_PORT = 8788;
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
const google = createServer((req, res) => {
  let body = "";
  req.on("data", (c) => (body += c));
  req.on("end", () => {
    const form = new URLSearchParams(body);
    if (form.get("client_secret") !== "test-secret" || form.get("grant_type") !== "authorization_code" || form.get("redirect_uri") !== CALLBACK) {
      res.writeHead(400, { "content-type": "application/json" });
      return res.end(JSON.stringify({ error: "invalid_grant" }));
    }
    const [email, flag] = form.get("code").split("|");
    const claims = {
      iss: "https://accounts.google.com", aud: flag === "aud" ? "someone-else" : "test-client", email, email_verified: flag !== "unverified",
      name: email.split("@")[0], exp: Math.floor(Date.now() / 1000) + 600,
    };
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ id_token: `${b64({ alg: "none" })}.${b64(claims)}.sig` }));
  });
});

const json = { "content-type": "application/json" };
const bearer = { authorization: `Bearer ${TOKEN}` };
// 口令（节点、老的登录方式）
const call = (path, init = {}) => fetch(BASE + path, { ...init, headers: { ...bearer, ...(init.headers || {}) } });
const post = (path, body) => call(path, { method: "POST", headers: json, body: JSON.stringify(body ?? {}) });
// 用 Google 登录的浏览器：只带 cookie 和 x-ba
const as = (cookie) => ({
  get: (path) => fetch(BASE + path, { headers: { cookie } }),
  post: (path, body) => fetch(BASE + path, { method: "POST", headers: { cookie, "x-ba": "1", ...json }, body: JSON.stringify(body ?? {}) }),
  put: (path, body) => fetch(BASE + path, { method: "PUT", headers: { cookie, "x-ba": "1", ...json }, body: JSON.stringify(body ?? {}) }),
  send: (method, path, body) => fetch(BASE + path, { method, headers: { cookie, "x-ba": "1", ...json }, body: JSON.stringify(body ?? {}) }),
});
const cookieFrom = (res, name) => {
  const c = res.headers.getSetCookie().find((x) => x.startsWith(name + "="));
  return c ? c.split(";")[0] : "";
};

async function login(code) {
  const start = await fetch(BASE + "/auth/google/start", { redirect: "manual" });
  assert.equal(start.status, 302);
  const to = new URL(start.headers.get("location"));
  assert.equal(to.origin + to.pathname, `http://127.0.0.1:${G_PORT}/auth`);
  assert.equal(to.searchParams.get("client_id"), "test-client");
  assert.equal(to.searchParams.get("redirect_uri"), CALLBACK);
  assert.equal(to.searchParams.get("scope"), "openid email profile");
  const back = await fetch(`${BASE}/auth/google/callback?code=${encodeURIComponent(code)}&state=${to.searchParams.get("state")}`, {
    redirect: "manual", headers: { cookie: cookieFrom(start, "ba_oauth") },
  });
  assert.equal(back.status, 302);
  return { location: back.headers.get("location"), cookie: cookieFrom(back, "ba_sid") };
}

const sql = (command) =>
  execFileSync("npx", ["wrangler", "d1", "execute", "ba-db", "--local", "--persist-to", state, "--command", command], { stdio: "ignore", env: { ...process.env, CI: "1" } });

before(async () => {
  await new Promise((r) => google.listen(G_PORT, "127.0.0.1", r));
  execFileSync("npx", ["wrangler", "d1", "migrations", "apply", "ba-db", "--local", "--persist-to", state], { stdio: "ignore", env: { ...process.env, CI: "1" } });
  server = spawn("npx", ["wrangler", "dev", "--local", "--port", String(PORT), "--inspector-port", "9339", "--persist-to", state,
    "--var", `ACCESS_TOKEN:${TOKEN}`, "--var", "ADMIN_GOOGLE_EMAIL:boss@example.com", "--var", "AI_API_KEY:fake", "--var", "GOOGLE_CLIENT_ID:test-client", "--var", "GOOGLE_CLIENT_SECRET:test-secret",
    "--var", `GOOGLE_AUTH_URL:http://127.0.0.1:${G_PORT}/auth`, "--var", `GOOGLE_TOKEN_URL:http://127.0.0.1:${G_PORT}/token`,
    "--show-interactive-dev-session=false"], { stdio: "ignore", env: { ...process.env, CI: "1" } });
  for (let i = 0; i < 120; i++) {
    try { if ((await fetch(BASE + "/me")).status === 401) return; } catch {}
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error("wrangler dev 没有起来");
});

after(() => {
  server?.kill();
  google.close();
  rmSync(state, { recursive: true, force: true });
});



const sha = (b) => createHash("sha256").update(b).digest("hex");
const putFile = (version, path, data) => call(`/models/files/${version}/${path}`, { method: "PUT", body: data });
const putManifest = (m) => call("/models/manifest", { method: "PUT", headers: json, body: JSON.stringify(m) });

test("分析模型：发布、下载、断点续传、谁能用", async () => {
  // 还没发布
  let res;
  for (let i = 0; i < 10; i++) {
    if (i) await new Promise((r) => setTimeout(r, 500)); // 本地模拟的 R2 刚启动时偶尔还没就绪
    res = await call("/models/manifest");
    if (res.status !== 500) break;
  }
  assert.equal(res.status, 404);

  const v = "20261209-abc";
  const big = randomBytes(5000);
  const small = Buffer.from('{"tree": 1}');
  const files = [
    { path: "x_det_fp16.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: big.length, sha256: sha(big) },
    { path: "hit_side_model.json", size: small.length, sha256: sha(small) },
  ];
  assert.equal((await putFile(v, files[0].path, big)).status, 200);
  // 清单里的文件没传完：不能发布
  assert.equal((await putManifest({ version: v, files })).status, 409);
  assert.equal((await putFile(v, files[1].path, small)).status, 200);
  // 大小对不上、路径不对、sha256 不对
  assert.equal((await putManifest({ version: v, files: [{ ...files[1], size: 3 }] })).status, 409);
  assert.equal((await putManifest({ version: v, files: [{ ...files[1], path: "../x" }] })).status, 400);
  assert.equal((await putManifest({ version: v, files: [{ ...files[1], sha256: "zz" }] })).status, 400);
  assert.equal((await putFile(v, "a/%2F.b", small)).status, 400);
  res = await putManifest({ version: v, files, note: "test" });
  assert.equal(res.status, 200, await res.clone().text());
  assert.deepEqual(await res.json(), { version: v, files: 2, bytes: big.length + small.length });

  const m = await (await call("/models/manifest")).json();
  assert.equal(m.version, v);
  assert.deepEqual(m.files, files);

  // 整个文件，和从中间接着下（Range）
  res = await call(`/models/files/${v}/${files[0].path}`);
  assert.equal(res.status, 200);
  assert.ok(Buffer.from(await res.arrayBuffer()).equals(big));
  res = await call(`/models/files/${v}/${files[0].path}`, { headers: { range: "bytes=1000-" } });
  assert.equal(res.status, 206);
  assert.equal(res.headers.get("content-range"), `bytes 1000-4999/5000`);
  assert.ok(Buffer.from(await res.arrayBuffer()).equals(big.subarray(1000)));
  assert.equal((await call(`/models/files/${v}/nope.bin`)).status, 404);

  // 批准过的普通用户能下载，不能发布；没批准的不能下载；没登录的 401
  const c = (await login("boss@example.com")).cookie; // 第一个登录的 = 超级管理员
  const boss = as(c);
  const vic = as((await login("vic@example.com")).cookie);
  assert.equal((await vic.get("/models/manifest")).status, 200); // 等批准的也能下（登录就能在手机上分析）
  assert.equal((await boss.post("/admin/users", { email: "vic@example.com", status: "active", role: "viewer" })).status, 200);
  assert.equal((await vic.get("/models/manifest")).status, 200);
  assert.equal((await vic.get(`/models/files/${v}/${files[1].path}`)).status, 200);
  assert.equal((await vic.put("/models/manifest", { version: v, files })).status, 403);
  assert.equal((await fetch(BASE + "/models/manifest")).status, 401);
});
