import SwiftUI
import Foundation

struct DesktopFolder: Identifiable, Decodable, Equatable {
    let name, path: String
    var id: String { name }
}

struct DesktopFolders: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var reader = Runner()
    @ViewState private var name = ""
    let database: [String]
    let current: String
    let select: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Project folders").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: database[2] + " · This Mac").font(.headline)
            Text("Save up to 16 folders in private storage. Use one at a time. Saving a folder grants no tool permissions. Forget removes only the saved reference.")
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if current.isEmpty {
                Text("Choose a project folder from the tools menu to save it here.")
            } else {
                Text(verbatim: current).lineLimit(1).truncationMode(.middle).help(current)
                HStack {
                    TextField("Folder name", text: $name)
                    Button("Save current folder") { reader.run(database + ["location-save",name,current]) }
                        .disabled(name.isEmpty || name.utf8.count > 64 || reader.locations.contains { $0.path == current })
                }.disabled(reader.active)
            }
            Divider()
            if reader.active {
                ProgressView().controlSize(.small)
            } else if let error = reader.vaultIssue ?? (reader.errorText.isEmpty ? nil : reader.errorText) {
                Text(error).foregroundColor(DesignTokens.error)
            } else if reader.locations.isEmpty {
                Text("No folders saved for this project.").foregroundColor(.secondary)
            }
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(reader.locations) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: item.name).font(.headline)
                                Text(verbatim: item.path).font(.callout).lineLimit(1).truncationMode(.middle).help(item.path)
                            }
                            Spacer()
                            Button("Use") { reader.run(database + ["location-open",item.name,item.path]) }
                                .accessibilityLabel("Use " + item.name)
                            Button("Forget") { reader.run(database + ["location-forget",item.name,item.path]) }
                                .accessibilityLabel("Forget " + item.name)
                        }
                    }
                }
            }.disabled(reader.active)
            Button("Refresh") { reader.run(database + ["locations"]) }.disabled(reader.active)
        }.padding(22).frame(width: 550, height: 430)
        .onAppear { reader.run(database + ["locations"]) }
        .onDisappear { reader.stop() }
        .onChange(of: reader.openedLocation) { value in
            if let item = value { select(item.path); dismiss() }
        }
    }
}
