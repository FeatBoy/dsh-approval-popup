// Unit tests for @featboy/dsh-approval-popup pure logic.
// Zero dependencies: run with plain `node test/unit.test.mjs`.
import {
  normalizeOptions,
  isSupportedPlatform,
  isDebugEnabled,
  isLoopbackHostHeader,
  settleDecision
} from "../lib/index.js";

let pass = true;
const check = (cond, label) => {
  console.log(`${cond ? "PASS" : "FAIL"} - ${label}`);
  if (!cond) pass = false;
};

// --- normalizeOptions -----------------------------------------------------
{
  let o = normalizeOptions(undefined);
  check(o.width === 380 && o.accent === "#F5C518" && o.resubscribeMs === 5000, "defaults when undefined");
  o = normalizeOptions({ width: 420, accent: "#FF0000" });
  check(o.width === 420 && o.accent === "#FF0000" && o.height === 230, "partial override");
  o = normalizeOptions({ width: -5, accent: "red", pollMs: 0, enterMs: "abc" });
  check(o.width === 380 && o.accent === "#F5C518" && o.pollMs === 1000 && o.enterMs === 500, "invalid values fall back");
  o = normalizeOptions({ width: "480" });
  check(o.width === 480, "numeric string accepted");
  o = normalizeOptions(null);
  check(o.height === 230, "null input ok");
  o = normalizeOptions({ unknownKey: 1 });
  check(o.unknownKey === undefined, "unknown keys dropped");
  o = normalizeOptions({ accent: "#FFF" });
  check(o.accent === "#F5C518", "short hex color rejected");
  o = normalizeOptions({ maxSlots: 8.5 });
  check(o.maxSlots === 8.5, "float accepted (downstream int cast)");
}

// --- isSupportedPlatform --------------------------------------------------
{
  check(isSupportedPlatform("win32") === true, "win32 supported");
  check(isSupportedPlatform("darwin") === false, "darwin unsupported");
  check(isSupportedPlatform("linux") === false, "linux unsupported");
}

// --- isDebugEnabled -------------------------------------------------------
{
  const t = (v, expect) => {
    const got = isDebugEnabled({ DSH_APPROVAL_POPUP_DEBUG: v });
    check(got === expect, `debug env ${JSON.stringify(v)} -> ${got}`);
  };
  t(undefined, false);
  t("", false);
  t("0", false);
  t("off", false);
  t("no", false);
  t("false", false);
  t("1", true);
  t("true", true);
  t("YES", true);
  t("On", true);
  t(" 1 ", true);
}

// --- isLoopbackHostHeader -------------------------------------------------
{
  check(isLoopbackHostHeader("127.0.0.1:3080") === true, "loopback ip:port");
  check(isLoopbackHostHeader("localhost:3080") === true, "localhost");
  check(isLoopbackHostHeader("127.0.0.1") === true, "loopback bare");
  check(isLoopbackHostHeader("192.168.1.5:3080") === false, "LAN ip rejected");
  check(isLoopbackHostHeader("evil.example.com") === false, "hostname rejected");
  check(isLoopbackHostHeader(undefined) === false, "undefined rejected");
  check(isLoopbackHostHeader("") === false, "empty rejected");
  check(isLoopbackHostHeader("128.0.0.1:3080") === false, "non-loopback 128.x rejected");
}

// --- settleDecision -------------------------------------------------------
{
  const calls = [];
  const ctx = {
    apiProxy: { async respond(message) { calls.push(message); return { accepted: true }; } },
    logger: { warn: () => {} }
  };
  let r = await settleDecision(ctx, { rpcId: "r1", sessionId: "s1", approvalId: "a1", outcome: "allowed-once" });
  check(r.accepted === true, "valid allow accepted");
  check(calls.length === 1 && calls[0].rpcId === "r1" && calls[0].result.ok === true
    && calls[0].result.value.outcome === "allowed-once" && calls[0].result.value.sessionId === "s1"
    && calls[0].result.value.approvalId === "a1", "respond envelope shape");

  r = await settleDecision(ctx, { rpcId: "r2", sessionId: "s2", approvalId: "a2", outcome: "rejected" });
  check(r.accepted === true && calls[1].result.value.outcome === "rejected", "valid reject accepted");

  r = await settleDecision(ctx, { rpcId: "r3", sessionId: "s3", approvalId: "a3", outcome: "maybe" });
  check(r.accepted === false && r.reason === "bad-response" && calls.length === 2, "invalid outcome rejected without respond");

  r = await settleDecision(ctx, { rpcId: "", sessionId: "s4", approvalId: "a4", outcome: "allowed-once" });
  check(r.accepted === false, "empty rpcId rejected");

  r = await settleDecision(ctx, null);
  check(r.accepted === false, "null body rejected");

  const badCtx = { apiProxy: { async respond() { throw new Error("boom"); } }, logger: { warn: () => {} } };
  r = await settleDecision(badCtx, { rpcId: "r6", sessionId: "s6", approvalId: "a6", outcome: "allowed-once" });
  check(r.accepted === false && r.reason === "internal", "respond throw -> internal");
}

console.log("");
console.log(pass ? "ALL UNIT TESTS PASSED" : "SOME UNIT TESTS FAILED");
process.exit(pass ? 0 : 1);
