import SwiftUI
import UniformTypeIdentifiers

struct Files: View {
    @EnvironmentObject var session: Session
    let channel: Int
    @State private var picking = false
    @State private var working = false
    @State private var download: URL?

    var body: some View {
        NavigationStack {
            List {
                if working { ProgressView("正在传输") }
                if let download { ShareLink(item: download) { Label("保存或分享 " + download.lastPathComponent, systemImage: "square.and.arrow.up") } }
                Section(session.directory) {
                    if session.directory != "/" {
                        Button("上一级") { session.list((session.directory as NSString).deletingLastPathComponent) }
                    }
                    ForEach(session.files, id: \.name) { file in
                        Button {
                            if file.folder {
                                session.list((session.directory as NSString).appendingPathComponent(file.name))
                            } else { transfer(file.name) }
                        } label: {
                            HStack {
                                Label(file.name, systemImage: file.folder ? "folder" : "arrow.down.doc")
                                Spacer()
                                if !file.folder { Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }.disabled(working)
            }
            .navigationTitle("频道文件")
            .toolbar {
                Button("刷新", systemImage: "arrow.clockwise") { session.list(session.directory) }
                Button("上传", systemImage: "square.and.arrow.up") { picking = true }.disabled(working)
            }
            .task(id: channel) { download = nil; session.list("/") }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    transfer(url.lastPathComponent, source: url)
                } catch { session.notice = error.localizedDescription }
            }
        }
    }
    func transfer(_ name: String, source: URL? = nil) {
        working = true
        Task {
            defer { working = false }
            do { download = try await session.transfer(name: name, source: source) }
            catch { session.notice = error.localizedDescription }
        }
    }
}
