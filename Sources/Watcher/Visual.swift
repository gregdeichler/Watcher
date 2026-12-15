import SwiftUI
import WatcherCore
import Darwin

struct MacInfo: Sendable {
    private static func sys(_ key: String) -> String? {
        var bytes = [CChar](repeating: 0, count: 256), length = bytes.count
        guard sysctlbyname(key, &bytes, &length, nil, 0) == 0, length < bytes.count else { return nil }
        return String(cString: bytes)
    }
    private static func cores(_ key: String) -> Int? {
        var count: Int32 = 0, size = MemoryLayout<Int32>.size
        guard sysctlbyname(key, &count, &size, nil, 0) == 0, count > 0 else { return nil }
        return Int(count)
    }
    var name = "Mac"
    var id = sys("hw.model") ?? ""
    var chip = sys("machdep.cpu.brand_string") ?? "CPU"
    var ram = Int(ProcessInfo.processInfo.physicalMemory / 1073741824)
    var gpu: String?
    var cpu: String {
        if let p = Self.cores("hw.perflevel0.physicalcpu"), let e = Self.cores("hw.perflevel1.physicalcpu") {
            return "\(p)P + \(e)E"
        }
        return "\(Self.cores("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount) cores"
    }
    var symbol: String {
        if name.contains("Book") { return "laptopcomputer" }
        if name.contains("mini") { return "macmini" }
        if name.contains("Studio") { return "macstudio" }
        return "desktopcomputer"
    }
    static func read() -> MacInfo {
        var info = MacInfo()
        let job = Process(), output = Pipe()
        job.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        job.arguments = ["SPHardwareDataType","SPDisplaysDataType","-detailLevel","mini","-json","-timeout","5"]
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        do {
            try job.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            job.waitUntilExit()
            guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]] else { return info }
            if let name = fields["SPHardwareDataType"]?.first?["machine_name"] as? String { info.name = name }
            if let n = fields["SPDisplaysDataType"]?.first?["sppci_cores"] {
                info.gpu = "\(n) cores"
            }
        } catch {}
        return info
    }
}

struct MachineBanner: View {
    let mac: MacInfo
    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: mac.symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary).accessibilityHidden(true)
            Text(mac.name).font(.subheadline.weight(.semibold))
                .lineLimit(1).help(mac.id)
            Spacer(minLength: 8)
            Text(mac.chip)
            divider
            Text("\(mac.cpu) CPU")
            if let gpu = mac.gpu {
                divider
                Text("\(gpu) GPU")
            }
            divider
            Text("\(mac.ram) GB memory")
        }
        .font(.callout).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(([mac.name, mac.id, mac.chip, "\(mac.cpu) CPU"] + (mac.gpu.map { ["\($0) GPU"] } ?? []) + ["\(mac.ram) gigabytes memory"]).joined(separator: ", "))
    }
    private var divider: some View { Text("·").accessibilityHidden(true) }
}

struct Dial: View {
    let ratio: Double
    let tint: Color
    let value: String
    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.12), lineWidth: 6)
            Circle().trim(from: 0, to: CGFloat(max(0,min(1,ratio))))
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(value).font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.6).lineLimit(1).padding(5)
        }.frame(width: 60, height: 60).accessibilityLabel(value)
    }
}

struct RuntimePanel: View {
    @ObservedObject var model: Dashboard
    var body: some View {
        Panel {
            HStack {
                Heading(title: "Model inventory", symbol: "square.stack.3d.up.fill", tint: .teal)
                Spacer()
                Button("Configure…", action: model.configure)
            }
            if let items = model.models {
                host("Ollama", "127.0.0.1:11434", items.count)
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    status(item.name, true, nil)
                }
            }
            ForEach(model.inventory, id: \.host) { source in
                host(source.engine, source.host, source.models.count)
                ForEach(source.models.indices, id: \.self) { i in
                    let item = source.models[i]
                    status(item.name, item.loaded, item.bytes)
                }
            }
            if model.inventory.isEmpty && model.models == nil {
                Text(model.checkedModels ? "No model service answered. Choose a runtime address or check that its API is enabled." : "Checking model services…")
                    .foregroundStyle(.secondary)
            }
            if model.checkedModels && !model.extra.isEmpty && !model.inventory.contains(where: { $0.host == model.extra }) {
                Label("No model list from \(model.extra)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Text("Listed models may be on disk only. Loaded models may be idle. Request counts come from the selected log.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private func host(_ name: String, _ address: String, _ count: Int) -> some View {
        HStack {
            Text(name).fontWeight(.semibold)
            Text(address).font(.callout.monospaced()).foregroundStyle(.secondary)
            Spacer()
            Text("\(count) reported").foregroundStyle(.secondary)
        }.padding(.vertical, 3)
    }
    private func status(_ name: String, _ loaded: Bool?, _ size: UInt64?) -> some View {
        HStack {
            Image(systemName:"cube").foregroundStyle(.teal)
            Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let size { Text(ByteCountFormatter.string(fromByteCount: Int64(clamping:size), countStyle:.file) + " on disk").foregroundStyle(.secondary) }
            Text(loaded == nil ? "Listed" : (loaded == true ? "Loaded" : "Not loaded"))
                .font(.callout.weight(.medium)).padding(.vertical,4).padding(.horizontal,10)
                .background((loaded == true ? Color.teal : .secondary).opacity(0.14), in: Capsule())
        }
    }
}
