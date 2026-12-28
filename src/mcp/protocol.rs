//! MCP 2026-07-28 metadata and negotiated 2024/2025 interoperability.
//! Only server/discover can select a fallback. Never retry a tool request.
use super::*;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue};
use std::collections::BTreeSet;
pub(super) const CURRENT: &str = "2026-07-28";
const LEGACY: &str = "2025-11-25";
const INVALID_HEADER: &str = "Invalid MCP parameter header.";

fn encode(text: &str) -> Result<HeaderValue, String> {
    if text.len() > 4096 {
        return Err(INVALID_HEADER.into());
    }
    let encoded;
    let value = if text.is_empty()
        || text.trim() != text
        || !text.bytes().all(|b| (32..=126).contains(&b))
        || (text.starts_with("=?base64?") && text.ends_with("?="))
    {
        encoded = format!("=?base64?{}?=", crate::image::encode(text.as_bytes()));
        &encoded
    } else {
        text
    };
    let mut header = HeaderValue::from_str(value).map_err(|_| INVALID_HEADER)?;
    header.set_sensitive(true);
    Ok(header)
}

// Only statically reachable primitive properties can be mirrored into
// headers. The server cannot choose arbitrary HTTP headers or inject CRLF.
fn collect(
    schema: &Value,
    args: &Value,
    level: usize,
    names: &mut BTreeSet<String>,
    headers: &mut HeaderMap,
) -> Result<(), String> {
    if level > 16 {
        return Err(INVALID_HEADER.into());
    }
    if let Some(annotation) = schema.get("x-mcp-header") {
        let name = annotation
            .as_str()
            .filter(|s| !s.is_empty() && s.len() <= 64)
            .ok_or(INVALID_HEADER)?;
        let header = HeaderName::from_bytes(format!("Mcp-Param-{name}").as_bytes())
            .map_err(|_| INVALID_HEADER)?;
        if level == 0 || names.len() >= 32 || !names.insert(header.to_string()) {
            return Err(INVALID_HEADER.into());
        }
        let kind = schema["type"]
            .as_str()
            .filter(|s| matches!(*s, "string" | "boolean" | "integer"))
            .ok_or(INVALID_HEADER)?;
        if !args.is_null() {
            let text = match kind {
                "string" => args.as_str().ok_or(INVALID_HEADER)?.to_owned(),
                "integer" => args
                    .as_i64()
                    .filter(|v| v.unsigned_abs() <= 9_007_199_254_740_991)
                    .ok_or(INVALID_HEADER)?
                    .to_string(),
                "boolean" => args.as_bool().ok_or(INVALID_HEADER)?.to_string(),
                _ => return Err(INVALID_HEADER.into()),
            };
            headers.insert(header, encode(&text)?);
        }
    }
    if let Some(props) = schema.get("properties") {
        for (key, property) in props.as_object().ok_or(INVALID_HEADER)? {
            collect(property, &args[key], level + 1, names, headers)?;
        }
    }
    Ok(())
}

fn count_annotations(schema: &Value) -> usize {
    match schema {
        Value::Array(items) => items.iter().map(count_annotations).sum(),
        Value::Object(fields) => {
            fields.values().map(count_annotations).sum::<usize>()
                + usize::from(fields.contains_key("x-mcp-header"))
        }
        _ => 0,
    }
}

pub(super) fn parameters(schema: &Value, args: &Value) -> Result<HeaderMap, String> {
    let mut names = BTreeSet::new();
    let mut headers = HeaderMap::new();
    collect(schema, args, 0, &mut names, &mut headers)?;
    if count_annotations(schema) != names.len()
        || headers.values().map(HeaderValue::len).sum::<usize>() > 16384
    {
        return Err(INVALID_HEADER.into());
    }
    Ok(headers)
}

fn client() -> Value {
    json!({"name":"mars","version":env!("CARGO_PKG_VERSION")})
}

pub(super) fn payload(id: u64, method: &str, mut params: Value, version: &str) -> Value {
    if version == CURRENT {
        params["_meta"] = json!({
            "io.modelcontextprotocol/protocolVersion":CURRENT,
            "io.modelcontextprotocol/clientInfo":client(),
            "io.modelcontextprotocol/clientCapabilities":{}
        });
    }
    let mut message = json!({"jsonrpc":"2.0","method":method,"params":params});
    if id != 0 {
        message["id"] = id.into();
    }
    message
}

pub(super) fn headers(
    message: &Value,
    version: &str,
    mut headers: HeaderMap,
) -> Result<HeaderMap, String> {
    if version.is_empty() {
        return Ok(headers);
    }
    headers.insert(
        "mcp-protocol-version",
        HeaderValue::from_str(version).map_err(|_| INVALID_HEADER)?,
    );
    if version == CURRENT {
        let method = message["method"].as_str().ok_or(INVALID_HEADER)?;
        headers.insert(
            "mcp-method",
            HeaderValue::from_str(method).map_err(|_| INVALID_HEADER)?,
        );
        let field = match method {
            "tools/call" | "prompts/get" => Some("name"),
            "resources/read" => Some("uri"),
            _ => None,
        };
        if let Some(field) = field {
            headers.insert(
                "mcp-name",
                encode(message["params"][field].as_str().ok_or(INVALID_HEADER)?)?,
            );
        }
    }
    Ok(headers)
}

pub(super) fn modern_error(value: &Value) -> bool {
    matches!(value["error"]["code"].as_i64(), Some(-32029..=-32020))
}

pub(super) fn negotiate(result: &Value) -> Result<&str, String> {
    let version = if result.get("supportedVersions").is_some() {
        if result["resultType"] != "complete"
            || !result["supportedVersions"]
                .as_array()
                .is_some_and(|versions| versions.iter().any(|version| version == CURRENT))
        {
            return Err("No supported modern MCP version.".into());
        }
        CURRENT
    } else {
        match result["protocolVersion"].as_str() {
            Some(version @ ("2024-11-05" | "2025-03-26" | "2025-06-18" | LEGACY)) => version,
            _ => return Err("Unsupported MCP version.".into()),
        }
    };
    if !["tools", "resources", "prompts"]
        .iter()
        .any(|cap| result["capabilities"][*cap].is_object())
    {
        return Err("No supported MCP capabilities.".into());
    }
    Ok(version)
}

enum Link<'a> {
    Stdio(StdioClient<'a>),
    Http {
        target: String,
        session: Option<HeaderValue>,
        exchange: Exchange<'a>,
    },
    #[cfg(test)]
    Replay(
        Vec<(Value, HeaderMap)>,
        std::collections::VecDeque<Option<Value>>,
    ),
}

pub(super) struct Connection<'a> {
    link: Link<'a>,
    capabilities: Value,
    version: String,
    next: u64,
}

impl<'a> Connection<'a> {
    pub fn open(
        transport: &str,
        target: &str,
        args: &str,
        exchange: Exchange<'a>,
    ) -> Result<Self, String> {
        let link = match transport {
            "http" => Link::Http {
                target: http_target(target)?,
                session: None,
                exchange,
            },
            "stdio" => Link::Stdio(StdioClient::spawn(target, &parse_args(args)?, exchange)?),
            _ => return Err("Unsupported MCP transport.".into()),
        };
        Self::connect(link)
    }

    fn connect(link: Link<'a>) -> Result<Self, String> {
        let mut this = Self {
            link,
            capabilities: Value::Null,
            version: CURRENT.into(),
            next: 0,
        };
        let result = match this.exchange("server/discover", json!({}), HeaderMap::new())? {
            Some(discovery) => {
                if discovery.get("supportedVersions").is_none() {
                    return Err("Invalid MCP discovery.".into());
                }
                discovery
            }
            None => {
                this.version.clear();
                let result = this.request(
                    "initialize",
                    json!({"protocolVersion":LEGACY,"capabilities":{},"clientInfo":client()}),
                )?;
                this.version = negotiate(&result)?.to_string();
                if this.version == CURRENT {
                    return Err("Invalid MCP initialization.".into());
                }
                this.exchange("notifications/initialized", json!({}), HeaderMap::new())?;
                result
            }
        };
        this.version = negotiate(&result)?.into();
        this.capabilities = result["capabilities"].clone();
        Ok(this)
    }

    fn exchange(
        &mut self,
        method: &str,
        params: Value,
        headers: HeaderMap,
    ) -> Result<Option<Value>, String> {
        let id = if method == "notifications/initialized" {
            0
        } else {
            self.next += 1;
            self.next
        };
        let message = payload(id, method, params, &self.version);
        let reply = match &mut self.link {
            Link::Stdio(client) => client.exchange(&message, id, self.version == CURRENT)?,
            Link::Http {
                target,
                session,
                exchange,
            } => http_post(
                target,
                session,
                &message,
                id,
                *exchange,
                self.version.as_str(),
                headers,
            )?,
            #[cfg(test)]
            Link::Replay(history, replies) => {
                history.push((
                    message.clone(),
                    self::headers(&message, &self.version, headers)?,
                ));
                replies.pop_front().expect("unexpected request")
            }
        };
        if let Some(result) = &reply {
            if id != 0
                && (!result.is_object()
                    || (self.version == CURRENT && result["resultType"] != "complete"))
            {
                return Err("Unsupported or incomplete MCP result. No action retried.".into());
            }
        }
        Ok(reply)
    }

    fn request(&mut self, method: &str, params: Value) -> Result<Value, String> {
        self.exchange(method, params, HeaderMap::new())?
            .ok_or_else(|| invalid("Missing MCP result."))
    }

    pub fn list(&mut self, kind: &str) -> Result<Vec<Value>, String> {
        if !matches!(kind, "tools" | "resources" | "prompts")
            || !self.capabilities[kind].is_object()
        {
            return Err("MCP capability unavailable.".into());
        }
        let mut seen = BTreeSet::new();
        let mut cursors = BTreeSet::new();
        let mut items = Vec::new();
        let mut params = json!({});
        let mut remaining = MAX_RESPONSE_BYTES;
        let key = if kind == "resources" { "uri" } else { "name" };
        for _ in 0..4 {
            let page = self.request(&format!("{kind}/list"), params)?;
            let entries = page[kind].as_array().ok_or("Invalid MCP list.")?;
            for entry in entries {
                let name = entry[key]
                    .as_str()
                    .filter(|s| {
                        !s.is_empty()
                            && s.len() <= 2048
                            && !s.chars().any(crate::workspace::unsafe_display)
                    })
                    .ok_or("Invalid MCP item.")?;
                if !seen.insert(name.to_owned()) {
                    return Err("Duplicate MCP item.".into());
                }
                if items.len() >= MAX_TOOLS_PER_SERVER {
                    return Ok(items);
                }
                remaining = remaining
                    .checked_sub(entry.to_string().len())
                    .ok_or("MCP list too large.")?;
                items.push(entry.clone());
            }
            if page["nextCursor"].is_null() || items.len() >= MAX_TOOLS_PER_SERVER {
                return Ok(items);
            }
            let cursor = page["nextCursor"]
                .as_str()
                .filter(|s| !s.is_empty() && s.len() <= 2048)
                .ok_or("Invalid MCP cursor.")?;
            if !cursors.insert(cursor.to_owned()) {
                return Err("MCP returned a repeated cursor.".into());
            }
            params = json!({"cursor":cursor});
        }
        Err("MCP page limit reached.".into())
    }

    pub fn call(&mut self, server: &str, raw: &str, args: &Value) -> Result<Value, String> {
        let listed = self
            .list("tools")?
            .into_iter()
            .find(|entry| entry["name"] == raw && definition(server, entry).is_some())
            .ok_or("Tool is no longer advertised.")?;
        let headers = if self.version == CURRENT && !matches!(self.link, Link::Stdio(_)) {
            parameters(&listed["inputSchema"], args)?
        } else {
            HeaderMap::new()
        };
        self.exchange("tools/call", json!({"name":raw,"arguments":args}), headers)?
            .ok_or_else(|| invalid("Missing MCP result."))
    }

    pub fn preview(&mut self, kind: &str, name: &str, args: &Value) -> Result<String, String> {
        let (field, method, output) = match kind {
            "resources" => ("uri", "resources/read", "contents"),
            "prompts" => ("name", "prompts/get", "messages"),
            _ => return Err("Unsupported MCP preview.".into()),
        };
        let args = args
            .as_object()
            .filter(|obj| obj.len() <= 32 && obj.values().all(|v| v.is_string()))
            .ok_or("Expected text arguments.")?;
        if !self.list(kind)?.iter().any(|entry| entry[field] == name) {
            return Err("Item is no longer advertised.".into());
        }
        let mut params = json!({field:name});
        if kind == "prompts" {
            params["arguments"] = json!(args);
        } else if !args.is_empty() {
            return Err("Resources take no extra arguments.".into());
        }
        let result = self.request(method, params)?;
        let rows = result[output]
            .as_array()
            .filter(|a| !a.is_empty() && a.len() <= 64)
            .ok_or("Invalid MCP preview.")?;
        let mut text = String::new();
        for row in rows {
            let content = if kind == "prompts" {
                let role = row["role"]
                    .as_str()
                    .filter(|s| matches!(*s, "assistant" | "user"))
                    .ok_or("Unsupported MCP prompt role.")?;
                if row["content"]["type"] != "text" {
                    return Err("Only text prompts can be previewed.".into());
                }
                text.push_str(role);
                text.push('\n');
                &row["content"]
            } else {
                row
            };
            let part = content["text"]
                .as_str()
                .ok_or("Only text content can be previewed.")?;
            if text.len() + part.len() + 1 > 65536 {
                return Err("MCP preview exceeds 64 KiB.".into());
            }
            text.push_str(part);
            text.push('\n');
        }
        Ok(text)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn discovery() -> Option<Value> {
        Some(
            json!({"resultType":"complete","supportedVersions":[CURRENT],"capabilities":{"tools":{},"resources":{},"prompts":{}}}),
        )
    }
    fn replay(steps: Vec<Option<Value>>) -> Connection<'static> {
        Connection::connect(Link::Replay(vec![], steps.into())).unwrap()
    }
    #[test]
    fn modern_discovery_resources_prompts_and_tool_traffic_are_bounded() {
        let mut client = replay(vec![
            discovery(),
            Some(
                json!({"resultType":"complete","resources":[{"uri":"file:///example","name":"Test"}]}),
            ),
            Some(
                json!({"resultType":"complete","contents":[{"uri":"file:///example","text":"local text"}]}),
            ),
            Some(json!({"resultType":"complete","prompts":[{"name":"sample"}]})),
            Some(
                json!({"resultType":"complete","messages":[{"role":"user","content":{"type":"text","text":"example"}}]}),
            ),
            Some(json!({"resultType":"complete","tools":[],"nextCursor":"next"})),
            Some(
                json!({"resultType":"complete","tools":[{"name":"lookup","inputSchema":{"type":"object","properties":{"opts":{"type":"object","properties":{"region":{"type":"string","x-mcp-header":"Region"}}}}}}]}),
            ),
            Some(json!({"resultType":"complete","content":[{"type":"text","text":"yes"}]})),
        ]);
        assert_eq!(
            client
                .preview("resources", "file:///example", &json!({}))
                .unwrap(),
            "local text\n"
        );
        assert_eq!(
            client
                .preview("prompts", "sample", &json!({"name":"Mars"}))
                .unwrap(),
            "user\nexample\n"
        );
        assert_eq!(
            format_result(
                &client
                    .call("demo", "lookup", &json!({"opts":{"region":"test\nvalue"}}))
                    .unwrap()
            )
            .unwrap(),
            "yes"
        );
        let Link::Replay(history, replies) = client.link else {
            panic!()
        };
        assert!(replies.is_empty());
        for (index, (request, headers)) in history.iter().enumerate() {
            assert_eq!(request["id"], index + 1);
            assert_eq!(
                request["params"]["_meta"]["io.modelcontextprotocol/protocolVersion"],
                CURRENT
            );
            assert_eq!(headers["mcp-method"], request["method"].as_str().unwrap());
            assert_eq!(headers["mcp-protocol-version"], CURRENT);
            assert!(!headers.contains_key("mcp-session-id"));
            assert!(!headers.contains_key("authorization"));
        }
        assert_eq!(history[2].1["mcp-name"], "file:///example");
        assert_eq!(history[4].1["mcp-name"], "sample");
        assert_eq!(history[6].0["params"]["cursor"], "next");
        assert_eq!(history[7].1["mcp-name"], "lookup");
        assert_eq!(
            history[7].1["mcp-param-region"],
            "=?base64?dGVzdAp2YWx1ZQ==?="
        );
        assert!(history[7].1["mcp-param-region"].is_sensitive());
    }
    #[test]
    fn legacy_sessions_and_malformed_capabilities_fail_closed() {
        let mut client = replay(vec![
            None,
            Some(json!({"protocolVersion":"2025-06-18","capabilities":{"tools":{}}})),
            Some(Value::Null),
            Some(json!({"tools":[]})),
        ]);
        assert!(client.list("prompts").is_err());
        assert!(client.list("tools").unwrap().is_empty());
        let Link::Replay(history, _) = client.link else {
            panic!()
        };
        assert_eq!(history[1].0["method"], "initialize");
        assert!(history[2].0.get("id").is_none());
        assert_eq!(history[3].1["mcp-protocol-version"], "2025-06-18");
        assert!(!history[3].1.contains_key("mcp-method"));
        assert!(history[3].0["params"].get("_meta").is_none());
        assert!(negotiate(&json!({"resultType":"complete","supportedVersions":["future"],"capabilities":{"tools":{}}})).is_err());
        for code in [-32020, -32021, -32022] {
            assert!(modern_error(&json!({"error":{"code":code}})));
        }
        assert!(!modern_error(&json!({"error":{"code":-32601}})));
        assert!(format_result(&Value::Null).is_err());
        assert!(format_result(&json!({"content":null})).is_err());
        assert!(format_result(&json!({"content":[],"isError":"true"})).is_err());
        let mut errors = replay(vec![
            discovery(),
            Some(json!({"resultType":"input_required","inputRequests":{}})),
        ]);
        assert!(errors.list("tools").is_err());
        let page = Some(json!({"resultType":"complete","tools":[],"nextCursor":"repeat"}));
        assert!(replay(vec![discovery(), page.clone(), page])
            .list("tools")
            .is_err());
        assert!(replay(vec![
            discovery(),
            Some(json!({"resultType":"complete","tools":[]}))
        ])
        .call("s", "hidden", &json!({}))
        .is_err());
    }
    #[test]
    fn untrusted_metadata_cannot_inject_arbitrary_headers_or_route_targets() {
        for schema in [
            json!({"properties":{"x":{"type":"string","x-mcp-header":"\r\nBad"}}}),
            json!({"properties":{"x":{"type":"number","x-mcp-header":"N"}}}),
            json!({"items":{"type":"string","x-mcp-header":"hidden"}}),
            json!({"properties":{"x":{"type":"string","x-mcp-header":"ID"},"y":{"type":"boolean","x-mcp-header":"id"}}}),
        ] {
            assert!(parameters(&schema, &json!({})).is_err());
        }
        let schema = json!({"properties":{"x":{"type":"integer","x-mcp-header":"id"}}});
        assert!(parameters(&schema, &json!({"x":9007199254740992_i64})).is_err());
        assert!(parameters(&schema, &json!({})).unwrap().is_empty());
        for target in [
            "http://example.com",
            "http://localhost:0/",
            "https://127.0.0.1/",
            "https://demo:demo@example.com/",
            "https://example.com/?secret",
            "https://ex\nample.com/",
        ] {
            assert!(http_target(target).is_err());
        }
        assert_eq!(
            http_target("http://localhost:9999/").unwrap(),
            "http://127.0.0.1:9999/"
        );
    }
}
