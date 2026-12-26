# Provider matrix

| Names | Implementation | Evidence |
|---|---|---|
| local, local:PORT, llama.cpp, ollama, lmstudio | Loopback chat completions on 8080, explicit port, 8080, 11434 and 1234 | VERIFIED for synthetic loopback streaming on explicit ports. PARTIAL for real servers |
| openai, xai, groq, mistral, deepseek, openrouter, together, fireworks, huggingface | Bearer-authenticated chat completions | IMPLEMENTED BUT UNVERIFIED live |
| anthropic, gemini | Messages and generate-content text adapters | PARTIAL. Parser fixtures only |
| Custom HTTPS | Explicit Endpoint::custom library method | PARTIAL. Validation tests only |
| Cohere, Azure AI, AWS Bedrock | No adapter | NOT STARTED |

Run cargo test --test transport and python3 tests/cli.py after cargo build --locked. No paid requests were made. Capability validation, pagination, native tool execution, usage reconciliation, prices, rate-limit retries and cross-provider fallback remain unverified or absent. Chat, Claude, Gemini and Responses now carry bounded inline image parts only when the selected model explicitly advertises image input; payload fixtures cover those formats, but live visual inference and image-aware token accounting are unverified or absent. Unsupported events may yield no text. Chat sends only the current prompt unless the user explicitly opts in to bounded history for one request. Temporary mode bypasses the database.

Use `mars-core models PROVIDER` or Fetch models for account discovery. The client uses the selected adapter's credentials, never forwards keys to loopback and rejects redirects. Discovery is bounded to 2 MiB per page, 4 MiB total, 16 pages and 1,024 distinct IDs. Gemini results require generateContent. Other adapters return IDs without assuming chat support. Enter a model ID manually if discovery fails. Loopback tests cover redaction, malformed responses, limits and key isolation. Claude and Gemini have offline format fixtures only.

For OpenRouter only, **Browse public IDs without a key** or `mars-core models openrouter public` contacts the public catalog without a credential, prompt or project data. It does not check an account, save a key or grant model capabilities. Fetch models still verifies the selected key separately. The optional `target/release/runner-check --public-openrouter` probe contacts the live catalog and is excluded from the default tests.

Development evidence on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)

## Stream usage

The native helper emits optional provider-reported input, output, total and cache counts on a separate pipe after successful completion. OpenAI chat requests ask for usage. Compatible endpoints keep their existing payloads. The parser takes the latest cumulative values, ignores non-integers and leaves missing fields unavailable. Counts from different providers can have different cache and reasoning semantics. These figures have no billing guarantee. Claude and Gemini parsing has synthetic coverage. A loopback test verifies that usage stays out of answer text and the encrypted transcript. Live token reconciliation, prices and automatic fallback remain disabled or unverified.

## Explicit loopback ports

The model popover can query a running OpenAI-compatible server on a decimal port from 1 through 65535. Connect invokes model discovery at 127.0.0.1 and sends no credential or conversation. The recent selection preserves port and model tags. Selecting a server does not start or stop its process. A local server could forward requests elsewhere. Only use servers you control. A listed model can still be loading. On HTTP 503 check the server and inspect the saved draft before resending.

Verified the Rust path with a local llama.cpp CPU server on Linux. The user's Mac endpoints and paid providers remain unverified in this run.

Both native Settings surfaces offer an explicit saved-key catalog check. The request can reveal client metadata to the selected provider. It sends no prompt or transcript. Users must approve cloud chat separately. No saved key was read or tested against a live cloud API in this Linux session.
