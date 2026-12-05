import SwiftUI

let WQ_BASE = "/private/var/mobile/Containers/Data/Application"

struct ContainerItem: Identifiable {
    let id = UUID()
    let path: String
    var uuid: String { (path as NSString).lastPathComponent }
}

struct FileItem: Identifiable {
    let id = UUID()
    let path: String
    let size: Int64
    let mtime: Date
    var name: String { (path as NSString).lastPathComponent }
}

struct ContentView: View {
    @State private var containers: [ContainerItem] = []
    @State private var loading = true
    @State private var group = ""
    @State private var err = ""

    var body: some View {
        NavigationStack {
            List {
                if !err.isEmpty {
                    Section("错误") { Text(err).font(.footnote).foregroundColor(.red) }
                }
                Section("容器 \(containers.count)") {
                    ForEach(containers) { c in
                        NavigationLink {
                            ContainerView(path: c.path, group: group)
                        } label: {
                            Text(c.uuid).font(.system(.footnote, design: .monospaced))
                        }
                    }
                }
            }
            .navigationTitle("Sandbox")
            .overlay { if loading { ProgressView("枚举容器…") } }
            .onAppear(perform: load)
        }
    }

    func load() {
        if let p = wq_auto_group() {
            group = String(cString: p)
        } else {
            err = "拿不到 App Group（签名 entitlement 缺失）"
            loading = false
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = (pathleak(WQ_BASE, 300000) as? [String]) ?? []
            DispatchQueue.main.async {
                containers = paths.map { ContainerItem(path: $0) }
                loading = false
                if containers.isEmpty { err = "pathleak 未返回任何容器" }
            }
        }
    }
}

struct ContainerView: View {
    let path: String
    let group: String

    @State private var files: [FileItem] = []
    @State private var loading = true
    @State private var handle: Int64 = -1
    @State private var linkPath = ""
    @State private var message = ""

    var body: some View {
        List {
            Section {
                Text((path as NSString).lastPathComponent)
                    .font(.system(.footnote, design: .monospaced))
                if !message.isEmpty { Text(message).font(.caption).foregroundColor(.orange) }
            }
            Section("Library/Caches · \(files.count)") {
                ForEach(files) { f in
                    NavigationLink {
                        FileView(file: f)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name).font(.system(.footnote, design: .monospaced)).lineLimit(1)
                            Text("\(f.mtime.formatted(date: .omitted, time: .standard))  \(byteStr(f.size))")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("缓存")
        .overlay { if loading { ProgressView() } }
        .onAppear(perform: open)
        .onDisappear(perform: close)
    }

    func open() {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            message = "组容器不可用"; loading = false; return
        }
        let lp = root.appendingPathComponent("Library/Caches").path
        linkPath = lp
        try? FileManager.default.createDirectory(atPath: (lp as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        handle = worse_query_part(path, group, 3, true)
        if handle <= 0 {
            message = "申请扩展失败 (\(handle)) \(errText())"
            loading = false
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var out: [FileItem] = []
            let fm = FileManager.default
            if let en = fm.enumerator(atPath: lp + "/Library/Caches") {
                var n = 0
                for case let rel as String in en {
                    n += 1; if n > 4000 { break }
                    let fp = lp + "/Library/Caches/" + rel
                    guard let a = try? fm.attributesOfItem(atPath: fp) else { continue }
                    if (a[.type] as? FileAttributeType) == .typeDirectory { continue }
                    let sz = (a[.size] as? NSNumber)?.int64Value ?? 0
                    let mt = (a[.modificationDate] as? Date) ?? Date.distantPast
                    out.append(FileItem(path: fp, size: sz, mtime: mt))
                }
            }
            out.sort { $0.mtime > $1.mtime }
            DispatchQueue.main.async {
                files = out
                loading = false
                if out.isEmpty { message = "该容器 Library/Caches 为空或不可读" }
            }
        }
    }

    func close() {
        try? FileManager.default.removeItem(atPath: linkPath)
        if handle > 0 { worse_query_release(handle) }
        handle = -1
    }
}

struct FileView: View {
    let file: FileItem
    @State private var text = ""
    @State private var saved = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(file.name).font(.system(.footnote, design: .monospaced))
                Text("\(file.mtime.formatted())  \(byteStr(file.size))")
                    .font(.caption).foregroundColor(.secondary)
                if !saved.isEmpty {
                    Text(saved).font(.caption).foregroundColor(.green)
                }
                Text(text).font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding()
        }
        .navigationTitle("内容")
        .toolbar {
            Button("导出") { export() }
        }
        .onAppear(perform: read)
    }

    func read() {
        guard let data = FileManager.default.contents(atPath: file.path) else {
            text = "(无法读取)"; return
        }
        let head = data.prefix(120_000)
        if let s = String(data: head, encoding: .utf8) {
            text = s
        } else {
            text = head.map { String(format: "%02x", $0) }.prefix(4000).joined()
        }
    }

    func export() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let name = file.name.isEmpty ? "export.bin" : file.name
        let dst = docs.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dst)
        do {
            try FileManager.default.copyItem(atPath: file.path, toPath: dst.path)
            saved = "已导出: \(dst.lastPathComponent)"
        } catch {
            saved = "导出失败: \(error.localizedDescription)"
        }
    }
}

func byteStr(_ n: Int64) -> String {
    if n > 1_048_576 { return String(format: "%.1f MB", Double(n) / 1_048_576) }
    if n > 1024 { return String(format: "%.0f KB", Double(n) / 1024) }
    return "\(n) B"
}

func errText() -> String {
    guard let p = wq_last_error() else { return "" }
    return String(cString: p)
}
