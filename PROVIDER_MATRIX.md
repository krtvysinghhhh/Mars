# Provider matrix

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

## Authorization boundaries · 27 December 2026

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

Development evidence on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)

## Stream usage

The native helper emits optional provider-reported input, output, total and cache counts on a separate pipe after successful completion. OpenAI chat requests ask for usage. Compatible endpoints keep their existing payloads. The parser takes the latest cumulative values, ignores non-integers and leaves missing fields unavailable. Counts from different providers can have different cache and reasoning semantics. These figures have no billing guarantee. Claude and Gemini parsing has synthetic coverage. A loopback test verifies that usage stays out of answer text and the encrypted transcript. Live token reconciliation, prices and automatic fallback remain disabled or unverified.

## Explicit loopback ports

Workspace Settings can query a running OpenAI-compatible server on a decimal port from 1 through 65535. Load models invokes discovery at 127.0.0.1 and sends no credential or conversation. The recent selection preserves port and model tags. Selecting a server does not start or stop its process. A local server could forward requests elsewhere. Only use servers you control. A listed model can still be loading. On HTTP 503 check the server and inspect the saved draft before resending.

Verified the Rust path with a local llama.cpp CPU server on Linux. The user's Mac endpoints and paid providers remain unverified in this run.

Both native Settings surfaces offer an explicit saved-key catalog check. The request can reveal client metadata to the selected provider. It sends no prompt or transcript. Users must approve cloud chat separately. No saved key was read or tested against a live cloud API in this Linux session.
