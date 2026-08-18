# @featboy/dsh-approval-popup

> **⚠️ NOT an official DeepSeek project.** This is an independent, community
> plugin for the [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)
> Web surface (`dsh web`). It is not affiliated with or endorsed by DeepSeek.

A host-side plugin for **DeepSeek Harness** that surfaces **every** session's
approval request as a native **Windows** notification-style dialog — session
title, tool name, reason, and Approve / Reject buttons — so you never miss a
pending approval hidden in another conversation tab.

![Windows only](https://img.shields.io/badge/platform-Windows-blue) ![DSH 0.1.0-rc.6](https://img.shields.io/badge/DSH-0.1.0--rc.6-purple) ![MIT](https://img.shields.io/badge/license-MIT-green)

## Features

- **Global notification** — any session's approval request pops a dialog in the
  bottom-right corner of the primary screen, without stealing keyboard focus
  from whatever you are doing (coding, chatting, etc.).
- **Rounded dark card, amber accent** — near-black background, amber border,
  rounded corners and buttons, drop shadow, matching the DSH Web UI approval
  look.
- **Slide animations** — slides in from the right (500 ms ease-out), slides out
  to the right (350 ms ease-in) after a decision.
- **Attention pulse** — border color, shadow glow and a full-card mask pulse
  for ~3 s on arrival so you notice it without being interrupted.
- **Stacking** — concurrent requests stack upward from the bottom-right corner
  (cross-process slot file with a file lock; dead entries auto-pruned).
- **Web UI sync dismissal** — if you approve/reject in the Web UI instead, the
  dialog dismisses itself (with the exit animation) within ~1 s.
- **Settled elsewhere safe** — clicking the dialog after the request was
  already handled dismisses it silently (no confusing "cannot connect" error).
- **Fully configurable** — geometry, colors, animation timings, polling
  interval and stacking depth are overridable via the plugin config.

## Requirements

| Requirement | Value |
|---|---|
| OS | **Windows only** (`os: ["win32"]`; inert on other platforms) |
| DSH | `dsh web` — tested against `0.1.0-rc.6` |
| PowerShell | 5.1+ (WPF assemblies ship with Windows) |
| Node | ≥ 18 |

## Install

Run from a release/clone directory (defaults to the `web` profile):

```powershell
# from the repo root
.\install.ps1

# custom profile or DSH home, replace a legacy registration non-interactively
.\install.ps1 -Profile web -DSHHome "$env:USERPROFILE\.dsh" -Force
```

What it does:

1. Copies (or refreshes) the package at `$DSH_HOME/profiles/node_modules/@featboy/dsh-approval-popup/`.
2. Merges the loader registration into `$DSH_HOME/profiles/<Profile>/cordis.patch.yml`
   — appends an `- insert:` block, never touching existing content. Idempotent.
3. If an existing `approval-popup` row points at a *different* package (e.g. a
   legacy `@deepseek-ai` copy), it warns and (with confirmation or `-Force`)
   **replaces that block** — running two approval plugins would collide on the
   same HTTP routes.

Then **restart `dsh web`** (host plugins load at boot).

Running the installer again refreshes the installed package files without
duplicating or rewriting an existing correct registration.

## Uninstall

```powershell
.\uninstall.ps1          # optional: -Profile / -DSHHome
```

Removes only the `approval-popup` insert block (other registrations and your
content stay untouched) and deletes the package directory. Restart `dsh web`.

## Configuration

All popup appearance/behavior options are configurable through the plugin row
in `cordis.patch.yml`:

```yaml
- insert:
    - id: approval-popup
      name: '@featboy/dsh-approval-popup'
      config:
        width: 380            # dialog width (DIP)
        height: 230           # dialog height
        edge: 16              # distance from screen edge
        gap: 12               # stacking gap
        maxSlots: 8           # max simultaneous popups
        enterMs: 500          # slide-in duration
        exitMs: 350           # slide-out duration
        pulseMs: 400          # single pulse duration
        pulseDurationMs: 3200 # total attention-pulse duration
        pollMs: 1000          # Web-UI sync-dismiss poll interval
        resubscribeMs: 5000   # mux resubscribe delay after stream loss
        accent: '#F5C518'           # accent color (border/approve/shadow glow)
        background: '#141619'       # card background
        rejectBackground: '#262A33' # reject button background
        reasonBackground: '#1D2027' # reason box background
        reasonBorder: '#2C3039'     # reason box border
```

Invalid values (non-positive numbers, malformed `#RRGGBB`) fall back to the
defaults; unknown keys are ignored.

**Debug logging** (off by default): set `DSH_APPROVAL_POPUP_DEBUG=1` (or
`true`/`yes`/`on`) in the environment of the `dsh web` process; diagnostics go
to `%TEMP%\dsh-approval-popup.log`.

## How it works

```
approval/request (any session)
  → api-proxy broadcasts approval/requested on the mux frame stream
  → this plugin (subscribed via ctx.apiProxy.events.mux) spawns popup.ps1
    with the request facts + options
  → popup.ps1 (WPF) slides in at the bottom-right; every second it polls
    GET /api/approval-popup/status?approvalId=…
  → Approve/Reject posts { rpcId, sessionId, approvalId, outcome } to
    POST /api/approval-popup/respond, which forwards to ctx.apiProxy.respond
    (the exact path the browser approval UI uses) → tool call resolves,
    conversation UI syncs
  → if the request was already settled in the Web UI, the poll notices
    (pending=false) and the dialog slides out by itself
```

The plugin is host-only: it needs no browser bundle and no frontend rebuild.
Endpoints are loopback-only (Host-header fence), read/decide only — no file
writes, no network calls outside localhost.

## Troubleshooting

- **No dialog appears** — enable `DSH_APPROVAL_POPUP_DEBUG=1` and check
  `%TEMP%\dsh-approval-popup.log`: `spawned` without a matching outcome means
  the dialog process was blocked by the OS (locked screen / non-interactive
  session); no `spawned` line means the mux subscription is not running (check
  the `dsh web` console for `[approval-popup]` warnings).
- **Dialog closes instantly** — the request was already settled elsewhere
  (by design); verify in the session UI.
- **Chinese text garbled** — make sure `popup.ps1` kept its UTF-8 **BOM**
  (the install script copies it byte-for-byte; editing it with some tools may
  strip the BOM — re-add it or re-run install.ps1).

## Development

Zero runtime dependencies. Test suite (no npm install needed):

```powershell
node test/unit.test.mjs            # pure logic
node test/e2e-endpoints.test.mjs   # endpoints with mock ctx
pwsh test/popup-syntax.test.ps1    # PS syntax + BOM + XAML (Windows)
pwsh test/install.test.ps1         # install/uninstall against a scratch DSH home
```

CI (GitHub Actions) runs all of them on ubuntu-latest and windows-latest.

## Compatibility

- DSH: tested with `0.1.0-rc.6`. The DSH API is still moving; check this
  README/CHANGELOG for the supported version.
- Peer dependency: `@deepseek-ai/dsh-host-apiproxy` (provided by the DSH host —
  the runtime itself has **zero** external imports).

## License

[MIT](LICENSE) © 2026 FeatBoy
