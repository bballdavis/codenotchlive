import SwiftUI
import UIKit

/// An error that wraps one the system threw, for the details.
protocol UnderlyingErrorCarrying {
    var underlyingError: Error? { get }
}

/// An error that writes its own line in the details.
protocol ReportDescribing {
    var reportDescription: String { get }
}

/// What went wrong, in full, for someone to read or paste into a bug report:
/// the app and the phone, what was being done, the message on screen, and
/// every error down the chain with its domain and code. Nothing secret: no
/// pairing codes, keys or readings.
enum ErrorReport {
    static func text(for error: Error, during action: String, shown message: String, now: Date = .now) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "CodeNotchLive \(version) (\(build)), iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(model)",
            now.ISO8601Format(),
            "While: \(action)",
            "Shown: \(message)",
        ]
        var next: Error? = error
        var depth = 0
        while let current = next, depth < 6 {
            lines.append((depth == 0 ? "Error: " : "Caused by: ") + describe(current))
            next = (current as? UnderlyingErrorCarrying)?.underlyingError
                ?? (current as NSError).userInfo[NSUnderlyingErrorKey] as? Error
            depth += 1
        }
        return lines.joined(separator: "\n")
    }

    /// A Swift error as its type and case; anything else as its domain, code
    /// and what it says about itself.
    static func describe(_ error: Error) -> String {
        if let own = error as? ReportDescribing { return own.reportDescription }
        let bridged = error as NSError
        if type(of: error) is NSError.Type {
            var text = "\(bridged.domain) \(bridged.code)"
            let extra = bridged.userInfo.filter { $0.key != NSUnderlyingErrorKey }
            if !extra.isEmpty {
                text += " " + extra.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            }
            return text
        }
        let name = String(describing: error).prefix { $0 != "(" }
        let type = String(reflecting: type(of: error))
        // A Swift error's domain is usually its type, already named.
        let domain = bridged.domain == type ? "code" : bridged.domain
        return "\(type).\(name) (\(domain) \(bridged.code))"
    }

    /// The hardware model, such as "iPhone18,1"; the Simulator names the one
    /// it stands in for.
    private static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated) Simulator"
        }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// The ⓘ beside an error: opens the details, ready to copy.
struct ErrorDetailsButton: View {
    let details: String
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "info.circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Error details")
        .sheet(isPresented: $showing) {
            ErrorDetailsSheet(details: details)
        }
    }
}

/// The error in full, in a monospaced block that can be selected, and a
/// button that copies all of it.
struct ErrorDetailsSheet: View {
    let details: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SheetHeader(title: "Error Details") { dismiss() }
                Text(details)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Button {
                    UIPasteboard.general.string = details
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy Details", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .sensoryFeedback(.success, trigger: copied)
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { DashboardBackdrop().ignoresSafeArea() }
        .foregroundStyle(Palette.textPrimary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
