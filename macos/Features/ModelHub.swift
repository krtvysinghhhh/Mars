import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

extension Workspace {
    // MARK: - Model Hub

    var modelHubPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Models").font(DesignTokens.heading)
                Spacer()
                Picker("Section", selection: $modelTab) {
                    Text("Discover").tag("Discover")
                    Text("Installed").tag("Installed")
                    Text("Downloads").tag("Downloads")
                }.pickerStyle(.segmented).frame(width: 300)
            }
            if modelTab == "Discover" {
                discoverTab
            } else if modelTab == "Installed" {
                installedTab
            } else {
                downloadsTab
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: hubRunner.runSerial) { _ in
            guard !hubRunner.active else { return }
            switch hubPending {
            case "search":
                hubResults = (try? JSONDecoder().decode([HubSummary].self,
                    from: Data(hubRunner.output.utf8))) ?? []
            case "detail":
                hubDetail = try? JSONDecoder().decode(HubDetail.self, from: Data(hubRunner.output.utf8))
            case "compat":
                hubCompatText = hubRunner.output
            default: break
            }
            hubPending = ""
        }
        .onChange(of: downloadRunner.runSerial) { _ in
            if !downloadRunner.active { modelsRevision += 1 }
        }
    }

    var discoverTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Search Hugging Face models", text: $hubQuery)
                    .onSubmit { searchHub() }.accessibilityLabel("Search models")
                Button("Search") { searchHub() }.disabled(hubRunner.active)
                if hubRunner.active { ProgressView().controlSize(.small) }
            }
            if !hubRunner.errorText.isEmpty {
                Text(hubRunner.errorText).font(.caption).foregroundColor(DesignTokens.error)
            }
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(hubResults) { model in
                            Button { loadHubModel(model.id) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model.id).lineLimit(1)
                                        Text(model.pipeline ?? "").font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if let downloads = model.downloads {
                                        Text("\(downloads.formatted()) downloads").font(.caption).foregroundColor(.secondary)
                                    }
                                }.padding(.horizontal, 10).frame(minHeight: 40)
                                .background(hubDetail?.id == model.id ? DesignTokens.selected : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if hubResults.isEmpty && !hubRunner.active {
                            Text("Search for a model to see published metadata.").foregroundColor(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity)
                if let detail = hubDetail {
                    HubDetailView(detail: detail, memory: ProcessInfo.processInfo.physicalMemory,
                                  disk: ((try? FileManager.default.attributesOfFileSystem(forPath: home.path))?[.systemFreeSize] as? NSNumber)?.uint64Value,
                                  busy: downloadRunner.active,
                                  onDownload: { file in startDownload(file, detail: detail) })
                    .frame(width: 360)
                }
            }
        }
    }

    func searchHub() {
        hubPending = "search"
        hubRunner.run(["hub-search", hubQuery])
    }

    func loadHubModel(_ id: String) {
        hubPending = "detail"
        hubDetail = nil
        hubCompatText = ""
        hubRunner.run(["hub-model", id])
    }

    func checkCompat(_ file: HubFile) {
        guard let size = file.size else { return }
        let memory = ProcessInfo.processInfo.physicalMemory
        let available = (try? FileManager.default.attributesOfFileSystem(forPath: home.path))?[.systemFreeSize] as? NSNumber
        hubPending = "compat"
        hubRunner.run(["hub-compat", String(size), String(memory),
                       String(available?.uint64Value ?? 0), "4096"])
    }

    func startDownload(_ file: HubFile, detail: HubDetail) {
        guard let sha = file.sha256, sha.utf8.count == 64, sha.allSatisfy(\.isHexDigit),
              let size = file.size, size > 0, let repo = detail.id,
              !downloadRunner.active else { return }
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let url = "https://huggingface.co/\(repo)/resolve/main/\(file.name)"
        let sidecar: [String: Any] = ["url": url, "sha256": sha, "size": size,
                                      "repo": repo, "file": file.name]
        if let data = try? JSONSerialization.data(withJSONObject: sidecar) {
            try? data.write(to: modelsDirectory.appendingPathComponent("\(sha).json"), options: .atomic)
        }
        downloadProgress[file.name] = 0
        downloadRunner.run(["download", modelsDirectory.path, sha, String(size)], input: url)
        Task { @MainActor in
            while downloadRunner.active {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let partial = modelsDirectory.appendingPathComponent("\(sha).partial")
                if let attrs = try? FileManager.default.attributesOfItem(atPath: partial.path),
                   let bytes = attrs[.size] as? NSNumber {
                    downloadProgress[file.name] = min(1, Double(bytes.uint64Value) / Double(size))
                }
            }
        }
    }

    func resumeDownload(_ sha: String) {
        guard !downloadRunner.active,
              let data = try? Data(contentsOf: modelsDirectory.appendingPathComponent("\(sha).json")),
              let sidecar = try? JSONDecoder().decode(HubSidecar.self, from: data) else { return }
        downloadRunner.run(["download", modelsDirectory.path, sidecar.sha256,
                            String(sidecar.size)], input: sidecar.url)
    }

    func localModelPaths() -> [String] {
        var paths = Set<String>()
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: modelsDirectory.path) {
            for entry in entries where entry.lowercased().hasSuffix(".gguf") {
                paths.insert(modelsDirectory.appendingPathComponent(entry).path)
            }
        }
        for path in hubRunner.catalog?.models ?? [] { paths.insert(path) }
        return paths.sorted()
    }

    var installedTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Scan folder…") { hubRunner.chooseModelFolder() }
                Button("Refresh") { modelsRevision += 1 }
                Spacer()
                if hubRunner.active { ProgressView().controlSize(.small) }
            }
            let _ = modelsRevision
            let paths = localModelPaths()
            if paths.isEmpty {
                Text("No local GGUF models found. Download one from Discover or scan a folder.").foregroundColor(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(paths, id: \.self) { path in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text((path as NSString).lastPathComponent).lineLimit(1)
                                Text(path).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button("Plan") {
                                hubPending = "installed"
                                hubRunner.run(["gguf-plan", path, String(ProcessInfo.processInfo.physicalMemory)])
                            }
                            Button("Use") {
                                runner.localModel = path
                                section = "Local"
                            }
                            if path.hasPrefix(modelsDirectory.path + "/") {
                                Button("Remove…", role: .destructive) { pendingModelRemoval = path }
                                    .confirmationDialog("Remove this downloaded model file?",
                                                        isPresented: Binding(get: { pendingModelRemoval == path },
                                                                             set: { _ in pendingModelRemoval = "" })) {
                                        Button("Remove file", role: .destructive) {
                                            try? FileManager.default.removeItem(atPath: path)
                                            modelsRevision += 1
                                        }
                                    }
                            }
                        }.padding(8).obsidianPanel()
                        if hubPending.isEmpty && !hubRunner.output.isEmpty && path == paths.first {
                            Text(hubRunner.output).font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .onAppear { modelsRevision += 1 }
    }

    var downloadsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Refresh") { modelsRevision += 1 }
                if downloadRunner.active {
                    Button("Pause") { downloadRunner.stop() }
                }
                Spacer()
                if downloadRunner.active { ProgressView().controlSize(.small) }
            }
            let _ = modelsRevision
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: modelsDirectory.path)) ?? []
            let partials = entries.filter { $0.hasSuffix(".partial") }
            let completed = entries.filter { $0.lowercased().hasSuffix(".gguf") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(partials, id: \.self) { name in
                        let sha = String(name.dropLast(".partial".count))
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let progress = downloadProgress[sha] {
                                Text("\(Int(progress * 100))%")
                            }
                            Button("Resume") { resumeDownload(sha) }.disabled(downloadRunner.active)
                            Button("Delete…", role: .destructive) {
                                pendingPartialRemoval = sha
                            }
                            .confirmationDialog("Delete this partial download?", isPresented: Binding(
                                get: { pendingPartialRemoval == sha }, set: { _ in pendingPartialRemoval = "" })) {
                                Button("Delete partial file", role: .destructive) {
                                    try? FileManager.default.removeItem(at: modelsDirectory.appendingPathComponent(name))
                                    try? FileManager.default.removeItem(at: modelsDirectory.appendingPathComponent("\(sha).json"))
                                    modelsRevision += 1
                                }
                            }
                        }.padding(8).obsidianPanel()
                    }
                    ForEach(completed, id: \.self) { name in
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Use") {
                                runner.localModel = modelsDirectory.appendingPathComponent(name).path
                                section = "Local"
                            }
                        }.padding(8).obsidianPanel()
                    }
                    if partials.isEmpty && completed.isEmpty {
                        Text("No downloads yet.").foregroundColor(.secondary)
                    }
                }
            }
        }
        .onAppear { modelsRevision += 1 }
    }
}
