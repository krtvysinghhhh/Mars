use mars_core::harness::{self, HarnessKind};
use mars_core::provider::enterprise::{
    bedrock_converse_payload, enterprise_url, format_unix_amz_date, hmac_sha256,
    parse_bedrock_eventstream, sign_aws_sigv4, AwsCredentials, SigV4Request,
};
use mars_core::provider::oauth::oauth_providers;
use mars_core::provider::types::{
    AuthenticationMethod, CancellationHandle, ProviderCategory, ProviderId,
};
use mars_core::provider::{provider_manifest, Endpoint, Error};
use std::collections::HashSet;

#[test]
fn manifest_contains_all_verified_providers_without_duplicates() {
    let manifest = provider_manifest();
    let rows = manifest.as_array().expect("manifest array");
    assert!(
        rows.len() >= 70,
        "expected >= 70 providers, got {}",
        rows.len()
    );

    let mut seen = HashSet::new();
    for row in rows {
        let id = row["id"].as_str().expect("id");
        assert!(seen.insert(id.to_owned()), "duplicate provider id: {id}");
        assert!(!row["name"].as_str().unwrap_or("").is_empty());
        assert!(matches!(
            row["category"].as_str().unwrap_or(""),
            "major_direct"
                | "cloud_inference"
                | "enterprise"
                | "gateway"
                | "regional_variant"
                | "subscription_agent"
        ));
        assert!(matches!(
            row["protocol"].as_str().unwrap_or(""),
            "Chat" | "Responses" | "Claude" | "Gemini" | "Bedrock"
        ));
        assert_eq!(row["streaming"], true);
    }

    for required in [
        "openai",
        "openai-responses",
        "anthropic",
        "gemini",
        "xai",
        "deepseek",
        "mistral",
        "cohere",
        "perplexity",
        "zai",
        "zai-coding-plan",
        "zhipuai",
        "moonshotai",
        "moonshotai-cn",
        "kimi-coding",
        "minimax",
        "minimax-cn",
        "alibaba",
        "alibaba-cn",
        "alibaba-coding-plan",
        "alibaba-token-plan",
        "xiaomi",
        "xiaomi-token-plan-ams",
        "stepfun",
        "stepfun-cn",
        "upstage",
        "arcee",
        "tencent-tokenhub",
        "tencent-token-plan",
        "groq",
        "cerebras",
        "together",
        "fireworks",
        "nvidia",
        "huggingface",
        "deepinfra",
        "sambanova",
        "novita",
        "nebius",
        "gmicloud",
        "baseten",
        "chutes",
        "siliconflow",
        "ollama-cloud",
        "cloudflare-workers-ai",
        "databricks",
        "ovhcloud",
        "scaleway",
        "venice",
        "amazon-bedrock",
        "amazon-bedrock-mantle",
        "google-vertex",
        "google-vertex-anthropic",
        "azure-openai",
        "azure-ai-foundry",
        "sap-ai-core",
        "github-copilot-enterprise",
        "openrouter",
        "opencode",
        "opencode-go",
        "vercel",
        "cloudflare-ai-gateway",
        "kilo",
        "ramp-router",
        "requesty",
        "helicone",
        "portkey",
        "commandcode",
        "poe",
        "actual",
        "nous",
        "github-copilot",
        "openai-codex",
        "minimax-oauth",
        "qwen-oauth",
        "xai-oauth",
    ] {
        assert!(
            seen.contains(required),
            "missing required provider: {required}"
        );
    }
}

#[test]
fn parameterized_enterprise_and_custom_routes_validate_and_reject_injection() {
    assert!(Endpoint::named(
        "amazon-bedrock@us-east-1",
        "anthropic.claude-3-5-sonnet-20241022-v2:0"
    )
    .is_ok());
    assert!(Endpoint::named("amazon-bedrock-mantle@us-west-2", "meta.llama3").is_ok());
    assert!(Endpoint::named("google-vertex@my-proj/us-central1", "gemini-2.5-pro").is_ok());
    assert!(Endpoint::named(
        "google-vertex-anthropic@my-proj/us-east5",
        "claude-sonnet-4"
    )
    .is_ok());
    assert!(Endpoint::named("azure-openai@my-res/gpt-4o", "gpt-4o").is_ok());
    assert!(Endpoint::named("azure-ai-foundry@my-foundry", "Phi-4").is_ok());
    assert!(Endpoint::named(
        "cloudflare-workers-ai@acct123",
        "@cf/meta/llama-3.1-8b-instruct"
    )
    .is_ok());
    assert!(Endpoint::named("cloudflare-ai-gateway@acct123/my-gw", "openai/gpt-4o").is_ok());
    assert!(Endpoint::named(
        "databricks@dbc-123.cloud.databricks.com",
        "databricks-meta-llama-3-3-70b-instruct"
    )
    .is_ok());
    assert!(Endpoint::named("github-copilot-enterprise@octo.ghe.com", "gpt-4o").is_ok());

    assert!(Endpoint::named("sap-ai-core@eu-central-1/dep123", "gpt-4o").is_ok());

    // Every manifest route must resolve cleanly (with parameters if required),
    // and parameterized routes must fail closed when parameters are omitted.
    let manifest = mars_core::provider::provider_manifest();
    for row in manifest.as_array().unwrap() {
        let id = row["id"].as_str().unwrap();
        let req_region = row["requires_region"] == true;
        let req_proj = row["requires_project"] == true;
        let req_dep = row["requires_deployment"] == true;
        let req_acct = row["requires_account_id"] == true;
        if req_region || req_proj || req_dep || req_acct {
            if id != "amazon-bedrock-mantle" {
                assert!(
                    Endpoint::named(id, "test-model").is_err(),
                    "unparameterized {id} should fail closed"
                );
            } else {
                assert!(Endpoint::named(id, "test-model").is_ok());
            }
            let route = match id {
                "amazon-bedrock" | "amazon-bedrock-mantle" => format!("{id}@us-east-1"),
                "google-vertex" | "google-vertex-anthropic" => format!("{id}@proj/us-central1"),
                "azure-openai" => format!("{id}@res/dep"),
                "azure-ai-foundry" => format!("{id}@res"),
                "sap-ai-core" => format!("{id}@eu-central-1/dep1"),
                "cloudflare-workers-ai" => format!("{id}@acct1"),
                "cloudflare-ai-gateway" => format!("{id}@acct1/gw1"),
                "databricks" => format!("{id}@dbc.cloud.databricks.com"),
                "github-copilot-enterprise" => format!("{id}@octo.ghe.com"),
                other => panic!("unexpected parameterized route {other}"),
            };
            assert!(
                Endpoint::named(&route, "test-model").is_ok(),
                "parameterized {route} failed to resolve"
            );
        } else {
            assert!(
                Endpoint::named(id, "test-model").is_ok(),
                "direct route {id} failed to resolve"
            );
        }
    }

    assert!(Endpoint::named("custom-responses:https://api.example.com/v1", "gpt-5").is_ok());
    assert!(Endpoint::named(
        "custom-claude:https://api.example.com/v1",
        "claude-sonnet-4"
    )
    .is_ok());
    assert!(Endpoint::named(
        "custom-gemini:https://api.example.com/v1beta",
        "gemini-2.5-flash"
    )
    .is_ok());
    assert!(Endpoint::named("vllm", "meta-llama/Llama-3.3-70B").is_ok());
    assert!(Endpoint::named("sglang", "Qwen/Qwen3-32B").is_ok());

    // Reject SSRF, path traversal, and invalid hosts
    assert_eq!(
        enterprise_url("amazon-bedrock", "m", "../evil", "").unwrap_err(),
        Error::Invalid
    );
    assert_eq!(
        enterprise_url("google-vertex", "m", "proj", "").unwrap_err(),
        Error::Invalid
    );
    assert_eq!(
        enterprise_url("databricks", "m", "localhost", "").unwrap_err(),
        Error::Invalid
    );
    assert!(Endpoint::named("custom-responses:http://127.0.0.1:8080/v1", "m").is_err());
    assert!(Endpoint::named("custom-claude:https://user@api.example.com/v1", "m").is_err());
}

#[test]
fn aws_sigv4_signing_and_bedrock_eventstream_decode() {
    // RFC 4231 HMAC-SHA256 test case 2 ("Jefe" / "what do ya want for nothing?")
    let mac = hmac_sha256(b"Jefe", b"what do ya want for nothing?");
    assert_eq!(
        mac,
        [
            0x5b, 0xdc, 0xc1, 0x46, 0xbf, 0x60, 0x75, 0x4e, 0x6a, 0x04, 0x24, 0x26, 0x08, 0x95,
            0x75, 0xc7, 0x5a, 0x00, 0x3f, 0x08, 0x9d, 0x27, 0x39, 0x83, 0x9d, 0xec, 0x58, 0xb9,
            0x64, 0xec, 0x38, 0x43,
        ]
    );
    assert_eq!(format_unix_amz_date(0), "19700101T000000Z");

    let creds = AwsCredentials::parse(
        r#"{"access_key_id":"AKIAEXAMPLE","secret_access_key":"SECRETEXAMPLE","session_token":"TOKEN","region":"us-east-1"}"#,
        "us-west-2",
    )
    .unwrap();
    let payload = serde_json::to_vec(&bedrock_converse_payload("Hello", &[], 64)).unwrap();
    let (auth, date, hash, tok) = sign_aws_sigv4(
        &SigV4Request {
            method: "POST",
            host: "bedrock-runtime.us-east-1.amazonaws.com",
            canonical_uri: "/model/anthropic.claude-3-5-sonnet/converse-stream",
            canonical_query: "",
            service: "bedrock",
            body: &payload,
            amz_date: "20261230T120000Z",
        },
        &creds,
    )
    .unwrap();
    assert!(auth.starts_with(
        "AWS4-HMAC-SHA256 Credential=AKIAEXAMPLE/20261230/us-east-1/bedrock/aws4_request,"
    ));
    assert_eq!(date, "20261230T120000Z");
    assert_eq!(hash.len(), 64);
    assert_eq!(tok.as_deref(), Some("TOKEN"));

    // Build a synthetic AWS EventStream binary frame
    let json_payload = br#"{"contentBlockDelta":{"delta":{"text":"hi"}}}"#;
    let total_len = (16 + json_payload.len()) as u32;
    let mut frame = Vec::new();
    frame.extend_from_slice(&total_len.to_be_bytes());
    frame.extend_from_slice(&0u32.to_be_bytes()); // headers_len = 0
    frame.extend_from_slice(&0u32.to_be_bytes()); // prelude CRC (placeholder)
    frame.extend_from_slice(json_payload);
    frame.extend_from_slice(&0u32.to_be_bytes()); // message CRC (placeholder)
    let (events, consumed) = parse_bedrock_eventstream(&frame).unwrap();
    assert_eq!(consumed, frame.len());
    assert_eq!(events.len(), 1);
    assert_eq!(events[0]["contentBlockDelta"]["delta"]["text"], "hi");
}

#[test]
fn oauth_and_coding_harnesses_cover_all_upstream_integrations() {
    let oauth = oauth_providers();
    let ids: Vec<&str> = oauth
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|v| v["id"].as_str())
        .collect();
    for expected in [
        "openrouter",
        "openai-codex",
        "github-copilot",
        "github-copilot-enterprise",
        "nous",
        "minimax-oauth",
        "qwen-oauth",
        "xai-oauth",
        "google-vertex",
        "amazon-bedrock",
        "azure-openai",
    ] {
        assert!(
            ids.contains(&expected),
            "missing oauth descriptor {expected}"
        );
    }

    let detected = harness::detect();
    let hids: Vec<&str> = detected
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|v| v["id"].as_str())
        .collect();
    assert_eq!(
        hids,
        vec![
            "claude-code",
            "codex-app-server",
            "acp-stdio",
            "gemini-cli",
            "github-copilot-acp"
        ]
    );
    assert_eq!(
        harness::launch_plan(HarnessKind::GeminiCli, "/tmp/ws", "default").unwrap()["binary"],
        "gemini"
    );
    assert_eq!(
        harness::launch_plan(HarnessKind::CopilotAcp, "/tmp/ws", "default").unwrap()["binary"],
        "copilot"
    );

    // Typed core checks
    let cancel = CancellationHandle::new();
    assert!(!cancel.is_cancelled());
    cancel.cancel();
    assert!(cancel.is_cancelled());
    assert_eq!(ProviderId::new("openai").as_str(), "openai");
    assert_eq!(ProviderCategory::Enterprise.as_str(), "enterprise");
    assert_eq!(AuthenticationMethod::AwsSigV4.as_str(), "aws-sigv4");
}
