import AppKit
import Foundation
import SwiftUI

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
            if !downloadRunner.active { downloadingModel = ""; modelsRevision += 1 }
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
        let digest = sha.lowercased()
        let item = HubSidecar(url: "https://huggingface.co/\(repo)/resolve/main/\(file.name)",
                              sha256: digest, size: size, repo: repo, file: file.name)
        modelTab = "Downloads"
        guard item.matches(digest) else { downloadNotice = "This file has an unsupported download path."; return }
        do {
            try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(item).write(to: modelsDirectory.appendingPathComponent(digest + ".json"), options: .atomic)
        } catch {
            downloadNotice = "Unable to save download information. Check free space and folder permissions."
            return
        }
        resumeDownload(digest)
    }

    func resumeDownload(_ sha: String) {
        guard !downloadRunner.active else { return }
        guard let item = HubSidecar.read(modelsDirectory, sha) else {
            downloadNotice = "The saved file details are missing or invalid. Select the file in Discover again."
            return
        }
        downloadNotice = ""
        downloadingModel = sha
        downloadRunner.run(["download", modelsDirectory.path, sha, String(item.size)], input: item.url)
        if !downloadRunner.active { downloadingModel = ""; downloadNotice = "Unable to start the download." }
    }

    private func discardPartial(_ sha: String) {
        guard HubSidecar.digest(sha), !downloadRunner.active else { return }
        let files = FileManager.default
        do {
            for suffix in [".partial", ".json"] {
                let item = modelsDirectory.appendingPathComponent(sha + suffix)
                guard files.fileExists(atPath: item.path) else { continue }
                let info = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else {
                    downloadNotice = "Only regular download files can be removed."
                    return
                }
                try files.trashItem(at: item, resultingItemURL: nil)
            }
            modelsRevision += 1
            downloadNotice = "Moved partial download to Trash."
        } catch { downloadNotice = "Could not move the download to Trash. Refresh to check the remaining files." }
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
            if !modelNotice.isEmpty { Text(modelNotice).foregroundStyle(.secondary) }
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
                                planningModel = path
                                hubPending = "installed"
                                hubRunner.run(["gguf-plan", path, String(ProcessInfo.processInfo.physicalMemory)])
                            }
                            .disabled(hubRunner.active)
                            Button("Use") {
                                runner.localModel = path
                                section = "Local"
                            }
                            if URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path == modelsDirectory.standardizedFileURL.path,
                               (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                                Button("Remove…", role: .destructive) { pendingModelRemoval = path }
                                    .confirmationDialog("Remove this downloaded model file?",
                                                        isPresented: Binding(get: { pendingModelRemoval == path },
                                                                             set: { _ in pendingModelRemoval = "" })) {
                                        Button("Remove file", role: .destructive) {
                                            do {
                                                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                                                if runner.localModel == path { runner.localModel = "" }
                                                modelNotice = "Model moved to Trash."
                                                modelsRevision += 1
                                            } catch { modelNotice = "Could not move the model to Trash." }
                                        }
                                    }
                            }
                        }.padding(8).obsidianPanel()
                        if hubPending.isEmpty && !hubRunner.output.isEmpty && path == planningModel {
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
                    Button("Pause") { downloadNotice = "Paused. Resume to continue from the saved bytes."; downloadRunner.stop() }
                }
                Spacer()
                if downloadRunner.active { ProgressView().controlSize(.small) }
            }
            let _ = modelsRevision
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: modelsDirectory.path)) ?? []
            if !downloadNotice.isEmpty { Text(downloadNotice).foregroundStyle(.secondary) }
            else if !downloadRunner.errorText.isEmpty { Text(downloadRunner.errorText).foregroundStyle(DesignTokens.error) }
            let partials = entries.filter { $0.hasSuffix(".partial") && HubSidecar.digest(String($0.dropLast(8))) }.sorted()
            let completed = entries.filter { $0.lowercased().hasSuffix(".gguf") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(partials, id: \.self) { name in
                        let sha = String(name.dropLast(8))
                        let item = HubSidecar.read(modelsDirectory, sha)
                        let running = downloadRunner.active && downloadingModel == sha
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: item?.file ?? name).lineLimit(1).truncationMode(.middle)
                                if let item {
                                    TimelineView(.periodic(from: .now, by: running ? 1 : 60)) { _ in
                                        let path = modelsDirectory.appendingPathComponent(name)
                                        let bytes = (try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                                        let ratio = min(1, Double(bytes) / Double(item.size))
                                        ProgressView(value: ratio).accessibilityLabel("Download progress")
                                        Text("\(item.repo) · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) · \(Int(100 * ratio))%")
                                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                } else { Text("Missing resume details. Choose this file in Discover again.").font(.caption) }
                            }
                            Spacer()
                            Button("Resume") { resumeDownload(sha) }.disabled(downloadRunner.active || item == nil)
                            Button("Remove…", role: .destructive) { pendingPartialRemoval = sha }
                                .disabled(downloadRunner.active)
                                .confirmationDialog("Move this partial download to Trash?", isPresented: Binding(
                                    get: { pendingPartialRemoval == sha }, set: { _ in pendingPartialRemoval = "" })) {
                                    Button("Move to Trash", role: .destructive) { discardPartial(sha) }
                                }
                        }.padding(10).obsidianPanel()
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
                    if !downloadRunner.active && partials.isEmpty && completed.isEmpty {
                        Text("No downloads yet.").foregroundColor(.secondary)
                    }
                }
            }
        }
        .onAppear { modelsRevision += 1 }
        .task(id: downloadingModel) {
            guard downloadRunner.active, !downloadingModel.isEmpty else { return }
            let partial = modelsDirectory.appendingPathComponent(downloadingModel + ".partial")
            while !Task.isCancelled && downloadRunner.active && !FileManager.default.fileExists(atPath: partial.path) {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if !Task.isCancelled { modelsRevision += 1 }
        }
    }
}
