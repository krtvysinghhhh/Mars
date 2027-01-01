# Mars Cloud Provider Setup Guide

## Standard API Key Providers

1. Open **Settings → Provider** (or **Models → Connect…**).
2. Use the search bar or category filter (`Major`, `Cloud`, `Enterprise`, `Gateways`, `Regional`, `OAuth`).
3. Select the provider and account slot (`Primary`, `Work`, or `Other`).
4. Paste your API key and choose **Test and save…** (verifies against `/models` before saving to macOS Keychain) or **Save offline…**.

## Enterprise Platforms

- **Amazon Bedrock**: Select `Amazon Bedrock`, enter your AWS region (e.g., `us-east-1`), click **Apply**, and enter AWS credentials as `access_key:secret_key[:session_token]` or JSON `{"access_key_id":..., "secret_access_key":..., "session_token":..., "region":...}`.
- **Amazon Bedrock Mantle**: Select `Amazon Bedrock Mantle`, enter your region (e.g., `us-west-2`), click **Apply**, and enter your Mantle Bearer key.
- **Google Vertex AI / Vertex Anthropic**: Select `Google Vertex AI` (or `Google Vertex (Anthropic)`), enter `Project` and `Region` (e.g., `us-central1`), click **Apply**, and paste an OAuth2/ADC Bearer token (`gcloud auth print-access-token`).
- **Azure OpenAI / Azure AI Foundry**: Enter your Azure resource name and deployment name, click **Apply**, and enter your `api-key` or Microsoft Entra Bearer token.
- **Cloudflare Workers AI / AI Gateway**: Enter your Cloudflare Account ID (and Gateway name for AI Gateway), click **Apply**, and enter your Cloudflare API token.
- **Databricks**: Enter your workspace host (e.g., `dbc-123.cloud.databricks.com`), click **Apply**, and enter your Databricks PAT/OAuth token.
- **GitHub Copilot Enterprise**: Enter your enterprise domain (e.g., `octo.ghe.com`), click **Apply**, and authenticate via Device Code / token.

## OAuth & Subscription Integrations

Supported OAuth descriptors (`mars-core` / `oauth_providers()`):
- **OpenRouter**: Native PKCE loopback sign-in (`https://openrouter.ai/auth`).
- **ChatGPT / Codex**: PKCE / `codex app-server` CLI harness.
- **GitHub Copilot / Enterprise**: GitHub Device Code flow (`https://github.com/login/device/code`).
- **Nous Portal / MiniMax OAuth / Qwen OAuth / xAI OAuth**: Official Device Code / User Code flows.
- **Claude Code / OpenCode / Gemini CLI / Copilot ACP**: Detected automatically when installed on `PATH` and launched via `src/harness.rs` with workspace permission modes.

## Custom & Remote Local Endpoints

- **Local / Remote Servers**: `llama.cpp` (`8080`), `Ollama` (`11434`), `LM Studio` (`1234`), `vLLM` (`8000`), `SGLang` (`30000`), or custom `local:<port>`.
- **Custom Cloud Gateways**: Expand **Custom cloud gateway**, select the protocol (`OpenAI Chat /v1`, `OpenAI Responses /v1`, `Anthropic Messages /v1`, or `Google Gemini /v1beta`), and enter a public `https://` base URL.

## Mars Cloud Provider Architecture

### Overview

Mars implements a unified, native Rust provider engine (`src/provider.rs` and `src/provider/*`) paired with a native SwiftUI/AppKit frontend (`macos/features/providers.swift`, `providereditor.swift`, `runner.swift`, `workspace.swift`).

### Core Rust Modules

- `src/provider/types.rs`: Typed domain abstractions (`ProviderId`, `ProviderCategory`, `AuthenticationMethod`, `CredentialReference`, `ProviderAccount`, `ProviderCapabilities`, `ProviderDescriptor`, `ModelCapabilities`, `ModelDescriptor`, `ModelCatalog`, `InferenceRequest`, `InferenceEvent`, `UsageReport`, `ProviderError`, `ProviderHealth`, `CancellationHandle`).
- `src/provider.rs`: Central `PROVIDERS` registry (76 canonical provider routes + parameterized enterprise/custom routes), `Endpoint::named` routing, `authenticate` credential header binding, streaming transport (`open_stream`, `send`, `send_agent`), reasoning dialect translation, and `provider_manifest()`.
- `src/provider/enterprise.rs`: Pure-Rust AWS SigV4 signer (`sign_aws_sigv4`, `hmac_sha256`, `AwsCredentials::from_default_chain`), Amazon Bedrock Converse/ConverseStream binary EventStream decoder (`parse_bedrock_eventstream`), and parameterized endpoint builders (`enterprise_url`) for Bedrock, Bedrock Mantle, Google Vertex AI, Vertex Anthropic, Azure OpenAI, Azure AI Foundry, Cloudflare Workers AI, Cloudflare AI Gateway, Databricks, and GitHub Copilot Enterprise.
- `src/provider/catalog.rs`: Bounded, cursor-paginated model discovery (`OPENROUTER_MODELS`, `COHERE_MODELS`, `OPENCODE_MODELS`, Gemini `pageSize=100`, OpenAI/Anthropic `after`/`after_id`), retry policy, and size caps.
- `src/provider/registry.rs`: Bundled model capability specs, `models.dev` ETag-synced metadata, and per-provider sampler sanitization (`SamplerProfile`).
- `src/provider/oauth.rs`: File-locked (`flock`) OAuth refresh coordination and official OAuth/identity descriptors (`openrouter`, `openai-codex`, `github-copilot`, `github-copilot-enterprise`, `nous`, `minimax-oauth`, `qwen-oauth`, `xai-oauth`, `google-vertex`, `amazon-bedrock`, `azure-openai`).
- `src/provider/responses.rs` & `src/provider/complete.rs`: OpenAI Responses API and Chat Completions SSE streaming parsers.
- `src/harness.rs`: External coding-agent runtime detection (`claude`, `codex`, `opencode`, `gemini`, `copilot`) with version probing, structured launch plans, and uniform event normalization.

### Swift–Rust Bridge

`scripts/mac.sh` generates `Providers.json` from `mars-core providers` and embeds it in `Mars.app/Contents/Resources/Providers.json`. `ModelRoute` decodes this manifest at launch, keeping endpoint URLs and protocol routing in Rust while exposing category filtering, search, enterprise parameter configuration, and Keychain-backed account slots (`Primary`, `Work`, `Other`) in `ProviderEditor`.

## Mars Cloud Provider Security

### Credential & Keychain Isolation

- All provider secrets are stored in the macOS Keychain under service `dev.mars.provider` (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), indexed by `ProviderAccount.address` (`<provider>` for Primary, `account.v1|<Slot>|<provider>` for Work/Other).
- Secrets are never logged, passed in command-line arguments, or written to plaintext files.
- `Credentials.quiet` sets `LAContext.interactionNotAllowed = true` to avoid unexpected Keychain prompts; in-process caching (`Credentials.cache`) minimizes Keychain reads.
- `Endpoint::authenticate` marks authorization headers as `sensitive` and binds credentials strictly to the selected destination.

### Network, SSRF & Transport Protections

- Remote providers require `https://` (`crate::routing::public_url` rejects loopback, link-local, RFC1918 private networks, `.local`/`.internal` hostnames, embedded credentials, fragments, and query strings).
- Local inference is restricted to `127.0.0.1:<port>`.
- Catalog pagination (`src/provider/catalog.rs`) ignores server-supplied `next` URLs and constructs follow-up requests strictly from the validated base URL plus bounded cursor query parameters (max 16 pages, max 1024 models, max 2 MiB per page).
- Cross-provider silent failover is forbidden; `failover.rs` only allows explicit same-provider fallback models before any response bytes are emitted.
- OAuth refresh operations are serialized with cross-process `flock` (`src/provider/oauth.rs`) to prevent refresh-token races.
- External coding-agent harnesses (`src/harness.rs`) run with explicit workspace paths and permission modes (`default`, `plan`, `auto-edits`, `full-access`) without bypassing Mars project isolation.

## Provider matrix

| Names | Implementation | Evidence |
|---|---|---|
| local, local:PORT, llama.cpp, ollama, lmstudio | Loopback chat completions on 8080, explicit port, 8080, 11434 and 1234 | VERIFIED for synthetic loopback streaming on explicit ports. PARTIAL for real servers |
| openai, xai, groq, mistral, deepseek, openrouter, together, fireworks, huggingface | Bearer-authenticated chat completions | IMPLEMENTED BUT UNVERIFIED live |
| anthropic, gemini | Messages and generate-content text adapters | PARTIAL. Parser fixtures only |
| Custom HTTPS | Explicit Endpoint::custom library method | PARTIAL. Validation tests only |
| cohere, sambanova | Bearer chat; Cohere uses its separate filtered model API | Offline parsing and routing only |
| opencode | Console chat-completions models only | Public catalog returned 28 eligible IDs; authentication and inference unverified |
| openai-responses, nvidia, cerebras, perplexity, perplexity-orchestrator | Responses or compatible chat adapters | Live access unverified |
| Azure OpenAI, Vertex AI, AWS Bedrock, Cloudflare Workers AI, Replicate, AI21 | No dedicated adapter | Not offered as built-in connections |

### Authorization boundaries · 27 December 2026

`mars-core providers` generates the signed app's provider manifest. A list result is not proof of inference. A filled key denotes a successful stream for the selected route, slot and model during this session. The following are documentation findings, **not** live account acceptance. Methods not listed were not established as usable by Mars.

- [Gemini keys](https://ai.google.dev/gemini-api/docs/api-key) use `x-goog-api-key`; use a currently valid AI Studio key. [Google OAuth](https://ai.google.dev/gemini-api/docs/oauth) needs a registered client. [Vertex](https://cloud.google.com/vertex-ai/generative-ai/docs/start/api-keys) supports Cloud keys or ADC, including service identities; project/location and IAM configuration are not implemented.
- [OpenAI developer API](https://developers.openai.com/api/reference/overview) uses API keys. [ChatGPT plan usage](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) documents a separate dynamic agent registration, PKCE, nonce, ID-token validation and issued scopes for eligible apps. Not implemented; neither an identity token nor a Codex credential is accepted as a Mars developer key.
- [Anthropic developer API](https://docs.anthropic.com/en/api/getting-started) supports API keys. [Claude Agent SDK](https://platform.claude.com/docs/en/agent-sdk/overview) restrictions apply to consumer account access. [xAI](https://docs.x.ai/docs/overview) and [OpenCode Console](https://opencode.ai/docs/zen/) expose developer keys. No consumer login is inferred from those APIs.
- [OpenRouter PKCE](https://openrouter.ai/docs/guides/overview/auth/oauth): browser → random localhost port and state path → S256 exchange → provider key check → catalog → Keychain. Returns a user-controlled key, **not** an access/refresh pair; no delegated scopes or refresh grant to renew. Remove locally in account management, revoke remotely in OpenRouter settings. Expired/rejected keys require reconnection. Browser completion is unverified.
- [GitHub Models](https://docs.github.com/en/github-models) is retired. [GitHub OAuth and device flow](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps) do not by themselves grant inference. [Copilot SDK](https://docs.github.com/en/copilot/how-tos/copilot-sdk/auth/authenticate) supports selected GitHub tokens and CLI-mediated sign-in; SDK, app registration and entitlement checks are not integrated.
- [Hugging Face OAuth](https://huggingface.co/docs/hub/oauth) supports public clients, device flow and `inference-api`; no registered Mars client. Use an inference-enabled user token. [Azure](https://learn.microsoft.com/en-us/azure/ai-foundry/openai/reference) supports deployment keys and Entra tokens. [Bedrock](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys.html) supports Bedrock API keys and AWS IAM credentials; neither cloud credential chain is wired.
- [Cohere compatibility](https://docs.cohere.com/docs/compatibility-api), [catalog](https://docs.cohere.com/reference/list-models) and [SambaNova OpenAPI](https://github.com/sambanova/sambanova-inference-api-spec) specify Bearer auth. [Cloudflare](https://developers.cloudflare.com/workers-ai/configuration/open-ai-compatibility/) additionally needs an account-specific URL. [Replicate](https://replicate.com/docs/reference/http) uses a predictions API; [AI21](https://docs.ai21.com/reference/jamba-1-6-api-ref) documents Bearer chat, but automatic catalog discovery was not established.

Run cargo test --test transport and python3 tests/cli.py after cargo build --locked. No paid requests were made. Capability validation, pagination, native tool execution, usage reconciliation, prices, rate-limit retries and cross-provider fallback remain unverified or absent. Chat, Claude, Gemini and Responses now carry bounded inline image parts only when the selected model explicitly advertises image input; payload fixtures cover those formats, but live visual inference and image-aware token accounting are unverified or absent. Unsupported events may yield no text. Chat sends only the current prompt unless the user explicitly opts in to bounded history for one request. Temporary mode bypasses the database.

Use `mars-core models PROVIDER` or the composer key for account discovery. The client uses the selected adapter's credentials, never forwards keys to loopback and rejects redirects. Discovery is bounded to 2 MiB per page, 4 MiB total, 16 pages and 1,024 distinct IDs. Gemini results require generateContent. Other adapters return IDs without assuming chat support. Loopback tests cover redaction, malformed responses, limits and key isolation. Claude and Gemini have offline format fixtures only.

`mars-core models openrouter public` and `mars-core models opencode public` contact public catalogs without a credential, prompt or project data. Neither checks an account, saves a key or grants model capabilities. OpenRouter authenticated discovery verifies the selected key separately. The optional `target/release/runner-check --public-openrouter` probe contacts the live catalog and is excluded from default tests.

Development evidence on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](testing.md) · [Open gates](../reports/qualification.md)

### Stream usage

The native helper emits optional provider-reported input, output, total and cache counts on a separate pipe after successful completion. OpenAI chat requests ask for usage. Compatible endpoints keep their existing payloads. The parser takes the latest cumulative values, ignores non-integers and leaves missing fields unavailable. Counts from different providers can have different cache and reasoning semantics. These figures have no billing guarantee. Claude and Gemini parsing has synthetic coverage. A loopback test verifies that usage stays out of answer text and the encrypted transcript. Live token reconciliation, prices and automatic fallback remain disabled or unverified.

### Explicit loopback ports

Workspace Settings can query a running OpenAI-compatible server on a decimal port from 1 through 65535. Load models invokes discovery at 127.0.0.1 and sends no credential or conversation. The recent selection preserves port and model tags. Selecting a server does not start or stop its process. A local server could forward requests elsewhere. Only use servers you control. A listed model can still be loading. On HTTP 503 check the server and inspect the saved draft before resending.

Verified the Rust path with a local llama.cpp CPU server on Linux. The user's Mac endpoints and paid providers remain unverified in this run.

Both native Settings surfaces offer an explicit saved-key catalog check. The request can reveal client metadata to the selected provider. It sends no prompt or transcript. Users must approve cloud chat separately. No saved key was read or tested against a live cloud API in this Linux session.

### 27 December • Opt-in live verification

The normal suite never reads a user key or runs a paid probe. Build in a trusted checkout, set a provider-side spending cap and obtain permission for a specific account, model and request count first. From the repository root run:

```sh
cargo build --release --locked --bin mars-core --example verify_provider
target/release/mars-core providers > target/release/Providers.json
scripts/liveprovider.swift ROUTE Primary MODEL catalog --approved-provider-cap
```

Replace ROUTE and MODEL with exact IDs, and Primary with Work or Other for a different Keychain slot. The executable refuses arbitrary gateway URLs, empty keys, unknown modes and missing approval. The Swift driver performs one noninteractive Keychain read, passes that account alone by private pipe with an empty worker environment and never prints the credential. If Keychain denies access, stop. Do not loosen an ACL. A separate development binary may be denied even when the application is allowed.

- `catalog` sends no prompt. OpenCode uses public discovery. OpenRouter checks the current key before listing. A returned catalog may be public and never proves inference entitlement.
- `two-requests` requires the selected ID in the catalog. It sends a fixed synthetic standard text request, verifies the answer, then checks a streaming follow-up with that exchange. No local files, saved chats or model tools are used.
- `three-requests` additionally interrupts a synthetic stream after the first visible delta. Cancellation evidence is local. It cannot undo work at the provider. All generation requests ask for a maximum of 64 output tokens each. A provider may bill for input, reasoning, search or cancelled work. The switch acknowledges an external spending cap and cannot impose a monetary ceiling itself. Results reveal counts, stage, route and timing only. A model deviating from the requested word fails the semantic check even if the transport worked.

The nonstreaming `Endpoint::complete` uses the same scoped client, authenticated route, context planner and attachment rules as streaming. Discovery alone retries transient connection faults and 502–504 twice total across all pages with a shared 30-second deadline. HTTP 429 needs a numeric Retry-After of at most five seconds. Known quota errors and other rejections stop. Inference and agent POSTs have no automatic replay, including transport retries.

Contract references: [OpenAI Chat output limit](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create), [Responses](https://platform.openai.com/docs/api-reference/responses/create), [Claude models](https://platform.claude.com/docs/en/api/models/list), [Gemini models](https://ai.google.dev/api/models), [Perplexity Orchestrator](https://docs.perplexity.ai/api-reference/gateway-chat-completions-post.md). These support contract checks only. All 19 route-specific live gates remain unverified.

## Mars Cloud Provider Acceptance Report

- **Date**: 2026-12-30
- **Hardware**: Apple MacBook Air M2 (arm64, 8 GB unified memory)
- **Pinned Upstream Revisions**:
  - `NousResearch/hermes-agent`: `182df40b66c30f31c6201be9eb6432d681e35ce2`
  - `anomalyco/opencode`: `33ecddcd3e16f4cea33eae5ad643f579475a2bb9`
  - `pingdotgg/t3code`: `3605c54aba26f121dfc5863b352675b1770b4d24`
  - `models.dev/api.json`: fetched 2026-12-30 (330 providers)

### Historical results

The old generator embedded both catalog timings as constants. Its timestamps cannot establish when a probe ran. Verify independently before citing these results.

- **Total unique canonical entries inventoried**: 82 (in `reports/cloud-provider-inventory.csv`)
- **Total cloud/OAuth provider routes in `mars-core` manifest**: 76
- **Automated Verification**: `sh scripts/verify.sh` passed (121+ Rust lib tests, integration suites including `tests/provider_ecosystem.rs`, `cargo fmt --check`, strict `clippy`, and all Python/native suites).
- **Physical Footprint**: `long_history` (1,000 messages) peak client footprint measured at `82.142 MiB` (target `< 95.367 MiB` / 100 MB).
- **Live Verification**:
  - `openrouter` public catalog: PASS (`448.9 ms`)
  - `opencode` public catalog: PASS (`1126.0 ms`)
  - Remaining credentialed providers: awaiting owner-authorized API keys / OAuth sessions in the live app.
