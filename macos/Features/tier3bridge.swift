import AppKit
import Foundation
import SwiftUI

/// Tier 3A (External Coding Harnesses), Tier 3B (Remote Pairing & Tunnels),
/// and Tier 3C (Messaging Gateways: Telegram, Slack, Discord, WhatsApp Cloud).
struct EcosystemBridgeSheet: View {
    @ObservedObject var runner: Runner
    let workspace: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tab = 0
    @ViewState private var harnessKind = "claude-code"
    @ViewState private var harnessMode = "default"
    @ViewState private var tunnelProvider = "tailscale"
    @ViewState private var tunnelPort = "1337"
    @ViewState private var gatewayTarget = "telegram:"
    @ViewState private var gatewayMessage = ""
    @ViewState private var notice = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Harnesses, Remote Pairing & Gateways").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Bridge", selection: $tab) {
                Text("Coding Harnesses").tag(0)
                Text("Remote Pairing").tag(1)
                Text("Messaging Gateways").tag(2)
            }.pickerStyle(.segmented)

            if tab == 0 {
                Text("Control installed Claude Code, Codex app-server, or OpenCode ACP harnesses over structured stdio protocols.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Picker("Harness", selection: $harnessKind) {
                        Text("Claude Code").tag("claude-code")
                        Text("Codex").tag("codex-app-server")
                        Text("OpenCode / ACP").tag("acp")
                    }.frame(width: 220)
                    Picker("Mode", selection: $harnessMode) {
                        Text("Default").tag("default")
                        Text("Plan").tag("plan")
                        Text("Auto-edits").tag("auto-edits")
                    }.frame(width: 150)
                }
                HStack {
                    Button("Detect installed harnesses") {
                        runner.run(["harness-detect"])
                    }.disabled(runner.active)
                    Button("Build launch plan") {
                        runner.run(["harness-plan", harnessKind, workspace.isEmpty ? NSHomeDirectory() : workspace, harnessMode])
                    }.buttonStyle(.borderedProminent).disabled(runner.active)
                }
            } else if tab == 1 {
                Text("Generate an 8-character unambiguous one-time pairing code (DPoP-bound, 1h TTL) and plan Tailscale Serve or Cloudflare Tunnel exposure.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Button("Generate pairing code") {
                        runner.run(["remote-pair"])
                    }.buttonStyle(.borderedProminent).disabled(runner.active)
                    Picker("Tunnel", selection: $tunnelProvider) {
                        Text("Tailscale Serve").tag("tailscale")
                        Text("Cloudflare Tunnel").tag("cloudflare")
                    }.frame(width: 200)
                    TextField("Port", text: $tunnelPort).textFieldStyle(.roundedBorder).frame(width: 72)
                    Button("Plan tunnel") {
                        runner.run(["remote-tunnel", tunnelProvider, tunnelPort])
                    }.disabled(runner.active)
                }
            } else {
                Text("Configure fail-closed Telegram, Slack, Discord, or WhatsApp Cloud delivery targets for Marsian schedules and approvals.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Button("List supported gateways") {
                        runner.run(["gateway-manifest"])
                    }.disabled(runner.active)
                }
                HStack {
                    TextField("platform:chat_id (e.g. slack:C01234)", text: $gatewayTarget)
                        .textFieldStyle(.roundedBorder)
                    TextField("Test message", text: $gatewayMessage)
                        .textFieldStyle(.roundedBorder)
                    Button("Build envelope") {
                        runner.run(["gateway-envelope", gatewayTarget], input: gatewayMessage)
                    }.buttonStyle(.borderedProminent).disabled(gatewayMessage.isEmpty || runner.active)
                }
            }

            if !notice.isEmpty { Text(notice).font(.caption).foregroundColor(.secondary) }
            if !runner.errorText.isEmpty {
                Text(runner.errorText).font(.caption).foregroundColor(DesignTokens.error)
            }
            ScrollView {
                Text(verbatim: runner.output.isEmpty ? "Choose an action above to inspect or run a bridge." : runner.output)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 170)
        }
        .padding(20)
        .frame(width: 600)
    }
}
