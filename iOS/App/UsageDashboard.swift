import SwiftUI
import VisionKit

struct UsageDashboard: View {
    @Bindable var model: UsageModel
    @AppStorage("usageNotchEdge") private var notchEdge = UsageNotchEdge.top
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var showingPairing = false
    @State private var showingSettings = false
    @State private var pairFromSettings = false
    @State private var showingMacPicker = false
    @State private var pickMacFromSettings = false
    @State private var detailsVisible = true

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    if let snapshot = model.snapshot, !snapshot.providers.isEmpty {
                        dashboard(snapshot, size: geometry.size)
                            .background(alignment: notchEdge == .top ? .top : .bottom) {
                                let inset = notchEdge == .top ? geometry.safeAreaInsets.top : geometry.safeAreaInsets.bottom
                                UsageDashboardTheme.edge
                                    .frame(height: inset)
                                    .offset(y: notchEdge == .top ? -inset : inset)
                            }
                    } else {
                        waitingContent
                        settingsStrip
                    }
                }
            }
            .ignoresSafeArea(.container, edges: .horizontal)
            .background(UsageDashboardTheme.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: model.presentedSummary) { _, presented in
                if presented { detailsVisible = true }
            }
            .sheet(isPresented: $showingSettings, onDismiss: {
                if pairFromSettings {
                    pairFromSettings = false
                    showingPairing = true
                }
                if pickMacFromSettings {
                    pickMacFromSettings = false
                    showingMacPicker = true
                }
            }) {
                settings
            }
            .sheet(isPresented: $showingPairing) { PairingSheet(model: model) }
            .sheet(isPresented: $showingMacPicker) {
                NavigationStack {
                    Form { macChoices }
                        .navigationTitle("Choose a Mac")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingMacPicker = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $model.presentedSummary) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(model.snapshot?.server.name ?? model.connection?.name ?? "Usage rings")
                        .font(.headline)
                    if let summary = model.summary {
                        LiveRingCard(state: summary, stale: summary.updatedAt.addingTimeInterval(180) < .now)
                            .padding(14)
                            .background(.black, in: RoundedRectangle(cornerRadius: 22))
                    } else {
                        Text("Waiting for a reading from the Mac.").foregroundStyle(.secondary)
                    }
                    Button("View usage details") {
                        detailsVisible = true
                        model.presentedSummary = false
                    }
                    .buttonStyle(.bordered)
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .presentationDetents([.height(235)])
                .presentationDragIndicator(.visible)
            }
        }
        .tint(UsageDashboardTheme.accent)
    }

    private var waitingContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                if model.snapshot != nil {
                    ContentUnavailableView("No providers are reporting usage", systemImage: "chart.bar")
                } else if let connection = model.connection {
                    if connection.relayOrigin != nil {
                        ContentUnavailableView("Choose a Mac", systemImage: "laptopcomputer",
                                               description: Text("Select a Mac linked to this relay to see its rings."))
                        macChoices
                    } else {
                        ContentUnavailableView("Waiting for \(connection.name)", systemImage: "wifi",
                                               description: Text("Connect to the Mac’s network and refresh."))
                    }
                } else {
                    ContentUnavailableView("Pair CodeNotchLive", systemImage: "laptopcomputer.and.iphone",
                                           description: Text("Scan a code from your relay dashboard or Codenotch on your Mac."))
                    Button("Pair Device", systemImage: "qrcode.viewfinder") { showingPairing = true }
                        .buttonStyle(.borderedProminent)
                    Button("Try demo rings") {
                        detailsVisible = true
                        Task { await model.demo() }
                    }
                    .frame(minHeight: 44)
                }
                statusMessage
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .refreshable { await model.refresh(refreshProviders: true) }
    }

    private func dashboard(_ snapshot: UsageSnapshot, size: CGSize) -> some View {
        let selected = snapshot.providers.firstIndex { $0.id == model.selectedID } ?? 0
        let columns = UsageDashboardLayout.detailColumns(width: size.width, count: snapshot.providers.count,
                                                          accessibilitySize: dynamicType.isAccessibilitySize)
        let visible = UsageDashboardLayout.visibleRange(count: snapshot.providers.count, capacity: columns.count,
                                                        selected: selected)
        let notch = UsageNotch(providers: snapshot.providers, settings: snapshot.settings, selectedIndex: selected,
                               detailsVisible: detailsVisible, edge: notchEdge, width: size.width,
                               sessions: snapshot.sessions) { id in
            detailsVisible = snapshot.providers[selected].id != id || !detailsVisible
            model.selectedID = id
        }

        return VStack(spacing: 0) {
            if notchEdge == .top { notch }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 14) {
                        connectionRow(snapshot).id("usage-overview")
                        statusMessage
                        if detailsVisible {
                            PhoneProviderDetails(
                                providers: Array(snapshot.providers[visible]),
                                settings: snapshot.settings,
                                sessions: snapshot.sessions,
                                selectedID: snapshot.providers[selected].id,
                                columnWidth: columns.width,
                                compactHeight: columns.count > 1 && size.height < 700
                            )
                        }
                    }
                    .padding(.horizontal, UsageDashboardLayout.gutter)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .refreshable { await model.refresh(refreshProviders: true) }
                .onChange(of: model.selectedID) {
                    if detailsVisible { scroll.scrollTo("usage-overview", anchor: .top) }
                }
                .onChange(of: size) {
                    scroll.scrollTo("usage-overview", anchor: .top)
                }
            }
            settingsStrip
            if notchEdge == .bottom { notch }
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
        if let message = model.message {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("phone-link-status")
        }
    }

    private func connectionRow(_ snapshot: UsageSnapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let isStale = timeline.date.timeIntervalSince(snapshot.server.readingDate) >= 180
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(snapshot.server.name).fontWeight(.semibold)
                    Text("·").accessibilityHidden(true)
                    readingTime(snapshot, isStale: isStale)
                }
                VStack(spacing: 3) {
                    Text(snapshot.server.name).fontWeight(.semibold)
                    readingTime(snapshot, isStale: isStale)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func readingTime(_ snapshot: UsageSnapshot, isStale: Bool) -> some View {
        Group {
            if isStale {
                Text("Last reading \(snapshot.server.readingDate, style: .relative) ago")
            } else {
                Text("Updated \(snapshot.server.readingDate, style: .time)")
            }
        }
    }

    private var settingsStrip: some View {
        HStack(spacing: 12) {
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("usage-settings")
            Spacer(minLength: 0)
            if model.canStart || model.liveID != nil {
                liveActivityButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .background(UsageDashboardTheme.canvas)
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Notch position", selection: $notchEdge) {
                        ForEach(UsageNotchEdge.allCases, id: \.self) { edge in
                            Text(edge.title).tag(edge)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Notch position")
                }
                Section("Phone Link") {
                    if let connection = model.connection {
                        LabeledContent(connection.relayOrigin == nil ? "Mac" : "Relay", value: connection.name)
                        if connection.relayOrigin != nil {
                            Button("Choose a Mac", systemImage: "laptopcomputer") {
                                pickMacFromSettings = true
                                showingSettings = false
                                Task { await model.refresh() }
                            }
                        }
                    }
                    if model.connection != nil || model.snapshot != nil {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            Task { await model.refresh(refreshProviders: true) }
                        }
                    }
                    Button("Pair Device", systemImage: "qrcode.viewfinder") {
                        pairFromSettings = true
                        showingSettings = false
                    }
                    if model.connection != nil || model.snapshot != nil {
                        Button("Disconnect", systemImage: "link.badge.minus", role: .destructive) {
                            showingSettings = false
                            Task { await model.disconnect() }
                        }
                    }
                }
                if model.message != nil {
                    Section { statusMessage }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingSettings = false }
                }
            }
        }
    }

    @ViewBuilder
    private var macChoices: some View {
        if model.relaySources.isEmpty {
            Text("Link a Mac in the relay dashboard, then refresh.")
                .foregroundStyle(.secondary)
            Button("Refresh Macs", systemImage: "arrow.clockwise") {
                Task { await model.refresh() }
            }
            .disabled(model.isBusy)
        } else {
            ForEach(model.relaySources) { source in
                Button(source.name, systemImage: "laptopcomputer") {
                    Task {
                        await model.chooseMac(source)
                        if model.message == nil { showingMacPicker = false }
                    }
                }
                .disabled(model.isBusy)
            }
        }
    }

    private var liveActivityButton: some View {
        Button {
            Task { await model.toggleLiveActivity() }
        } label: {
            Label(model.liveID == nil ? "Start Live Activity" : "End Live Activity",
                  systemImage: model.liveID == nil ? "rectangle.topthird.inset.filled" : "stop.circle")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(UsageDashboardTheme.accent.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(UsageDashboardTheme.accent)
        .disabled(!model.canStart && model.liveID == nil)
    }
}

private struct PairingSheet: View {
    @Bindable var model: UsageModel
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Scan QR code", systemImage: "qrcode.viewfinder") { scanning = true }
                        .disabled(!DataScannerViewController.isSupported || !DataScannerViewController.isAvailable)
                    TextField("Pairing link", text: $link)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect") { submit(link) }
                        .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
                } footer: {
                    Text("For remote access, choose Add phone in your relay dashboard. For a direct connection, use Connect a Phone in Codenotch.")
                }
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle("Pair Device")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $scanning) {
                QRScanner { code in
                    scanning = false
                    submit(code)
                }
                .ignoresSafeArea()
            }
        }
    }

    private func submit(_ value: String) {
        Task {
            await model.pair(value)
            if model.connection != nil, model.message == nil { dismiss() }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var handled = false

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !handled else { return }
            for item in addedItems {
                guard case .barcode(let barcode) = item, let code = barcode.payloadStringValue,
                      (try? PhonePairingLink(code)) != nil || (try? RelayInvite(code)) != nil else { continue }
                handled = true
                dataScanner.stopScanning()
                onCode(code)
                return
            }
        }
    }
}
