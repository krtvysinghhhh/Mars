import AppKit
import Foundation
import SwiftUI
import CryptoKit

struct HubSummary: Decodable, Identifiable {
    let id: String
    let author: String?
    let downloads: Int64?
    let likes: Int64?
    let pipeline: String?
    let license: String?
}

struct HubFile: Decodable, Identifiable {
    let name: String
    let size: Int64?
    let sha256: String?
    let paramsB: Double?
    var id: String { name }
    enum CodingKeys: String, CodingKey { case name, size, sha256, paramsB = "params_b" }
}

struct HubDetail: Decodable {
    let id: String?
    let author: String?
    let pipeline: String?
    let license: String?
    let description: String?
    let paramsB: Double?
    let files: [HubFile]?
    enum CodingKeys: String, CodingKey {
        case id, author, pipeline, license, description, files
        case paramsB = "params_b"
    }
}

struct HubSidecar: Codable {
    let url, sha256: String
    let size: Int64
    let repo, file: String

    static func digest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func matches(_ sha: String) -> Bool {
        guard Self.digest(sha), sha == sha256.lowercased(), size >= 24,
              repo.split(separator: "/").count == 2, file.lowercased().hasSuffix(".gguf"),
              url == "https://huggingface.co/\(repo)/resolve/main/\(file)",
              !url.contains(where: { $0.isWhitespace || $0.isNewline || "?#%\\".contains($0) }) else { return false }
        return (repo + "/" + file).split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    static func read(_ directory: URL, _ sha: String) -> Self? {
        guard digest(sha) else { return nil }
        let path = directory.appendingPathComponent(sha + ".json")
        guard let info = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 16384,
              let bytes = try? Data(contentsOf: path),
              let item = try? JSONDecoder().decode(Self.self, from: bytes), item.matches(sha) else { return nil }
        return item
    }
}

// Match the core hub estimate: weight bytes, approximate KV cache at 4096
// tokens, and a 1.2 GB reserve. This is a screening estimate, not inference.
struct HubFit {
    let symbol: String
    let label: String
    let estimate: UInt64?
    static func assess(size: Int64?, memory: UInt64, disk: UInt64?) -> HubFit {
        guard let size, size > 0, memory > 0 else {
            return HubFit(symbol: "questionmark.circle", label: "Fit unknown", estimate: nil)
        }
        let weights = UInt64(size)
        let estimate = weights + 1_200_000_000 + 4096 * (weights > 20_000_000_000 ? 196_608 : 98_304)
        let ratio = Double(estimate) / Double(memory)
        if let disk, weights > disk {
            return HubFit(symbol: "xmark.circle", label: "Not enough disk", estimate: estimate)
        }
        if disk == nil {
            return HubFit(symbol: "questionmark.circle", label: "Disk unknown", estimate: estimate)
        }
        if ratio <= 0.75 {
            return HubFit(symbol: "checkmark.circle", label: ratio <= 0.55 ? "Recommended" : "Likely fits", estimate: estimate)
        }
        return HubFit(symbol: "xmark.circle", label: ratio <= 0.95 ? "Limited headroom" : "Too large for RAM", estimate: estimate)
    }
}

struct HubChoice: Identifiable {
    let detail: HubDetail
    let file: HubFile
    var id: String { file.sha256 ?? file.name }
}

extension HubFile {
    var standalone: Bool {
        let lower = name.lowercased()
        let parts = Set(lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let companions: Set<String> = ["mtp", "dflash", "lora", "adapter", "draft", "patch", "ngram",
                                       "projector", "mmproj", "imatrix", "tokenizer", "vocab", "controlvector"]
        return parts.isDisjoint(with: companions) && lower.hasSuffix(".gguf") && !lower.contains("mmproj") &&
            lower.range(of: #"-[0-9]+-of-[0-9]+\.gguf$"#, options: .regularExpression) == nil
    }
    var downloadable: Bool {
        standalone && (size ?? 0) >= 24 && HubSidecar.digest(sha256?.lowercased() ?? "")
    }
}

extension HubDetail {
    func suggested(memory: UInt64, disk: UInt64?) -> HubFile? {
        let candidates = (files ?? []).filter(\.downloadable).sorted { ($0.size ?? 0) < ($1.size ?? 0) }
        let fits = candidates.filter { HubFit.assess(size: $0.size, memory: memory, disk: disk).symbol == "checkmark.circle" }
        return fits.first { $0.name.uppercased().contains("Q4_K_M") } ?? fits.last ?? candidates.first
    }
}

struct FitBadge: View {
    let fit: HubFit
    var body: some View {
        Label(fit.label, systemImage: fit.symbol).font(.caption.weight(.medium))
            .foregroundColor(fit.estimate == nil || fit.symbol == "questionmark.circle" ? .secondary :
                                fit.symbol == "checkmark.circle" ? .green : .red)
            .help("Estimated at 4,096 tokens with a runtime reserve. Actual memory use varies.")
    }
}

struct HubDetailView: View {
    let detail: HubDetail
    let memory: UInt64
    let disk: UInt64?
    let busy: Bool
    var onDownload: (HubFile) -> Void
    @ViewState private var pendingFile: HubFile? = nil
    private func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }
    private func fileRow(_ file: HubFile) -> some View {
        let fit = HubFit.assess(size: file.size, memory: memory, disk: disk)
        let estimated = fit.estimate.map { "Estimated RAM: " + bytes($0) }
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: file.name).lineLimit(1).truncationMode(.middle).help(file.name)
            HStack {
                if let size = file.size, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                } else { Text("Size unknown") }
                Spacer()
                FitBadge(fit: fit)
            }.font(.caption).foregroundColor(DesignTokens.secondaryText)
            HStack {
                if let estimated {
                    Text(verbatim: estimated).font(.caption2).foregroundColor(DesignTokens.secondaryText)
                }
                Spacer()
                Button("Download") { pendingFile = file }
                    .disabled(busy || !file.downloadable || fit.label == "Not enough disk")
                    .help(!file.standalone ? "Requires multiple files or a companion model" : file.sha256 == nil ? "Verified SHA-256 unavailable" : "Download and verify this file")
            }
        }.padding(.vertical, 5)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(detail.id ?? "Unknown").font(.headline).lineLimit(2)
            LabeledContent("Publisher", value: detail.author ?? "Unknown")
            LabeledContent("License", value: detail.license ?? "Unknown")
            if let params = detail.paramsB {
                LabeledContent("Parameters", value: String(format: "%.1fB", params))
            }
            if let pipeline = detail.pipeline {
                LabeledContent("Pipeline", value: pipeline)
            }
            if let description = detail.description, !description.isEmpty {
                Text(verbatim: String(description.prefix(400))).font(.caption)
                    .foregroundColor(DesignTokens.secondaryText).lineLimit(3)
            }
            Divider()
            Text("Your Mac · " + bytes(memory) + " RAM").font(.callout.weight(.medium))
            Text("Estimated fit at 4,096 tokens. Format and architecture still need validation.")
                .font(.caption).foregroundColor(DesignTokens.secondaryText)
            Text("GGUF files").font(.headline)
            if !(detail.files ?? []).contains(where: \.standalone) {
                Text("No standalone GGUF variants. Try a quantized model.")
                    .font(.callout).foregroundColor(DesignTokens.secondaryText)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach((detail.files ?? []).filter(\.standalone)) { file in
                        fileRow(file)
                        Divider()
                    }
                }
            }
        }.padding(12).obsidianPanel()
        .confirmationDialog("Download model file?", isPresented: Binding(
            get: { pendingFile != nil }, set: { if !$0 { pendingFile = nil } }),
            titleVisibility: .visible, presenting: pendingFile) { file in
                Button("Download") { onDownload(file); pendingFile = nil }
                Button("Cancel", role: .cancel) { pendingFile = nil }
            } message: { file in
                Text(file.name + " · " + (file.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Unknown size"))
            }
    }
}
