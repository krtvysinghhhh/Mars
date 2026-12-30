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
