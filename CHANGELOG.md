# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- Avoid a PowerShell 7 automatic-variable name collision in the syntax test.
- Refresh installed package files on repeated installs while preserving the
  existing plugin registration.
- Make the endpoint E2E test assert the intentional non-Windows inert path
  before running Windows-only route checks.

## [0.1.0] - 2026-08-14

Initial open-source release. Extracted from an internal DSH deployment and
renamed to `@featboy/dsh-approval-popup`.

### Added

- **Host-only plugin** for the DeepSeek Harness Web surface (`dsh web`):
  every session's approval request pops a native Windows dialog.
- **Notification-style WPF dialog** (bottom-right, `ShowActivated=false`):
  no keyboard-focus stealing.
- **Visual design**: rounded near-black card with amber border, rounded
  buttons, drop shadow, rounded reason box.
- **Slide animations**: slide-in (500 ms ease-out), slide-out (350 ms ease-in).
- **Attention pulse** (~3.2 s): border color + shadow glow + full-card mask,
  all clipped to the rounded card shape.
- **Stacking** for concurrent requests (cross-process slot file with file lock,
  dead-entry pruning).
- **Web UI sync dismissal**: 1 s polling of a status endpoint; the dialog
  slides out when the request is settled elsewhere.
- **Settled-elsewhere safety**: submitting after the request was already
  handled dismisses silently instead of showing a connectivity error.
- **Fully configurable** via plugin config (geometry, colors, timings, polling,
  stacking depth) with validation and default fallback.
- **Platform guard**: inert (warning-only) on non-Windows platforms.
- **Debug logging** behind `DSH_APPROVAL_POPUP_DEBUG` env var (off by default).
- **install.ps1 / uninstall.ps1**: copy package + smart `cordis.patch.yml`
  merge (idempotent, legacy-registration replacement, `-WhatIf` support,
  CRLF-safe).
- **Zero runtime dependencies**: local `RpcId` brand helper; the only declared
  peer is `@deepseek-ai/dsh-host-apiproxy` (host-provided).
- **Test suite** (`test/`): unit, endpoint E2E with mock ctx, PowerShell
  syntax/BOM/XAML checks, install/uninstall scenarios — no npm install needed.
- **GitHub Actions CI** on ubuntu-latest and windows-latest.

### Notes

- DSH compatibility: tested against `0.1.0-rc.6`.
- The runtime dialog stack requires Windows (WPF over PowerShell).
