<img src="Resources/icon-512.png" alt="" width="112" align="right">

# Claude Bridge

[![CI](https://github.com/first-it-consulting/claude-bridge/actions/workflows/ci.yml/badge.svg)](https://github.com/first-it-consulting/claude-bridge/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/first-it-consulting/claude-bridge?sort=semver)](https://github.com/first-it-consulting/claude-bridge/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Universal](https://img.shields.io/badge/Universal-arm64%20%7C%20x86__64-black?logo=apple)

A macOS menu bar app that lets **Claude Desktop** talk to local and remote LLMs —
Ollama, LM Studio, llama.cpp, vLLM, OpenRouter, Groq, LiteLLM, or anything else
that speaks the OpenAI or Anthropic API. Switch providers from the status bar.

Ollama ships a one-provider version of this. Claude Bridge is the generic one:
any number of providers, any model, one click to switch — including switching
back to Anthropic's own models when the task calls for them.

## How it works

Claude Desktop has a built-in **third-party inference** mode. Point it at a
gateway that implements the Anthropic Messages API and it will use that instead
of Anthropic's servers. Claude Bridge is that gateway, running on loopback:

```
Claude Desktop  ──Anthropic Messages API──▶  Claude Bridge (127.0.0.1:8788)
                                                     │
                            ┌────────────────────────┼────────────────────────┐
                            ▼                        ▼                        ▼
                   Ollama / LM Studio        OpenRouter / Groq        LiteLLM / Portkey
                   (OpenAI, translated)      (OpenAI, translated)     (Anthropic, passed through)
```

Two things make this work that are not obvious:

**Anthropic ↔ OpenAI translation.** Claude Desktop speaks `POST /v1/messages`
with content blocks, `tool_use`/`tool_result` pairs, and a specific SSE event
sequence. OpenAI backends speak `POST /chat/completions` with `tool_calls` and a
different stream shape. Claude Bridge translates both directions, including
streaming, parallel tool calls, and images.

**Getting non-Claude models into the picker.** Claude Desktop filters the model
list twice, and the two filters disagree. Discovery keeps a model whose id looks
Anthropic-ish *or* that carries an `anthropic_family_tier` field. The picker then
re-filters that list on the **id alone** — tier field ignored — against a vendor
denylist covering `qwen`, `llama`, `gemma`, `gpt`, `mistral` and around forty
more. So a local model passes discovery and disappears before it is selectable:

```
[custom-3p] Model discovery: 4 found in 146ms; picker = 0 (empty)
```

That second filter accepts one form unconditionally: an id matching
`^(sonnet|opus|haiku|fable|mythos)(-[\d.]+)?$`. Claude Bridge therefore
advertises models under their **tier name** — `sonnet`, `haiku`, `opus`, then
`sonnet-2`, `sonnet-3` for further models in a tier — and puts the real model
name in `display_name`, which is what the picker actually labels each entry
with. You see `qwen3-coder-next:latest (sonnet)`; Claude Desktop sees `sonnet`;
the bridge maps it back on the way to your backend.

The tier is part of that label. Claude Desktop does append one of its own —
`(sonnet)`, `(opus)` — but only to tell apart entries that share a display name,
so a family whose model is the only one of its name would show no tier at all.
Naming it here makes every entry distinct and every entry labelled.

A side effect worth having: because the id is derived from the tier rather than
the model, one backend model can back Haiku, Sonnet and Opus at the same time.
On a machine with only enough VRAM for one loaded model, point all three tiers
at it and every kind of work routes somewhere.

The tier is not just cosmetic: Claude Desktop routes sub-agent work to Haiku and
main-conversation work to whatever you selected, so mapping a small fast model to
Haiku and a large one to Opus gets you sensible routing for free.

## Requirements

- macOS 14 (Sonoma) or later, Apple Silicon or Intel
- Claude Desktop with third-party inference available
- Swift 6 toolchain to build (Xcode 16+)

## Install

Download the latest `.dmg` from [Releases](https://github.com/first-it-consulting/claude-bridge/releases/latest),
open it, and drag **Claude Bridge** to Applications.

Releases are not notarised, so macOS refuses them on first launch. Open the app,
let it be blocked, then allow it in **System Settings ▸ Privacy & Security** —
scroll to the message naming Claude Bridge and press **Open Anyway**.

Or clear the quarantine flag and skip the round trip:

```sh
xattr -d com.apple.quarantine "/Applications/Claude Bridge.app"
```

On macOS 14 you can also right-click the app and choose **Open**. That shortcut
was removed in macOS 15, so on anything newer use one of the two above.

Verify the download if you like — each release publishes a checksum next to the
DMG:

```sh
shasum -a 256 -c ClaudeBridge-<version>.dmg.sha256
```

### From source

```sh
git clone https://github.com/first-it-consulting/claude-bridge.git
cd claude-bridge
make app
open dist/"Claude Bridge.app"
```

Needs a Swift 6 toolchain (Xcode 16 or later).

## Setup

1. **Enable third-party inference in Claude Desktop**, once:
   Help ▸ Troubleshooting ▸ Enable Developer Mode, then
   Developer ▸ Configure Third-Party Inference. This creates the config folder
   Claude Bridge writes to.
2. **Add a profile** in Claude Bridge ▸ Settings. Pick a preset (Ollama, LM
   Studio, …), then press **Discover** to ask the backend what it serves.
3. **Choose a model per family.** The Models list has one row each for Haiku,
   Sonnet and Opus, strongest first; pick a model from the dropdown on each.
   The family name is what gets the model into Claude Desktop at all, and it is
   what decides the work it gets — sub-agents go to Haiku, the main conversation
   to whichever family you select there.
4. **Pick your profile** under **Claude Desktop Uses** in the menu bar. That
   points Claude Desktop at the bridge, selects the backend, and restarts Claude
   Desktop so it picks the change up.

## Switching

The menu bar lists everywhere Claude Desktop can send inference, and choosing one
is a single click:

```
Claude Desktop Uses
    Anthropic's Models (claude.ai)
    Ollama (local) (localhost:11434)
  ✓ oMLX (localhost:4000)
    ─────────────────────
    Restart Claude Desktop
```

Your profiles are destinations in their own right — whether the bridge entry is
currently applied is plumbing you should not have to think about. **Anthropic's
Models** takes Claude Desktop off third-party inference entirely, so you can use
the real Claude for one task and a local model for the next.

Claude Desktop reads its inference settings and model list only at launch, so
every switch restarts it. It asks first, with the usual *Don't ask again* — tick
that and switching really is one click.

Note that the two modes are separate installs as far as Claude Desktop is
concerned: third-party mode keeps its own settings directory, login and chat
history, so your conversations do not follow you across a switch. That is Claude
Desktop's design, not something the bridge can change.

## Backends

| Preset | Format | Notes |
| --- | --- | --- |
| Ollama | OpenAI | `http://localhost:11434/v1` |
| LM Studio | OpenAI | `http://localhost:1234/v1` |
| llama.cpp server | OpenAI | `http://localhost:8080/v1` |
| vLLM | OpenAI | `http://localhost:8000/v1` |
| LiteLLM | either | OpenAI routes, or Anthropic passthrough on `/v1/messages` |
| OpenRouter, Groq, Together | OpenAI | remote, needs an API key |
| Anthropic API | Anthropic | passthrough |

Anything else that speaks either protocol works via the **Custom** preset.

**Prefer an Anthropic-compatible backend when you have the choice.** Those are
passed through untouched, which preserves `cache_control` prompt-caching
breakpoints and thinking blocks. The OpenAI path has to strip `cache_control`,
because OpenAI backends reject unknown content-block fields — so long
conversations reprocess more of their context.

## What is and isn't translated

Handled on the OpenAI path:

- System prompts, multi-turn history, images
- Tools, including parallel tool calls and streamed argument fragments
- Streaming, mapped onto Anthropic's block-structured SSE events
- Token usage, including OpenAI's cached-token accounting
- `reasoning_content` from reasoning models — discarded by default, or shown as
  text

Not translated, by design:

- **Thinking blocks.** Anthropic signs them and replays them on the next turn.
  No other backend can produce a valid signature, so reasoning is either dropped
  or surfaced as ordinary text rather than forged.
- **`cache_control`.** Stripped for OpenAI backends; passed through for
  Anthropic ones.
- **Anthropic server-side tools** (web search, computer use). They have no
  `input_schema` and no OpenAI equivalent, so they are skipped rather than sent
  as functions the backend cannot honour.

## Headless

The same server runs without the UI:

```sh
swift build -c release
.build/release/claude-bridged --port 8788 --verbose
```

It reads the profiles the app writes, so configure once in the UI and run it
anywhere.

## Security

- The server binds to `127.0.0.1` only.
- Every request needs a gateway token, generated on first launch. Loopback is
  reachable by any process on the machine, so the token keeps other local
  software from using the bridge as an open relay to your paid providers.
- Backend API keys live in the login keychain, never in the settings file — so a
  profile file is safe to share.
- Request and response bodies are recorded only while **Capture bodies** is on,
  and only in memory.

## Files it touches

| Path | What |
| --- | --- |
| `~/Library/Application Support/ClaudeBridge/settings.json` | profiles, port, token |
| `~/Library/Application Support/Claude-3p/configLibrary/` | Claude Desktop's config; the bridge writes one entry named "Claude Bridge", and only ever changes which entry is applied — it never edits or deletes entries it did not create |
| login keychain, service `com.claudebridge.backend-key` | backend API keys |

If your Mac has an MDM configuration profile for Claude Desktop
(`/Library/Managed Preferences/<user>/com.anthropic.claudefordesktop.plist`), it
overrides anything written locally and the bridge will not be used. Claude Bridge
detects this and says so rather than failing quietly.

## Development

```sh
make build      # compile
make test       # unit tests
make app        # build dist/Claude Bridge.app
make run        # rebuild and relaunch
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the commit convention, how to debug
against a running Claude Desktop, and the release process. [CLAUDE.md](CLAUDE.md)
is the architecture orientation, including a list of constraints that each cost
a real debugging session.

Live tests against a real backend are opt-in:

```sh
CLAUDE_BRIDGE_LIVE_BACKEND=http://localhost:11434/v1 \
CLAUDE_BRIDGE_LIVE_MODEL=qwen3-coder-next:latest \
swift test
```

### Layout

| Path | What |
| --- | --- |
| `Sources/BridgeCore/Model` | profiles, backends, model mappings |
| `Sources/BridgeCore/Config` | settings storage, presets, Claude Desktop config |
| `Sources/BridgeCore/Server` | NIO HTTP server and the router |
| `Sources/BridgeCore/Upstream` | protocol translation, SSE, discovery, health |
| `Sources/ClaudeBridgeApp` | SwiftUI menu bar app |
| `Sources/claude-bridged` | headless server |

## Troubleshooting

**The model picker is empty**, or Claude Desktop says your organization's model
list hasn't loaded. Claude Desktop only reads the model list at launch, so
restart it first. If it is still empty, check
`~/Library/Logs/Claude-3p/main.log` for the discovery line: `picker = 0 (empty)`
after a non-zero "found" count means the ids were rejected by the picker filter,
and `found` of zero means the bridge was unreachable or has no enabled models.

**Requests fail with 401.** The gateway token in Claude Desktop's config is
stale. Pick your profile again under **Claude Desktop Uses**, which rewrites the
entry and restarts Claude Desktop.

**Claude Desktop has no Developer menu.** It is gated on `allowDevTools` in
`developer_settings.json`, and third-party mode keeps its own settings directory
— so enabling Developer Mode in the regular Claude does not enable it in
third-party mode. Create
`~/Library/Application Support/Claude-3p/developer_settings.json` containing
`{"allowDevTools": true}` and relaunch. You only need that menu to rename or
delete configuration entries; switching is all in the bridge's own menu.

**A backend rejects requests.** Turn on **Capture bodies** in the Request Log,
reproduce, and read the exact request that went upstream.

**Long generations time out.** Claude Desktop gives up after about five minutes
of silence on a stream. Backends that send SSE keep-alive pings avoid this;
Claude Desktop's `inferenceStreamIdleTimeoutSec` raises the limit further, but
only when pings are actually arriving.

## Contributing

Issues and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
Security reports go through [private advisories](SECURITY.md), not public issues.

## License

MIT — see [LICENSE](LICENSE).
