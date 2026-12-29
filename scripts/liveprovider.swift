#!/usr/bin/env swift
// Only run after building the probe in a trusted, reviewed checkout.
import Foundation
import LocalAuthentication
import Security

func stop(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }
let args = Array(CommandLine.arguments.dropFirst())
guard args.count == 5, ["Primary","Work","Other"].contains(args[1]),
      ["catalog", "two-requests", "three-requests"].contains(args[3]),
      args[4] == "--approved-provider-cap" else {
    stop("Requires a provider-enforced spending limit and explicit approval. Usage: scripts/liveprovider.swift ROUTE SLOT MODEL catalog|two-requests|three-requests --approved-provider-cap")
}
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let folder = root.appendingPathComponent("target/release")
let bytes = try Data(contentsOf: folder.appendingPathComponent("Providers.json"))
struct Provider: Decodable { let id: String }
guard try JSONDecoder().decode([Provider].self, from: bytes).contains(where: { $0.id == args[0] }),
      args[0].range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil else { stop("Unknown route.") }
let account = args[1] == "Primary" ? args[0] : "account.v1|" + args[1] + "|" + args[0]
let context = LAContext()
context.interactionNotAllowed = true
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.mars.provider",
    kSecAttrAccount as String: account, kSecReturnData as String: true,
    kSecUseAuthenticationContext as String: context, kSecMatchLimit as String: kSecMatchLimitOne
]
var item: CFTypeRef?
guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      var token = item as? Data, (1...8192).contains(token.count) else {
    stop("Selected account unavailable. No request sent.")
}
item = nil
let helper = Process()
helper.executableURL = folder.appendingPathComponent("examples/verify_provider")
helper.arguments = [args[0],args[2],args[3]]
helper.environment = [:]
let input = Pipe()
helper.standardInput = input
try helper.run()
try input.fileHandleForWriting.write(contentsOf: token)
token.resetBytes(in: 0..<token.count)
try input.fileHandleForWriting.close()
helper.waitUntilExit()
exit(helper.terminationStatus)
