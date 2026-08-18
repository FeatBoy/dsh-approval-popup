// E2E tests for the HTTP endpoints and mux-frame handling with a mock ctx.
// Zero dependencies: plain `node test/e2e-endpoints.test.mjs`.
// On Windows popup.ps1 is temporarily renamed so no real dialog spawns;
// on other platforms apply() is inert anyway (Windows-only guard).
import { createServer } from "node:http";
import { connect } from "node:net";
import { renameSync, existsSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const __dirname = dirname(fileURLToPath(import.meta.url));
const PKG = join(__dirname, "..");
const PS1 = join(PKG, "popup.ps1");
const PS1_BAK = join(PKG, "popup.ps1.bak");
const isWindows = process.platform === "win32";
const hadPs1 = existsSync(PS1);
if (isWindows && hadPs1) renameSync(PS1, PS1_BAK); // no real dialogs during test

let pass = true;
const check = (cond, label) => {
  console.log(`${cond ? "PASS" : "FAIL"} - ${label}`);
  if (!cond) pass = false;
};

// controllable mux stream
const muxSubscribers = [];
const muxIterable = (request, signal) => {
  const sub = { frames: [], closed: false };
  muxSubscribers.push(sub);
  return (async function* () {
    try {
      while (!signal.aborted) {
        if (sub.frames.length > 0) yield sub.frames.shift();
        else await new Promise((r) => setTimeout(r, 10));
      }
    } finally {
      sub.closed = true;
    }
  })();
};

const routes = [];
const respondCalls = [];
const ctx = {
  apiProxy: {
    events: { mux: muxIterable },
    async respond(message) { respondCalls.push(message); return { accepted: true }; }
  },
  webServer: {
    port: 39999,
    register(r) { routes.push(r); return () => {}; }
  },
  sessions: { get: () => ({}) },
  sessionTitle: { get: () => ({ title: "测试会话" }) },
  get: () => undefined,
  logger: { warn: () => {} },
  effect: (fn) => fn()
};

const { apply } = await import(`file:///${PKG.replaceAll("\\", "/")}/lib/index.js`);
apply(ctx);

// The production plugin is intentionally inert outside Windows. Verify that
// contract without falling through into the Windows-only endpoint assertions.
if (!isWindows) {
  check(routes.length === 0, "non-Windows apply stays inert");
  console.log("");
  console.log(pass ? "ALL E2E TESTS PASSED" : "SOME E2E TESTS FAILED");
  process.exit(pass ? 0 : 1);
}

check(routes.length === 2, "two routes registered");
const statusRoute = routes.find((r) => r.path === "/api/approval-popup/status");
const respondRoute = routes.find((r) => r.path === "/api/approval-popup/respond");
check(!!statusRoute && !!respondRoute, "respond + status routes present");

const server = createServer((req, res) => {
  const r = req.url.startsWith("/api/approval-popup/status") ? statusRoute : respondRoute;
  r.handler(req, res);
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const port = server.address().port;

const post = async (path, body) => {
  const res = await fetch(`http://127.0.0.1:${port}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body)
  });
  let data = null;
  try { data = await res.json(); } catch {}
  return { status: res.status, data };
};
const get = async (path) => {
  const res = await fetch(`http://127.0.0.1:${port}${path}`);
  return { status: res.status, body: await res.json().catch(() => null) };
};

// --- respond endpoint -----------------------------------------------------
{
  // trust fence via raw socket (undici forbids overriding Host)
  const rawStatus = await new Promise((resolve) => {
    const sock = connect(port, "127.0.0.1", () => {
      sock.write([
        "POST /api/approval-popup/respond HTTP/1.1",
        "Host: evil.example.com",
        "Content-Type: application/json",
        "Content-Length: 2",
        "",
        "{}"
      ].join("\r\n"));
    });
    let buf = "";
    sock.on("data", (d) => { buf += d.toString("latin1"); if (buf.includes("\r\n\r\n")) { sock.destroy(); resolve(Number(buf.split("\r\n")[0].split(" ")[1])); } });
    sock.on("error", () => resolve(0));
  });
  check(rawStatus === 403, "non-loopback Host -> 403");

  let r = await fetch(`http://127.0.0.1:${port}/api/approval-popup/respond`, { method: "GET" });
  check(r.status === 405, "GET respond -> 405");

  r = await fetch(`http://127.0.0.1:${port}/api/approval-popup/respond`, {
    method: "POST", headers: { "content-type": "text/plain" }, body: "{}"
  });
  check(r.status === 415, "text/plain -> 415");

  r = await fetch(`http://127.0.0.1:${port}/api/approval-popup/respond`, {
    method: "POST", headers: { "content-type": "application/json" }, body: "not json"
  });
  check(r.status === 400, "bad json -> 400");

  r = await post("/api/approval-popup/respond", { rpcId: "r1", sessionId: "s1", approvalId: "a1", outcome: "maybe" });
  check(r.status === 409 && r.data.accepted === false, "invalid outcome -> 409");

  r = await post("/api/approval-popup/respond", { rpcId: "r2", sessionId: "s2", approvalId: "a2", outcome: "allowed-once" });
  check(r.status === 200 && r.data.accepted === true, "valid allow -> 200");
  check(respondCalls.length === 1 && respondCalls[0].rpcId === "r2" && respondCalls[0].result.ok === true
    && respondCalls[0].result.value.sessionId === "s2" && respondCalls[0].result.value.approvalId === "a2"
    && respondCalls[0].result.value.outcome === "allowed-once", "respond envelope forwarded");
}

// --- status endpoint + mux frame flow -------------------------------------
{
  let r = await get("/api/approval-popup/status?approvalId=unknown-id");
  check(r.status === 200 && r.body.pending === false, "unknown id -> pending=false");

  const sub = muxSubscribers[0];
  sub.frames.push({ rpcId: "rpc-1", payload: { type: "approval/requested", sessionId: "s1", approvalId: "aa-1", toolName: "pwsh", reason: "x" } });
  await new Promise((r2) => setTimeout(r2, 60));
  r = await get("/api/approval-popup/status?approvalId=aa-1");
  check(r.status === 200 && r.body.pending === true, "after requested -> pending=true");

  sub.frames.push({ rpcId: "rpc-2", payload: { type: "approval/resolved", sessionId: "s1", approvalId: "aa-1", outcome: "allowed-once" } });
  await new Promise((r2) => setTimeout(r2, 60));
  r = await get("/api/approval-popup/status?approvalId=aa-1");
  check(r.status === 200 && r.body.pending === false, "after resolved -> pending=false");

  r = await get("/api/approval-popup/status");
  check(r.status === 400, "missing approvalId -> 400");

  let post = await fetch(`http://127.0.0.1:${port}/api/approval-popup/status`, { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
  check(post.status === 405, "POST status -> 405");

  // dedupe: same approvalId twice must not double-register (still pending once)
  sub.frames.push({ rpcId: "rpc-3", payload: { type: "approval/requested", sessionId: "s1", approvalId: "aa-2", toolName: "pwsh" } });
  sub.frames.push({ rpcId: "rpc-4", payload: { type: "approval/requested", sessionId: "s1", approvalId: "aa-2", toolName: "pwsh" } });
  await new Promise((r2) => setTimeout(r2, 60));
  r = await get("/api/approval-popup/status?approvalId=aa-2");
  check(r.status === 200 && r.body.pending === true, "dedupe keeps pending");
}

server.close();
if (isWindows && hadPs1) renameSync(PS1_BAK, PS1);
console.log("");
console.log(pass ? "ALL E2E TESTS PASSED" : "SOME E2E TESTS FAILED");
process.exit(pass ? 0 : 1);
