// 集成测试：iPhone App 的登录（Apple / Google 的 token 由测试自己签名，假的公钥服务）、App 令牌、
// 删除账号（含向假的 Apple 撤销授权）、手机上分析完只传结果。
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { spawn, execFileSync } from "node:child_process";
import { generateKeyPairSync, createSign, createVerify, createHash, randomBytes } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createServer } from "node:http";

const PORT = 8791;
const BASE = `http://127.0.0.1:${PORT}/api/v1`;
const TOKEN = "test-token";
const BUNDLE = "dev.llmat.badmintonanalysis";
const IOS_CLIENT = "ios-client.apps.googleusercontent.com";
const WEB_CLIENT = "web-client";
const state = mkdtempSync(join(tmpdir(), "ba-app-"));
let server;

// 假的 Apple 和 Google：公钥（JWKS）、Apple 的授权码换 refresh token、撤销授权
const ID_PORT = 8790;
const rsa = () => generateKeyPairSync("rsa", { modulusLength: 2048 });
const appleKey = rsa(), googleKey = rsa(), evilKey = rsa();
const jwk = (k, kid) => ({ ...k.publicKey.export({ format: "jwk" }), kid, alg: "RS256", use: "sig" });
// Sign in with Apple 的 .p8 密钥（P-256）：Worker 用它签 client_secret，假的 Apple 用公钥验
const p8 = generateKeyPairSync("ec", { namedCurve: "P-256" });
const p8Pem = p8.privateKey.export({ format: "pem", type: "pkcs8" }).toString().replace(/\n/g, "");
const exchanged = [], revoked = [];

function clientSecretOk(secret) {
  const [h, p, s] = secret.split(".");
  const v = createVerify("SHA256");
  v.update(`${h}.${p}`);
  const ok = v.verify({ key: p8.publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(s, "base64url"));
  const head = JSON.parse(Buffer.from(h, "base64url")), claims = JSON.parse(Buffer.from(p, "base64url"));
  return ok && head.alg === "ES256" && head.kid === "KEY123" && claims.iss === "TEAM123" && claims.sub === BUNDLE && claims.aud === "https://appleid.apple.com";
}

const idp = createServer((req, res) => {
  let body = "";
  req.on("data", (c) => (body += c));
  req.on("end", () => {
    const send = (code, data) => {
      res.writeHead(code, { "content-type": "application/json" });
      res.end(JSON.stringify(data));
    };
    if (req.url === "/apple/keys") return send(200, { keys: [jwk(appleKey, "apple-1")] });
    if (req.url === "/google/certs") return send(200, { keys: [jwk(googleKey, "google-1")] });
    const form = new URLSearchParams(body);
    if (form.get("client_id") !== BUNDLE || !clientSecretOk(form.get("client_secret") ?? "")) return send(400, { error: "invalid_client" });
    if (req.url === "/apple/token") {
      exchanged.push(form.get("code"));
      return send(200, { refresh_token: "rt-" + form.get("code"), access_token: "x", id_token: "x" });
    }
    if (req.url === "/apple/revoke") {
      revoked.push(form.get("token"));
      return send(200, {});
    }
    send(404, {});
  });
});

function sign(key, kid, claims) {
  const h = Buffer.from(JSON.stringify({ alg: "RS256", kid })).toString("base64url");
  const p = Buffer.from(JSON.stringify(claims)).toString("base64url");
  const s = createSign("RSA-SHA256");
  s.update(`${h}.${p}`);
  return `${h}.${p}.${s.sign(key.privateKey).toString("base64url")}`;
}
const now = () => Math.floor(Date.now() / 1000);
const sha = (s) => createHash("sha256").update(s).digest("hex");
const appleToken = (sub, extra = {}, nonce = "n-" + sub, key = appleKey) =>
  sign(key, "apple-1", { iss: "https://appleid.apple.com", aud: BUNDLE, sub, nonce: sha(nonce), iat: now(), exp: now() + 600, ...extra });
const googleToken = (email, extra = {}) =>
  sign(googleKey, "google-1", { iss: "https://accounts.google.com", aud: IOS_CLIENT, sub: "g-" + email, email, email_verified: true, name: email.split("@")[0], iat: now(), exp: now() + 600, ...extra });

const json = { "content-type": "application/json" };
const send = (method, path, body, headers = {}) => fetch(BASE + path, { method, headers: { ...json, ...headers }, body: body === undefined ? undefined : JSON.stringify(body) });
// App：只带 Bearer 令牌（不带 cookie，也不带 x-ba）
const app = (token) => ({
  get: (path) => fetch(BASE + path, { headers: { authorization: `Bearer ${token}` } }),
  send: (method, path, body) => send(method, path, body, { authorization: `Bearer ${token}` }),
  put: (path, data) => fetch(BASE + path, { method: "PUT", headers: { authorization: `Bearer ${token}` }, body: data }),
});
const owner = app(TOKEN); // 口令（超级管理员的权限）

async function appleLogin(sub, extra = {}, body = {}) {
  return send("POST", "/auth/apple", { identityToken: appleToken(sub, extra), nonce: "n-" + sub, ...body });
}

const sqlJson = (command) =>
  JSON.parse(execFileSync("npx", ["wrangler", "d1", "execute", "ba-db", "--local", "--persist-to", state, "--json", "--command", command], { env: { ...process.env, CI: "1" } }).toString())[0].results;

before(async () => {
  await new Promise((r) => idp.listen(ID_PORT, "127.0.0.1", r));
  execFileSync("npx", ["wrangler", "d1", "migrations", "apply", "ba-db", "--local", "--persist-to", state], { stdio: "ignore", env: { ...process.env, CI: "1" } });
  const idpUrl = `http://127.0.0.1:${ID_PORT}`;
  server = spawn("npx", ["wrangler", "dev", "--local", "--port", String(PORT), "--inspector-port", "9337", "--persist-to", state,
    "--var", `ACCESS_TOKEN:${TOKEN}`, "--var", "ADMIN_GOOGLE_EMAIL:boss@example.com",
    "--var", `GOOGLE_CLIENT_ID:${WEB_CLIENT}`, "--var", "GOOGLE_CLIENT_SECRET:test-secret", "--var", `GOOGLE_IOS_CLIENT_ID:${IOS_CLIENT}`,
    "--var", `APPLE_JWKS_URL:${idpUrl}/apple/keys`, "--var", `GOOGLE_JWKS_URL:${idpUrl}/google/certs`,
    "--var", `APPLE_TOKEN_URL:${idpUrl}/apple/token`, "--var", `APPLE_REVOKE_URL:${idpUrl}/apple/revoke`,
    "--var", "APPLE_TEAM_ID:TEAM123", "--var", "APPLE_KEY_ID:KEY123", "--var", `APPLE_PRIVATE_KEY:${p8Pem}`,
    "--show-interactive-dev-session=false"], { stdio: "ignore", env: { ...process.env, CI: "1" } });
  for (let i = 0; i < 120; i++) {
    try { if ((await fetch(BASE + "/me")).status === 401) return; } catch {}
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error("wrangler dev 没有起来");
});

after(() => {
  server?.kill();
  idp.close();
  rmSync(state, { recursive: true, force: true });
});

test("App 登录：Apple 和 Google 验签、令牌、等批准、删除账号、手机分析的结果", async () => {
  const config = await (await fetch(BASE + "/auth/config")).json();
  assert.equal(config.apple, true);
  assert.equal(config.googleNative, true);
  assert.equal(config.googleIosClientId, IOS_CLIENT);

  // ---- 通过 Apple 登录：验不过的都是 401，不发令牌 ----
  assert.equal((await send("POST", "/auth/apple", {})).status, 400);
  const bad = [
    { identityToken: appleToken("s1", { email: "a@x.com" }, "n-s1", evilKey), nonce: "n-s1" },       // 别人的钥匙签的
    { identityToken: appleToken("s1", { email: "a@x.com", aud: "com.other.app" }), nonce: "n-s1" },  // 别的 App
    { identityToken: appleToken("s1", { email: "a@x.com", iss: "https://evil.example" }), nonce: "n-s1" },
    { identityToken: appleToken("s1", { email: "a@x.com", exp: now() - 3600 }), nonce: "n-s1" },     // 过期
    { identityToken: appleToken("s1", { email: "a@x.com" }), nonce: "other" },                       // nonce 对不上
    { identityToken: appleToken("s1", { email: "a@x.com" }).slice(0, -4) + "AAAA", nonce: "n-s1" },  // 签名被改
  ];
  for (const b of bad) {
    const r = await send("POST", "/auth/apple", b);
    assert.equal(r.status, 401, JSON.stringify(await r.json()));
  }
  // 第一次登录没有邮箱：认不出是谁
  assert.equal((await appleLogin("s0")).status, 400);

  // 第一次登录：中继邮箱 + 名字（Apple 只给这一次）+ 授权码（换 refresh token，删账号时撤销用）
  const relay = "abc123@privaterelay.appleid.com";
  let r = await appleLogin("apple-sub-1", { email: relay, email_verified: "true", is_private_email: "true" }, { name: "小明", authorizationCode: "code-1" });
  assert.equal(r.status, 200);
  const first = await r.json();
  assert.match(first.token, /^bas_[0-9a-f]{64}$/);
  assert.equal(first.email, relay);
  assert.equal(first.name, "小明");
  assert.equal(first.status, "pending");
  assert.equal(first.via, "apple");
  assert.ok(Date.parse(first.expiresAt) > Date.now() + 80 * 86400e3);
  assert.deepEqual(exchanged, ["code-1"]);
  const ming = app(first.token);
  const me = await (await ming.get("/me")).json();
  assert.equal(me.status, "pending");
  assert.equal(me.via, "apple");
  // 等批准：看不到分享的录像，但登录就能在自己手机上分析（2026-12-09 用户定），只看得到自己的
  assert.equal(me.deviceAnalysis, true);
  assert.deepEqual((await (await ming.get("/videos")).json()).videos, []);
  assert.equal((await ming.get("/tasks")).status, 403);
  assert.equal((await ming.send("POST", "/videos", { filename: "a.mov", size: 10 })).status, 403); // 不能传原片给 Mac
  let pv = await ming.send("POST", "/videos", { source: "device", filename: "IMG_1.MOV" });
  assert.equal(pv.status, 201);
  const pid = (await pv.json()).id;
  assert.equal((await ming.put(`/videos/${pid}/results/review.summary.json`, "{}")).status, 200);
  assert.equal((await ming.send("POST", `/videos/${pid}/device-status`, { status: "done" })).status, 200);
  assert.deepEqual((await (await ming.get("/videos")).json()).videos.map((v) => v.id), [pid]);
  assert.equal((await ming.get(`/videos/${pid}/results/review.summary.json`)).status, 200);
  assert.equal((await (await ming.get("/ai")).json()).quota.reports.limit, 10);
  assert.equal((await ming.send("DELETE", `/videos/${pid}`)).status, 200);

  // 以后再登录：token 里没有邮箱、也没有名字，按 sub 认出是同一个人，名字不被清掉
  r = await appleLogin("apple-sub-1");
  assert.equal(r.status, 200);
  const again = await r.json();
  assert.equal(again.email, relay);
  assert.equal(again.name, "小明");
  assert.notEqual(again.token, first.token);

  // 令牌不能当网页 cookie 用，口令也不是 App 令牌
  assert.equal((await fetch(BASE + "/me", { headers: { cookie: `ba_sid=${first.token}` } })).status, 401);
  assert.equal((await app("bas_" + "0".repeat(64)).get("/me")).status, 401);

  // ---- 用 Google 登录（App） ----
  assert.equal((await send("POST", "/auth/google/native", {})).status, 400);
  for (const extra of [{ aud: "someone-else" }, { email_verified: false }, { iss: "https://evil.example" }, { exp: now() - 3600 }]) {
    const x = await send("POST", "/auth/google/native", { idToken: googleToken("eve@example.com", extra) });
    assert.equal(x.status, 401, JSON.stringify(extra));
  }
  const forged = sign(evilKey, "google-1", { iss: "https://accounts.google.com", aud: IOS_CLIENT, email: "boss@example.com", email_verified: true, exp: now() + 600 });
  assert.equal((await send("POST", "/auth/google/native", { idToken: forged })).status, 401);
  // nonce：token 里有就必须对上
  assert.equal((await send("POST", "/auth/google/native", { idToken: googleToken("boss@example.com", { nonce: "abc" }), nonce: "xyz" })).status, 401);
  assert.equal((await send("POST", "/auth/google/native", { idToken: googleToken("boss@example.com", { nonce: "abc" }) })).status, 401);
  r = await send("POST", "/auth/google/native", { idToken: googleToken("boss@example.com", { nonce: "abc" }), nonce: "abc" });
  assert.equal(r.status, 200);
  const bossLogin = await r.json();
  assert.equal(bossLogin.owner, true);
  assert.equal(bossLogin.role, "admin");
  assert.equal(bossLogin.via, "google");
  const boss = app(bossLogin.token);
  // 网页客户端 ID 当 aud（App 设了 serverClientID）也认
  r = await send("POST", "/auth/google/native", { idToken: googleToken("kim@example.com", { aud: WEB_CLIENT }) });
  assert.equal(r.status, 200);
  assert.equal((await r.json()).status, "pending");

  // 超级管理员用 App 令牌批准小明（Bearer 不需要 x-ba），小明就能看了
  r = await boss.send("POST", "/admin/users", { email: relay, role: "viewer", status: "active" });
  assert.equal(r.status, 200, await r.clone().text());
  const listed = (await r.json()).users.find((u) => u.email === relay);
  assert.equal(listed.apple, true);
  assert.equal((await ming.get("/videos")).status, 200);
  assert.equal((await ming.send("POST", "/videos", { filename: "x.mov", size: 10 })).status, 403); // 普通用户不能传

  // ---- 手机上分析完，只传结果 ----
  r = await boss.send("POST", "/videos", { source: "device", filename: "IMG_2000.MOV", size: 123456789, title: "周六双打", options: { mode: "doubles" }, meta: { fps: 60 }, device: "iPhone 16 Pro Max" });
  assert.equal(r.status, 201, await r.clone().text());
  const dv = await r.json();
  assert.equal(dv.source, "device");
  assert.equal(dv.status, "uploaded");
  assert.equal(dv.job.status, "processing");
  assert.equal(dv.job.node, "iPhone 16 Pro Max");
  assert.equal(dv.originalDeleted, true);
  // Mac 不会领它
  assert.equal((await (await owner.send("POST", "/node/claim", { node: "mac", tasks: ["process"] })).json()).video, null);
  // 小文件直接 PUT，大文件分片
  const summary = JSON.stringify({ schema: 1, rallies: 3 });
  assert.equal((await boss.put(`/videos/${dv.id}/results/review.summary.json`, summary)).status, 200);
  const up = await (await boss.send("POST", `/videos/${dv.id}/results/combined.mp4/multipart`)).json();
  const big = randomBytes(6 * 1024 * 1024), tail = randomBytes(1000);
  const p1 = await (await boss.put(`/videos/${dv.id}/results/combined.mp4/multipart?uploadId=${encodeURIComponent(up.uploadId)}&part=1`, big)).json();
  const p2 = await (await boss.put(`/videos/${dv.id}/results/combined.mp4/multipart?uploadId=${encodeURIComponent(up.uploadId)}&part=2`, tail)).json();
  r = await boss.send("POST", `/videos/${dv.id}/results/combined.mp4/multipart?uploadId=${encodeURIComponent(up.uploadId)}`, { parts: [p1, p2] });
  assert.equal(r.status, 200);
  assert.equal((await r.json()).size, big.length + tail.length);
  assert.equal((await boss.send("POST", `/videos/${dv.id}/device-status`, { status: "bogus" })).status, 400);
  r = await boss.send("POST", `/videos/${dv.id}/device-status`, { status: "done" });
  assert.equal(r.status, 200);
  assert.equal((await r.json()).job.status, "done");
  // 小明（普通用户）看得到，结果文件也能用 Bearer 取
  const seen = (await (await ming.get("/videos")).json()).videos.find((v) => v.id === dv.id);
  assert.ok(seen);
  assert.deepEqual(seen.results.map((x) => x.name).sort(), ["combined.mp4", "review.summary.json"]);
  assert.equal(await (await ming.get(`/videos/${dv.id}/results/review.summary.json`)).text(), summary);
  // 没有原片：不能重跑、不能准备标注材料、不能下载原片；Mac 录像不能用 device-status
  assert.equal((await boss.send("POST", `/videos/${dv.id}/job/retry`, {})).status, 409);
  assert.equal((await boss.send("POST", `/videos/${dv.id}/annot`, {})).status, 409);
  assert.equal((await boss.get(`/videos/${dv.id}/file`)).status, 410);
  const macVideo = await (await boss.send("POST", "/videos", { filename: "mac.mov", size: 10 })).json();
  assert.equal((await boss.send("POST", `/videos/${macVideo.id}/device-status`, { status: "done" })).status, 409);
  assert.equal((await boss.send("DELETE", `/videos/${macVideo.id}`)).status, 200);

  // 开了「能用 Mac 分析」的成员：也能传自己手机分析的结果
  assert.equal((await boss.send("POST", "/admin/users", { email: relay, canAnalyze: true })).status, 200);
  r = await ming.send("POST", "/videos", { source: "device", filename: "IMG_3000.MOV" });
  assert.equal(r.status, 201);
  const mine = await r.json();
  assert.equal(mine.uploader, relay);
  assert.equal((await ming.put(`/videos/${mine.id}/results/review.summary.json`, summary)).status, 200);
  assert.equal((await ming.send("POST", `/videos/${mine.id}/device-status`, { status: "done" })).status, 200);
  // 手机上重跑后处理：读回合胜负标注、记下同步到哪一次；网页的「重跑后处理」指到手机
  const { changedAt } = await (await ming.send("PUT", `/videos/${mine.id}/rally-labels`, { items: [{ frame: 90, winner: "near" }] })).json();
  const labels = await (await ming.get(`/videos/${mine.id}/rally-labels`)).json();
  assert.deepEqual([labels.changedAt, labels.labels["90"].winner], [changedAt, "near"]);
  assert.equal((await ming.send("POST", `/videos/${mine.id}/rally-labels/synced`, { changedAt })).status, 200);
  assert.equal((await (await ming.get(`/videos/${mine.id}`)).json()).rallyLabels.syncedAt, changedAt);
  // 手机上重新分析（改双打、画分析区域）：换选项、删旧结果，标注留着
  r = await ming.send("POST", `/videos/${mine.id}/device-redo`, { options: { mode: "doubles", region: { keep: [[[0, 0], [1, 0], [1, 1]]] } } });
  assert.equal(r.status, 200);
  const redone = await r.json();
  assert.deepEqual([redone.options.mode, redone.options.region.keep.length, redone.results.length, redone.job.status], ["doubles", 1, 0, "processing"]);
  assert.equal(redone.rallyLabels.count, 1);
  assert.equal((await boss.send("POST", `/videos/${macVideo.id}/device-redo`, {})).status, 404); // 删掉了；Mac 的录像也不行
  r = await ming.send("POST", `/videos/${mine.id}/job/retry`, { only: "cards" });
  assert.equal(r.status, 409);
  assert.match((await r.json()).error, /在手机上重跑后处理/);
  // 但不能往超级管理员的录像里传结果
  assert.equal((await ming.put(`/videos/${dv.id}/results/x.json`, "{}")).status, 403);

  // ---- 删除账号 ----
  // 小明标过的球（记在他名下）
  execFileSync("npx", ["wrangler", "d1", "execute", "ba-db", "--local", "--persist-to", state, "--command",
    `INSERT INTO labels (video_id, frame, visibility, x, y, status, updated_at, annotator) VALUES ('${dv.id}', 5, 1, 1, 2, 'human', '2026-01-01', '${relay}')`], { stdio: "ignore", env: { ...process.env, CI: "1" } });
  // 超级管理员不能删自己；口令没有账号
  r = await boss.send("DELETE", "/me");
  assert.equal(r.status, 409);
  assert.match((await r.json()).error, /超级管理员/);
  assert.equal((await owner.send("DELETE", "/me")).status, 400);
  // 等批准的账号也能删
  const kimToken = (await (await send("POST", "/auth/google/native", { idToken: googleToken("kim@example.com") })).json()).token;
  r = await app(kimToken).send("DELETE", "/me");
  assert.equal(r.status, 200);
  assert.equal((await app(kimToken).get("/me")).status, 401);

  r = await ming.send("DELETE", "/me");
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { deleted: true, videos: 1, appleRevoked: true });
  assert.deepEqual(revoked, ["rt-code-1"]);
  assert.equal((await ming.get("/me")).status, 401);
  assert.equal((await app(again.token).get("/me")).status, 401); // 所有令牌都作废
  assert.equal((await boss.get(`/videos/${mine.id}`)).status, 404); // 他的录像和结果删了
  assert.equal((await boss.get(`/videos/${dv.id}`)).status, 200); // 别人的不动
  assert.deepEqual(sqlJson(`SELECT annotator FROM labels WHERE video_id = '${dv.id}'`), [{ annotator: "(deleted)" }]);
  assert.deepEqual(sqlJson(`SELECT COUNT(*) AS n FROM users WHERE email = '${relay}'`), [{ n: 0 }]);
  // 再用同一个 Apple 账号登录：是新的、等批准的账号
  r = await appleLogin("apple-sub-1", { email: relay, email_verified: true });
  assert.equal(r.status, 200);
  assert.equal((await r.json()).status, "pending");

  // ---- App 退出：令牌作废 ----
  r = await boss.send("POST", "/auth/logout");
  assert.equal(r.status, 200);
  assert.equal((await boss.get("/me")).status, 401);
});

test("App Store 审核员的演示账号：密码由超级管理员生成，只读，只看得到勾了的录像", async () => {
  const DEMO = "appreview@ba.llmat.dev";
  const demoLogin = (email, password) => send("POST", "/auth/demo", { email, password });
  // 没开：登录页不显示入口，接口 404
  assert.equal((await (await fetch(BASE + "/auth/config")).json()).demoLogin, false);
  assert.equal((await demoLogin(DEMO, "x")).status, 404);
  // 只有超级管理员能开
  const kim = app((await (await send("POST", "/auth/google/native", { idToken: googleToken("kim2@example.com") })).json()).token);
  assert.equal((await kim.send("PUT", "/admin/review-demo", { enabled: true })).status, 403);
  assert.equal((await owner.send("PUT", "/admin/review-demo", {})).status, 400);
  let r = await owner.send("PUT", "/admin/review-demo", { enabled: true });
  assert.equal(r.status, 200);
  const on = await r.json();
  assert.equal(on.enabled, true);
  assert.equal(on.email, DEMO);
  assert.match(on.password, /^[A-Za-z2-9]{20}$/);
  assert.equal((await (await owner.get("/admin/review-demo")).json()).password, undefined); // 只显示一次
  assert.equal((await (await fetch(BASE + "/auth/config")).json()).demoLogin, true);
  // 库里只存加盐哈希
  assert.ok(!JSON.stringify(sqlJson("SELECT value FROM settings WHERE key = 'review_demo'")).includes(on.password));

  for (const [e, p] of [[DEMO, "wrong"], ["other@ba.llmat.dev", on.password], [DEMO, ""]]) assert.equal((await demoLogin(e, p)).status, 401);
  r = await demoLogin(" AppReview@ba.llmat.dev ", on.password);
  assert.equal(r.status, 200);
  const login = await r.json();
  assert.match(login.token, /^bas_[0-9a-f]{64}$/);
  assert.equal(login.status, "active"); // 不用等批准
  assert.equal(login.role, "viewer");
  assert.equal(login.via, "demo");
  assert.equal(login.demo, true);
  const demo = app(login.token);
  // App 的 AI 报告（只交统计摘要）：演示账号是批准过的，能用，按每月次数算
  const reviewInfo = await (await demo.get("/app/review")).json();
  assert.equal(reviewInfo.approved, true);
  assert.deepEqual(reviewInfo.quota.reports, { used: 0, limit: 10 });

  // 两段处理完的录像（手机分析的，结果已传），只勾一段
  const make = async (name) => {
    const v = await (await owner.send("POST", "/videos", { source: "device", filename: name })).json();
    await owner.put(`/videos/${v.id}/results/review.summary.json`, "{}");
    await owner.send("POST", `/videos/${v.id}/device-status`, { status: "done" });
    return v.id;
  };
  const shown = await make("demo.mov"), hidden = await make("private.mov");
  assert.equal((await demo.get("/videos")).status, 200);
  assert.deepEqual((await (await demo.get("/videos")).json()).videos, []);
  assert.equal((await kim.send("PUT", `/videos/${shown}/demo`, { demo: true })).status, 403);
  r = await owner.send("PUT", `/videos/${shown}/demo`, { demo: true });
  assert.equal(r.status, 200);
  assert.deepEqual((await (await owner.get("/admin/review-demo")).json()).videos.map((v) => v.id), [shown]);
  const list = (await (await demo.get("/videos")).json()).videos;
  assert.deepEqual(list.map((v) => v.id), [shown]);
  assert.equal(list[0].demo, true);
  assert.equal((await demo.get(`/videos/${shown}/results/review.summary.json`)).status, 200);
  assert.equal((await demo.get(`/videos/${hidden}`)).status, 404);
  assert.equal((await demo.get(`/videos/${hidden}/results/review.summary.json`)).status, 404);
  // 只读
  assert.equal((await demo.send("PUT", `/videos/${shown}/players`, { names: ["a"] })).status, 403);
  // 但能在手机上分析，自己的结果自己看得到（审核员要能试核心功能）；不能传原片给 Mac
  assert.equal(login.deviceAnalysis, true);
  assert.equal((await demo.send("POST", "/videos", { filename: "x.mov", size: 10 })).status, 403);
  r = await demo.send("POST", "/videos", { source: "device", filename: "x.mov" });
  assert.equal(r.status, 201);
  const own = (await r.json()).id;
  assert.equal((await demo.put(`/videos/${own}/results/review.summary.json`, "{}")).status, 200);
  assert.equal((await demo.send("POST", `/videos/${own}/device-status`, { status: "done" })).status, 200);
  assert.deepEqual((await (await demo.get("/videos")).json()).videos.map((v) => v.id).sort(), [own, shown].sort());
  assert.equal((await demo.send("DELETE", `/videos/${own}`)).status, 200);
  assert.equal((await demo.send("PUT", `/videos/${shown}/demo`, { demo: false })).status, 403);
  // 有人在成员页把它改成管理员、开「能用 Mac 分析」也不行
  await owner.send("POST", "/admin/users", { email: DEMO, role: "admin", canAnalyze: true });
  const me = await (await demo.get("/me")).json();
  assert.equal(me.role, "viewer");
  assert.equal(me.owner, false);
  assert.equal(me.canAnalyze, false);
  assert.equal((await demo.get("/admin/users")).status, 403);

  // 换密码：旧密码和已登录的令牌作废
  const next = await (await owner.send("PUT", "/admin/review-demo", { enabled: true })).json();
  assert.notEqual(next.password, on.password);
  assert.equal((await demo.get("/me")).status, 401);
  assert.equal((await demoLogin(DEMO, on.password)).status, 401);
  const demo2 = app((await (await demoLogin(DEMO, next.password)).json()).token);
  // 审核员试删除账号：能删，下次登录重新建，还是只看得到勾了的录像
  assert.equal((await demo2.send("DELETE", "/me")).status, 200);
  const demo3 = app((await (await demoLogin(DEMO, next.password)).json()).token);
  assert.deepEqual((await (await demo3.get("/videos")).json()).videos.map((v) => v.id), [shown]);
  // 关掉
  assert.equal((await (await owner.send("PUT", "/admin/review-demo", { enabled: false })).json()).enabled, false);
  assert.equal((await demo3.get("/me")).status, 401);
  assert.equal((await demoLogin(DEMO, next.password)).status, 404);
  assert.equal((await (await fetch(BASE + "/auth/config")).json()).demoLogin, false);
});
