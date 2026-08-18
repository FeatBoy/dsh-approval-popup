/**
 * @featboy/dsh-approval-popup — host-only plugin (Windows)
 *
 * Pops a native Windows dialog (session title + tool name + reason + Approve /
 * Reject buttons) whenever ANY session requests approval, so the user is
 * notified globally instead of only inside the conversation UI.
 *
 * Wiring:
 *  1. Subscribes to the ApiProxy mux frame stream (`events.mux`), which
 *     broadcasts `approval/requested` frames carrying a STABLE rpcId (the same
 *     id the browser channel echoes back through POST /api/respond).
 *  2. On an `approval/requested` frame it spawns `popup.ps1` (a detached
 *     Windows PowerShell WPF dialog) with the request facts.
 *  3. The dialog posts the user's decision back to the local HTTP endpoint
 *     `POST /api/approval-popup/respond` registered by this plugin.
 *  4. The endpoint validates the envelope and forwards it to
 *     `ctx.apiProxy.respond(...)` — the same settlement path the browser UI
 *     uses — so the requesting tool call resolves and the conversation UI
 *     updates (approval/resolved broadcast).
 *  5. The dialog polls `GET /api/approval-popup/status` once a second and
 *     dismisses itself (with the exit animation) when the request was already
 *     settled from the Web UI or another channel.
 *
 * The mux stream replays still-pending approval frames on open, so requests
 * that arrived before this plugin warmed up (e.g. right after a restart) are
 * still surfaced.
 *
 * Windows-only: on any other platform the plugin loads but stays inert
 * (see {@link isSupportedPlatform}).
 */
import { spawn } from "node:child_process";
import { appendFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

/**
 * Brand helper mirroring `RpcId` from @deepseek-ai/dsh-host-apiproxy (the
 * runtime value is a plain identity — the brand exists at the type level).
 * Defined locally so this package keeps ZERO runtime dependencies and can be
 * unit-tested without installing the DSH host packages.
 * @param id - opaque request identifier.
 * @returns the same string.
 */
function RpcId(id) {
	return id;
}

/** Stable Cordis plugin name. */
const name = "approval-popup";
/** Required host services: the gateway (mux stream + respond), the route registry, the session store, and the title service. */
const inject = ["apiProxy", "webServer", "sessions", "sessionTitle"];

/**
 * Whether this plugin can run on the given platform. The dialog stack is WPF
 * over Windows PowerShell, so only win32 is supported; other platforms load
 * the plugin inert (a console warning, no endpoints, no subscriptions).
 * @param platform - `process.platform` value.
 * @returns true only on Windows.
 */
export function isSupportedPlatform(platform) {
	return platform === "win32";
}

/** Env var that turns diagnostic logging on (default: off). */
const DEBUG_ENV = "DSH_APPROVAL_POPUP_DEBUG";
/**
 * Whether diagnostic logging is enabled for the given environment.
 * Accepts `1` / `true` / `yes` / `on` (case-insensitive).
 * @param env - an environment lookup (e.g. `process.env`).
 * @returns true when the debug env var is set to an enabling value.
 */
export function isDebugEnabled(env) {
	const value = env[DEBUG_ENV];
	if (typeof value !== "string") return false;
	switch (value.trim().toLowerCase()) {
		case "1":
		case "true":
		case "yes":
		case "on":
			return true;
		default:
			return false;
	}
}

/** Diagnostic log path (always writable; failures are swallowed). */
const LOG_PATH = join(tmpdir(), "dsh-approval-popup.log");
/** Append one diagnostic line to the log file (only when debug is enabled). */
function diag(message) {
	if (!isDebugEnabled(process.env)) return;
	try {
		appendFileSync(LOG_PATH, `${new Date().toISOString()} ${message}\n`);
	} catch {
		// logging must never break the plugin
	}
}

/** Local HTTP endpoint the popup process posts the user decision to. */
const RESPOND_PATH = "/api/approval-popup/respond";
/** Local HTTP endpoint the popup process polls for pending status. */
const STATUS_PATH = "/api/approval-popup/status";
/** Valid decision outcomes (mirrors the browser client vocabulary). */
const OUTCOMES = new Set(["allowed-once", "rejected"]);

/**
 * Default popup appearance/behavior options. Every key is overridable through
 * the plugin config in `cordis.patch.yml` (see README); the values are passed
 * to `popup.ps1` inside the spawn payload (`options` field).
 */
export const DEFAULT_OPTIONS = Object.freeze({
	// dialog geometry (CSS-pixel-ish DIP units)
	width: 380,
	height: 230,
	edge: 16,
	gap: 12,
	maxSlots: 8,
	// animation timings (ms)
	enterMs: 500,
	exitMs: 350,
	pulseMs: 400,
	pulseDurationMs: 3200,
	// pending-status polling interval (ms)
	pollMs: 1000,
	// mux resubscribe delay after an unexpected stream end (ms)
	resubscribeMs: 5000,
	// colors (#RRGGBB)
	accent: "#F5C518",
	background: "#141619",
	rejectBackground: "#262A33",
	reasonBackground: "#1D2027",
	reasonBorder: "#2C3039"
});

/** Numeric option keys (validated as positive finite numbers). */
const NUMERIC_KEYS = new Set(["width", "height", "edge", "gap", "maxSlots", "enterMs", "exitMs", "pulseMs", "pulseDurationMs", "pollMs", "resubscribeMs"]);
/** Color option keys (validated as #RRGGBB). */
const COLOR_KEYS = new Set(["accent", "background", "rejectBackground", "reasonBackground", "reasonBorder"]);

/**
 * Merge an optional partial config over the defaults with per-key validation.
 * Invalid or missing values fall back to the defaults; unknown keys are
 * dropped. Pure and testable.
 * @param input - plugin config (from cordis.patch.yml) or undefined.
 * @returns a complete, validated options object.
 */
export function normalizeOptions(input) {
	const src = input !== null && typeof input === "object" ? input : {};
	const out = {};
	for (const key of Object.keys(DEFAULT_OPTIONS)) {
		const value = src[key];
		if (value === void 0) {
			out[key] = DEFAULT_OPTIONS[key];
			continue;
		}
		if (NUMERIC_KEYS.has(key)) {
			const n = Number(value);
			out[key] = Number.isFinite(n) && n > 0 ? n : DEFAULT_OPTIONS[key];
			continue;
		}
		if (COLOR_KEYS.has(key)) {
			out[key] = typeof value === "string" && /^#[0-9a-fA-F]{6}$/.test(value) ? value : DEFAULT_OPTIONS[key];
			continue;
		}
		out[key] = value;
	}
	return out;
}

/** Whether a Host header names a loopback authority (the popup trust fence). */
function isLoopbackHostHeader(host) {
	if (typeof host !== "string" || host === "") return false;
	try {
		const url = new URL(`http://${host}`);
		const name = url.hostname;
		if (name === "localhost" || name === "[::1]") return true;
		const parts = name.split(".");
		return parts.length === 4 && parts.every((part) => /^\d{1,3}$/.test(part) && Number(part) <= 255) && parts[0] === "127";
	} catch {
		return false;
	}
}

/**
 * Resolve the display title for one session: the log-backed title service
 * first, the owning workspace title second, then a short session id.
 * @param ctx - host plugin context.
 * @param sessionId - the session asking for approval.
 * @returns a non-empty display title.
 */
function sessionDisplayTitle(ctx, sessionId) {
	try {
		const session = ctx.sessions.get(sessionId);
		if (session !== void 0) {
			const snapshot = ctx.sessionTitle?.get(session);
			if (snapshot?.title !== void 0 && snapshot.title !== "") return snapshot.title;
		}
	} catch {
		// title service lookup must never block the popup
	}
	try {
		const registry = ctx.get("workspaceRegistry");
		const workspace = registry?.list().find((w) => w.sessionIds.includes(sessionId));
		if (workspace?.title !== void 0 && workspace.title !== "") return workspace.title;
	} catch {
		// optional service
	}
	return `会话 ${sessionId.slice(0, 8)}`;
}

/**
 * Spawn the WinForms dialog with the request facts. Detached and silent: the
 * dialog process outlives nothing it must not, and its console is hidden.
 * @param ctx - host plugin context.
 * @param frame - the approval/requested mux frame (rpcId + payload).
 * @returns nothing; failures are logged, never thrown to the stream loop.
 */
function spawnPopup(ctx, frame, options) {
	const payload = frame.payload;
	const scriptPath = fileURLToPath(new URL("../popup.ps1", import.meta.url));
	diag(`spawnPopup: script=${scriptPath} exists=${existsSync(scriptPath)} frame=${JSON.stringify(frame).slice(0, 300)}`);
	if (!existsSync(scriptPath)) {
		ctx.logger?.warn?.("[approval-popup] popup.ps1 not found at", scriptPath);
		return;
	}
	const data = JSON.stringify({
		sessionId: payload.sessionId,
		approvalId: payload.approvalId,
		rpcId: frame.rpcId,
		title: sessionDisplayTitle(ctx, payload.sessionId),
		toolName: payload.toolName ?? "未知工具",
		reason: payload.reason ?? "（未提供原因）",
		endpoint: `http://127.0.0.1:${String(ctx.webServer.port)}${RESPOND_PATH}`,
		options
	});
	const payloadBase64 = Buffer.from(data, "utf8").toString("base64");
	const powershell = process.env.ProgramFiles !== void 0 && existsSync(`${process.env.ProgramFiles}\\PowerShell\\7\\pwsh.exe`)
		? `${process.env.ProgramFiles}\\PowerShell\\7\\pwsh.exe`
		: "powershell.exe";
	diag(`spawnPopup: interpreter=${powershell} cwd=${process.cwd()}`);
	// NOTE: `detached: true` and `windowsHide: true` are deliberately absent —
	// both make powershell.exe (5.1) exit immediately before the WinForms
	// dialog can appear (windowsHide -> STATUS_DLL_INIT_FAILED 0xC0000142,
	// detached -> clean exit ~150ms). The console is hidden by the script's
	// own `-WindowStyle Hidden` argument instead.
	const child = spawn(powershell, [
		"-NoProfile",
		"-ExecutionPolicy", "Bypass",
		"-WindowStyle", "Hidden",
		"-File", scriptPath,
		"-PayloadBase64", payloadBase64
	], {
		stdio: "ignore"
	});
	child.unref();
	child.on("spawn", () => {
		diag(`spawnPopup: spawned pid=${String(child.pid)}`);
	});
	child.on("error", (error) => {
		diag(`spawnPopup: error ${error.message}`);
		ctx.logger?.warn?.("[approval-popup] failed to start dialog:", error);
	});
	child.on("exit", (code, signal) => {
		diag(`spawnPopup: exited code=${String(code)} signal=${String(signal)}`);
	});
}

/**
 * Validate one popup decision and settle it through the ApiProxy respond
 * path (the same one the browser approval UI uses).
 * @param ctx - host plugin context.
 * @param body - parsed JSON body.
 * @returns { accepted, reason? } — the transport receipt verdict.
 */
async function settleDecision(ctx, body) {
	if (typeof body !== "object" || body === null) return { accepted: false, reason: "bad-response" };
	const { rpcId, sessionId, approvalId, outcome } = body;
	if (typeof rpcId !== "string" || rpcId === "" || typeof sessionId !== "string" || sessionId === "" || typeof approvalId !== "string" || approvalId === "") {
		return { accepted: false, reason: "bad-response" };
	}
	if (typeof outcome !== "string" || !OUTCOMES.has(outcome)) return { accepted: false, reason: "bad-response" };
	try {
		return await ctx.apiProxy.respond({
			rpcId: RpcId(rpcId),
			result: {
				ok: true,
				value: { sessionId, approvalId, outcome }
			}
		});
	} catch (error) {
		ctx.logger?.warn?.("[approval-popup] respond failed:", error);
		return { accepted: false, reason: "internal" };
	}
}

/**
 * Mount the mux subscription and the popup decision endpoint.
 * @param ctx - host plugin context carrying apiProxy, webServer, sessions, sessionTitle.
 */
function apply(ctx, config) {
	// Windows-only: load inert (no endpoints, no subscriptions) elsewhere so a
	// cross-platform DSH deployment never fails on this plugin's absence.
	if (!isSupportedPlatform(process.platform)) {
		ctx.logger?.warn?.("[approval-popup] Windows-only plugin; disabled on platform " + process.platform);
		return;
	}
	const options = normalizeOptions(config);
	diag("apply: begin options=" + JSON.stringify(options));
	const seen = /* @__PURE__ */ new Set();
	const abort = new AbortController();
	diag("apply: begin");

	const handleFrame = (frame) => {
		const payload = frame?.payload;
		if (payload === void 0) {
			diag("handleFrame: frame without payload");
			return;
		}
		if (payload.type === "approval/requested") {
			diag(`handleFrame: approval/requested id=${String(payload.approvalId ?? "")}`);
			if (seen.has(payload.approvalId)) {
				diag("handleFrame: deduped");
				return;
			}
			seen.add(payload.approvalId);
			spawnPopup(ctx, frame, options);
		} else if (payload.type === "approval/resolved") {
			diag(`handleFrame: approval/resolved id=${String(payload.approvalId ?? "")}`);
			seen.delete(payload.approvalId);
		}
	};

	const runStream = async () => {
		while (!abort.signal.aborted) {
			try {
				diag("runStream: subscribing to mux");
				const frames = ctx.apiProxy.events.mux({
					rpcId: RpcId("approval-popup-subscriber"),
					payload: {}
				}, abort.signal);
				diag("runStream: subscribed, consuming");
				for await (const frame of frames) handleFrame(frame);
				if (abort.signal.aborted) break;
				diag("runStream: stream ended; resubscribing");
				ctx.logger?.warn?.("[approval-popup] mux stream ended; resubscribing");
			} catch (error) {
				if (abort.signal.aborted) break;
				diag(`runStream: error ${error instanceof Error ? error.message : String(error)}`);
				ctx.logger?.warn?.("[approval-popup] mux stream failed; resubscribing:", error);
			}
			await new Promise((resolve) => {
				const timer = setTimeout(resolve, options.resubscribeMs);
				abort.signal.addEventListener("abort", () => {
					clearTimeout(timer);
					resolve();
				}, { once: true });
			});
		}
		diag("runStream: stopped");
	};

	ctx.effect(() => {
		runStream();
		return () => {
			diag("effect cleanup: aborting");
			abort.abort();
		};
	}, "approval-popup: mux subscription");

	diag("apply: registering respond endpoint");
	ctx.effect(() => ctx.webServer.register({
		kind: "exact",
		path: RESPOND_PATH,
		handler: async (req, res) => {
			if (!isLoopbackHostHeader(req.headers.host)) {
				res.writeHead(403, { "content-type": "text/plain; charset=utf-8" });
				res.end("forbidden");
				return;
			}
			if (req.method !== "POST") {
				res.writeHead(405, { "content-type": "text/plain; charset=utf-8" });
				res.end("method not allowed");
				return;
			}
			if (String(req.headers["content-type"] ?? "").split(";", 1)[0]?.trim().toLowerCase() !== "application/json") {
				res.writeHead(415, { "content-type": "text/plain; charset=utf-8" });
				res.end("content type must be application/json");
				return;
			}
			let body;
			try {
				const chunks = [];
				for await (const chunk of req) chunks.push(chunk);
				body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
			} catch {
				res.writeHead(400, { "content-type": "text/plain; charset=utf-8" });
				res.end("body is not JSON");
				return;
			}
			const receipt = await settleDecision(ctx, body);
			res.writeHead(receipt.accepted ? 200 : 409, { "content-type": "application/json; charset=utf-8" });
			res.end(JSON.stringify(receipt));
		}
	}), "approval-popup: respond endpoint");

	// Pending-status probe: the popup process polls this every second so it can
	// dismiss itself (with the exit animation) when the request was already
	// settled from the Web UI or another channel. `seen` mirrors the gateway's
	// pending approvals: added on approval/requested, removed on
	// approval/resolved, replayed for still-pending requests on mux open.
	diag("apply: registering status endpoint");
	ctx.effect(() => ctx.webServer.register({
		kind: "exact",
		path: STATUS_PATH,
		handler: (req, res) => {
			if (!isLoopbackHostHeader(req.headers.host)) {
				res.writeHead(403, { "content-type": "text/plain; charset=utf-8" });
				res.end("forbidden");
				return;
			}
			if (req.method !== "GET" && req.method !== "HEAD") {
				res.writeHead(405, { "content-type": "text/plain; charset=utf-8" });
				res.end("method not allowed");
				return;
			}
			let approvalId;
			try {
				approvalId = new URL(req.url ?? "/", "http://x").searchParams.get("approvalId") ?? "";
			} catch {
				res.writeHead(400, { "content-type": "text/plain; charset=utf-8" });
				res.end("bad request");
				return;
			}
			if (approvalId === "") {
				res.writeHead(400, { "content-type": "text/plain; charset=utf-8" });
				res.end("approvalId required");
				return;
			}
			res.writeHead(200, { "content-type": "application/json; charset=utf-8", "cache-control": "no-cache" });
			res.end(JSON.stringify({ pending: seen.has(approvalId) }));
		}
	}), "approval-popup: status endpoint");
}

export { RESPOND_PATH, STATUS_PATH, apply, inject, isLoopbackHostHeader, name, settleDecision };
