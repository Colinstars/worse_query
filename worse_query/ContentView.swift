import SwiftUI

let WQ_BASE = "/private/var/mobile/Containers/Data/Application"

// 全局常驻链接：同一时刻只服务一个容器，切换时重建
final class Linker {
    static let shared = Linker()
    private var currentPath = ""
    private var handle: Int64 = -1
    private(set) var linkPath = ""
    private(set) var group = ""

    func prepare() -> String? {
        if let p = wq_auto_group() { group = String(cString: p) } else { return nil }
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        linkPath = root.appendingPathComponent("Library/Caches").path
        try? FileManager.default.createDirectory(atPath: (linkPath as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        return group
    }

    // 保证 link 指向 path，返回是否成功
    func ensure(_ path: String) -> Bool {
        if currentPath == path, handle > 0 { return true }
        drop()
        if group.isEmpty, prepare() == nil { return false }
        handle = worse_query_part(path, group, 3, true)
        if handle <= 0 { handle = -1; return false }
        currentPath = path
        return true
    }

    func drop() {
        if !linkPath.isEmpty { try? FileManager.default.removeItem(atPath: linkPath) }
        if handle > 0 { worse_query_release(handle) }
        handle = -1
        currentPath = ""
    }
}

var APP_MAP: [String: [String: String]] = {
    guard let u = Bundle.main.url(forResource: "appmap", withExtension: "json"),
          let d = try? Data(contentsOf: u),
          let m = try? JSONSerialization.jsonObject(with: d) as? [String: [String: String]]
    else { return [:] }
    return m
}()

struct ContainerItem: Identifiable {
    let id = UUID()
    let path: String
    var uuid: String { (path as NSString).lastPathComponent }
    var hint: String = ""
    var name: String {
        if let e = APP_MAP[path] {
            let n = e["name"] ?? ""
            return n.isEmpty ? (e["bid"] ?? "") : n
        }
        return ""
    }
    var bid: String { APP_MAP[path]?["bid"] ?? "" }
}

struct FileItem: Identifiable {
    let id = UUID()
    let path: String
    let size: Int64
    let mtime: Date
    var name: String { (path as NSString).lastPathComponent }
}

struct ContentView: View {
    @State private var items: [ContainerItem] = []
    @State private var loading = true
    @State private var err = ""

    var body: some View {
        NavigationStack {
            List {
                if !err.isEmpty {
                    Section("错误") { Text(err).font(.footnote).foregroundColor(.red) }
                }
                Section("容器 \(items.count)") {
                    ForEach(items) { c in
                        NavigationLink {
                            ContainerView(item: c)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name.isEmpty ? c.uuid : c.name).font(.system(size: 14, weight: .medium))
                                Text(c.bid.isEmpty ? c.uuid : c.bid)
                                    .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary).lineLimit(1)
                                if !c.hint.isEmpty {
                                    Text(c.hint).font(.caption2).foregroundColor(.gray).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Sandbox")
            .overlay { if loading { ProgressView("枚举中…") } }
            .onAppear(perform: load)
        }
    }

    func load() {
        guard Linker.shared.prepare() != nil else {
            err = "拿不到 App Group"; loading = false; return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = (pathleak(WQ_BASE, 300000) as? [String]) ?? []
            var out: [ContainerItem] = []
            let fm = FileManager.default
            for p in paths {
                var hint = ""
                if APP_MAP[p] == nil, Linker.shared.ensure(p) {
                    if let ls = try? fm.contentsOfDirectory(atPath: Linker.shared.linkPath + "/Library/Caches") {
                        hint = ls.filter { !$0.hasPrefix(".") }.prefix(3).joined(separator: " · ")
                    }
                }
                out.append(ContainerItem(path: p, hint: hint))
            }
            Linker.shared.drop()
            DispatchQueue.main.async {
                items = out.sorted { $0.hint > $1.hint }
                loading = false
                if out.isEmpty { err = "pathleak 无结果" }
            }
        }
    }
}

struct ContainerView: View {
    let item: ContainerItem
    @State private var files: [FileItem] = []
    @State private var loading = true
    @State private var message = ""

    var body: some View {
        List {
            Section {
                Text(item.uuid).font(.system(size: 11, design: .monospaced))
                if !message.isEmpty { Text(message).font(.caption).foregroundColor(.orange) }
            }
            Section("Library/Caches · \(files.count)") {
                ForEach(files) { f in
                    NavigationLink {
                        FileView(file: f, containerPath: item.path)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.name).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                            Text("\(f.mtime.formatted(date: .omitted, time: .standard))  \(byteStr(f.size))")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("缓存")
        .overlay { if loading { ProgressView() } }
        .task { await open() }
    }

    func open() async {
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: Linker.shared.ensure(item.path))
            }
        }
        guard ok else {
            message = "申请扩展失败 \(errText())"; loading = false; return
        }
        let lp = Linker.shared.linkPath
        let list: [FileItem] = await withCheckedContinuation { c in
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
                c.resume(returning: out)
            }
        }
        files = list
        loading = false
        if list.isEmpty { message = "该容器 Caches 为空或不可读" }
    }
}

struct FileView: View {
    let file: FileItem
    let containerPath: String
    @State private var text = ""
    @State private var saved = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(file.name).font(.system(size: 11, design: .monospaced))
                Text("\(file.mtime.formatted())  \(byteStr(file.size))")
                    .font(.caption).foregroundColor(.secondary)
                if !saved.isEmpty { Text(saved).font(.caption).foregroundColor(.green) }
                Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
            .padding()
        }
        .navigationTitle("内容")
        .toolbar { Button("导出") { export() } }
        .task { await read() }
    }

    func read() async {
        let ok = Linker.shared.ensure(containerPath)
        guard ok else { text = "(链接失效: \(errText()))"; return }
        let path = file.path
        let s: String = await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let data = FileManager.default.contents(atPath: path) else {
                    c.resume(returning: "(无法读取，可能被占用或权限不足)"); return
                }
                let head = data.prefix(120_000)
                if let str = String(data: head, encoding: .utf8) {
                    c.resume(returning: str)
                } else {
                    c.resume(returning: head.prefix(4000).map { String(format: "%02x", $0) }.joined())
                }
            }
        }
        text = s
    }

    func export() {
        guard Linker.shared.ensure(containerPath) else { saved = "链接失效"; return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dst = docs.appendingPathComponent(file.name.isEmpty ? "export.bin" : file.name)
        try? FileManager.default.removeItem(at: dst)
        do {
            try FileManager.default.copyItem(atPath: file.path, toPath: dst.path)
            saved = "已导出 \(dst.lastPathComponent) (\(byteStr(file.size)))"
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
