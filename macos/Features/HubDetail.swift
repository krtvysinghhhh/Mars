import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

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

struct HubSidecar: Decodable {
    let url, sha256: String
    let size: Int64
}

struct HubDetailView: View {
    let detail: HubDetail
    let compatText: String
    let busy: Bool
    var onCompat: (HubFile) -> Void
    var onDownload: (HubFile) -> Void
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
            if !compatText.isEmpty {
                Text(compatText).font(.caption).textSelection(.enabled)
            }
            Divider()
            Text("GGUF files").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(detail.files ?? []) { file in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name).lineLimit(1).truncationMode(.middle)
                                if let size = file.size {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            Button("Compatibility") { onCompat(file) }.disabled(file.size == nil)
                            Button("Download") { onDownload(file) }
                                .disabled(busy || file.sha256 == nil)
                        }.padding(6)
                    }
                }
            }
        }.padding(12).obsidianPanel()
    }
}
