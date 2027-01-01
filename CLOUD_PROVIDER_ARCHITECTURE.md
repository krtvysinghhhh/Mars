# Mars Cloud Provider Architecture

## Overview

Mars implements a unified, native Rust provider engine (`src/provider.rs` and `src/provider/*`) paired with a native SwiftUI/AppKit frontend (`macos/features/providers.swift`, `providereditor.swift`, `runner.swift`, `workspace.swift`).

## Core Rust Modules

- `src/provider/types.rs`: Typed domain abstractions (`ProviderId`, `ProviderCategory`, `AuthenticationMethod`, `CredentialReference`, `ProviderAccount`, `ProviderCapabilities`, `ProviderDescriptor`, `ModelCapabilities`, `ModelDescriptor`, `ModelCatalog`, `InferenceRequest`, `InferenceEvent`, `UsageReport`, `ProviderError`, `ProviderHealth`, `CancellationHandle`).
- `src/provider.rs`: Central `PROVIDERS` registry (76 canonical provider routes + parameterized enterprise/custom routes), `Endpoint::named` routing, `authenticate` credential header binding, streaming transport (`open_stream`, `send`, `send_agent`), reasoning dialect translation, and `provider_manifest()`.
- `src/provider/enterprise.rs`: Pure-Rust AWS SigV4 signer (`sign_aws_sigv4`, `hmac_sha256`, `AwsCredentials::from_default_chain`), Amazon Bedrock Converse/ConverseStream binary EventStream decoder (`parse_bedrock_eventstream`), and parameterized endpoint builders (`enterprise_url`) for Bedrock, Bedrock Mantle, Google Vertex AI, Vertex Anthropic, Azure OpenAI, Azure AI Foundry, Cloudflare Workers AI, Cloudflare AI Gateway, Databricks, and GitHub Copilot Enterprise.
- `src/provider/catalog.rs`: Bounded, cursor-paginated model discovery (`OPENROUTER_MODELS`, `COHERE_MODELS`, `OPENCODE_MODELS`, Gemini `pageSize=100`, OpenAI/Anthropic `after`/`after_id`), retry policy, and size caps.
- `src/provider/registry.rs`: Bundled model capability specs, `models.dev` ETag-synced metadata, and per-provider sampler sanitization (`SamplerProfile`).
- `src/provider/oauth.rs`: File-locked (`flock`) OAuth refresh coordination and official OAuth/identity descriptors (`openrouter`, `openai-codex`, `github-copilot`, `github-copilot-enterprise`, `nous`, `minimax-oauth`, `qwen-oauth`, `xai-oauth`, `google-vertex`, `amazon-bedrock`, `azure-openai`).
- `src/provider/responses.rs` & `src/provider/complete.rs`: OpenAI Responses API and Chat Completions SSE streaming parsers.
- `src/harness.rs`: External coding-agent runtime detection (`claude`, `codex`, `opencode`, `gemini`, `copilot`) with version probing, structured launch plans, and uniform event normalization.

## Swift–Rust Bridge

`scripts/mac.sh` generates `Providers.json` from `mars-core providers` and embeds it in `Mars.app/Contents/Resources/Providers.json`. `ModelRoute` decodes this manifest at launch, keeping endpoint URLs and protocol routing in Rust while exposing category filtering, search, enterprise parameter configuration, and Keychain-backed account slots (`Primary`, `Work`, `Other`) in `ProviderEditor`.
