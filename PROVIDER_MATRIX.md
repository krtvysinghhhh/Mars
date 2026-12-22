# Provider matrix

| Names | Implementation | Evidence |
|---|---|---|
| local, local:PORT, llama.cpp, ollama, lmstudio | Loopback chat completions on 8080, explicit port, 8080, 11434 and 1234 | VERIFIED for synthetic loopback streaming on explicit ports. PARTIAL for real servers |
| openai, xai, groq, mistral, deepseek, openrouter, together, fireworks, huggingface | Bearer-authenticated chat completions | IMPLEMENTED BUT UNVERIFIED live |
| anthropic, gemini | Messages and generate-content text adapters | PARTIAL. Parser fixtures only |
| Custom HTTPS | Explicit Endpoint::custom library method | PARTIAL. Validation tests only |
| Cohere, Azure AI, AWS Bedrock | No adapter | NOT STARTED |

Run cargo test --test transport and python3 tests/cli.py after cargo build --locked. No paid requests were made. Capability discovery, model lists, native tool execution, usage reconciliation, prices, rate-limit retries, cross-provider fallback and multimodal formats remain unverified or absent. Unsupported events may yield no text. Sessions store history but only the current prompt is dispatched.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)
