import SwiftUI

/// Device and session filters are independent, so e.g. a phone and a host can both be selected.
enum CaptureDeviceFilter: Hashable {
    case all, mac, phones, phone(String)

    func includes(_ session: CaptureSession) -> Bool {
        switch self {
        case .all: true
        case .mac: !session.isPhone
        case .phones: session.isPhone
        case .phone(let id): session.phoneDevice?.id == id
        }
    }
}

struct CaptureDeviceIndex {
    private var devices: [String: CapturePhoneDevice] = [:]
    private var counts: [CaptureDeviceFilter: Int] = [:]
    private var duplicateDetails: Set<String> = []

    init(sessions: [CaptureSession], allowed: [CapturePhoneDevice]) {
        // Source sessions are chronological. The latest recorded details survive removal
        // from the live allowlist; an authorized rename takes priority in the picker.
        counts[.all] = sessions.count
        for session in sessions {
            counts[session.isPhone ? .phones : .mac, default: 0] += 1
            if let device = session.phoneDevice {
                devices[device.id] = device
                counts[.phone(device.id), default: 0] += 1
            }
        }
        for device in allowed { devices[device.id] = device }
        var seen = Set<String>()
        for device in devices.values where !seen.insert(device.detail).inserted {
            duplicateDetails.insert(device.detail)
        }
    }

    var phones: [CapturePhoneDevice] {
        devices.values.sorted {
            let order = $0.detail.localizedStandardCompare($1.detail)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func title(_ filter: CaptureDeviceFilter) -> String {
        switch filter {
        case .all: return "全部设备"
        case .mac: return "Mac 会话"
        case .phones: return "手机会话"
        case .phone(let id):
            guard let detail = devices[id]?.detail else { return "所选设备暂无会话" }
            return duplicateDetails.contains(detail) ? "\(detail) · \(id.prefix(8))" : detail
        }
    }

    func count(_ filter: CaptureDeviceFilter) -> Int { counts[filter, default: 0] }
}

struct CaptureDeviceMenu: View {
    @Binding var selection: CaptureDeviceFilter
    let index: CaptureDeviceIndex

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                option(.all)
                option(.mac)
                option(.phones)
                let phones = index.phones
                if !phones.isEmpty {
                    Divider()
                    ForEach(phones) { device in option(.phone(device.id)) }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: selection == .all ? "square.grid.2x2" : selection == .mac ? "laptopcomputer" : "iphone")
                    Text(index.title(selection)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 2)
                    Text(index.count(selection).formatted()).monospacedDigit()
                }
                .foregroundStyle(selection == .all ? WorkspaceTheme.ink : WorkspaceTheme.accent)
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("按设备筛选")
            .accessibilityValue(index.title(selection))
            .help("按设备筛选 · " + index.title(selection))
            if selection != .all {
                Button { selection = .all } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(WorkspaceTheme.muted)
                    .help("显示全部设备")
                    .accessibilityLabel("显示全部设备")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private func option(_ filter: CaptureDeviceFilter) -> some View {
        let text = "\(index.title(filter))  (\(index.count(filter)))"
        return Button { selection = filter } label: {
            if selection == filter { Label(text, systemImage: "checkmark") }
            else { Text(text) }
        }
    }
}
