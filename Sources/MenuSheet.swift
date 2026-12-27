import ActivityKit
import SwiftUI
import UIKit
import WebKit
import WidgetKit

/// Native bottom sheet opened from the bottom-right menu button.
/// Combines Share Queue, Widget refresh rate, Lock Screen meme Live Activity toggle, and Send Feedback.
struct MenuSheet: View {
    let webView: WKWebView?

    init(webView: WKWebView?) {
        self.webView = webView
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var resolverURL: String = ShareQueue.shared.config.resolverEndpointURL
    @State private var sharerName: String = SharerName.current ?? ""
    @State private var refreshRate: WidgetRefreshInterval = WidgetSharedStore.shared.widgetRefreshInterval
    @State private var liveActivityEnabled: Bool = false
    @State private var activitiesAuthorized: Bool = true
    @State private var liveActivityBusy: Bool = false
    @State private var liveActivityError: String?
    @State private var completedExpanded: Bool = false

    private var queue = ShareQueue.shared

    var body: some View {
        NavigationStack {
            List {
                if NativeSettings.shared.useNativeFeed { designSection }
                shareQueueSection
                linkResolverSection
                sharerNameSection
                widgetSection
                lockScreenSection
                moreSection
            }
            .animation(.easeInOut(duration: 0.22), value: queue.items.map { "\($0.id.uuidString)-\($0.status.rawValue)" })
            .animation(.easeInOut(duration: 0.2), value: completedExpanded)
            .navigationTitle("tyDB")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("closeQueueButton")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onAppear {
            syncLiveActivityState()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                syncLiveActivityState()
            }
        }
    }

    // MARK: - Design (Swift v1: which chrome draws the native feed)

    private var designSection: some View {
        @Bindable var settings = NativeSettings.shared
        return Section("Design") {
            Picker("Design", selection: $settings.chromeStyle) {
                Text("Faithful").tag(ChromeStyle.faithful)
                Text("Native").tag(ChromeStyle.native)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("chromeStylePicker")
        }
    }

    // MARK: - Section 1: Share Queue

    private var shareQueueSection: some View {
        let active = queue.activeItems
        let completed = queue.completedItems

        return Section {
            if active.isEmpty {
                Text(
                    completed.isEmpty
                        ? "No shared items yet. Share any image, video, or link to tyDB from the iOS share sheet."
                        : "No active uploads"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("shareQueueActiveEmptyState")
            } else {
                ForEach(active) { item in
                    shareQueueRow(item)
                }
                .onDelete { offsets in
                    let ids = offsets.map { active[$0].id }
                    withAnimation {
                        for id in ids { queue.remove(id: id) }
                    }
                }
            }

            if !completed.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        completedExpanded.toggle()
                    }
                } label: {
                    HStack {
                        Text("Completed (\(completed.count))")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(completedExpanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("completedDisclosureButton")

                if completedExpanded {
                    ForEach(completed) { item in
                        shareQueueRow(item)
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { completed[$0].id }
                        withAnimation {
                            for id in ids { queue.remove(id: id) }
                        }
                    }

                    Button("Clear Completed Items", role: .destructive) {
                        withAnimation {
                            queue.clearCompleted()
                            completedExpanded = false
                        }
                    }
                    .accessibilityIdentifier("clearCompletedButton")
                }
            }
        } header: {
            HStack {
                Text(active.isEmpty ? "Share Queue" : "Share Queue (\(active.count))")
                Spacer()
                if !queue.items.isEmpty {
                    Button("Retry All") {
                        Task { await queue.processPending(retryLinkOnly: true) }
                    }
                    .font(.caption)
                    .accessibilityIdentifier("retryQueueButton")
                }
            }
        }
    }

    private func shareQueueRow(_ item: ShareItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text(item.status.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(statusColor(item.status).opacity(0.2), in: Capsule())
                    .foregroundStyle(statusColor(item.status))
                    .accessibilityIdentifier("status-\(item.title)")
            }
            if let detail = item.statusDetail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if item.status == .unconfirmed {
                Button("Send again") {
                    Task { await queue.sendAgain(id: item.id) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
                .accessibilityIdentifier("sendAgain-\(item.title)")
            }
        }
        .padding(.vertical, 2)
    }

    private var linkResolverSection: some View {
        Section {
            TextField("Custom Link Resolver URL (optional)", text: $resolverURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .accessibilityIdentifier("resolverURLField")
            Button("Save & Retry Queue") {
                var updated = queue.config
                updated.resolverEndpointURL = resolverURL.trimmingCharacters(in: .whitespacesAndNewlines)
                queue.saveConfig(updated)
                Task { await queue.processPending(retryLinkOnly: true) }
            }
            .accessibilityIdentifier("saveDestinationButton")
        } header: {
            Text("Link Resolver")
        } footer: {
            Text("Shared links resolve media automatically and fall back to posting the plain link (not imported by Discord) if resolving fails. Leave blank to use the built-in resolver.")
        }
    }

    private var sharerNameSection: some View {
        Section {
            TextField("Your name (optional)", text: $sharerName)
                .textContentType(.givenName)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .accessibilityIdentifier("sharerNameMenuField")
                .onChange(of: sharerName) { _, newValue in
                    if newValue.count > SharerName.maxLength { sharerName = String(newValue.prefix(SharerName.maxLength)) }
                    SharerName.save(sharerName)
                    UserDefaults.standard.set(true, forKey: SharerNamePrompt.askedKey)
                }
        } header: {
            Text("Shared By")
        } footer: {
            Text("Added to the Discord post when you share something, so we know who sent it. Only for logging and not linked to memes in tyDB. Clear it to share without a name.")
        }
    }

    // MARK: - Section 2: Widget

    private var widgetSection: some View {
        Section {
            Picker("Refresh Rate", selection: $refreshRate) {
                ForEach(WidgetRefreshInterval.allCases) { rate in
                    Text(rate.label).tag(rate)
                }
            }
            .accessibilityIdentifier("widgetRefreshRatePicker")
            .onChange(of: refreshRate) { _, newRate in
                WidgetSharedStore.shared.widgetRefreshInterval = newRate
                WidgetCenter.shared.reloadTimelines(ofKind: "tyDBMemeWidget")
            }
        } header: {
            Text("Widget")
        } footer: {
            Text("iOS manages exact WidgetKit timing. Fast intervals (30 sec / 1 min) cycle through a cached batch of memes between refreshes and may be throttled by iOS under Low Power Mode or heavy budget use.")
        }
    }

    // MARK: - Section 3: Lock Screen Live Activity

    private var lockScreenSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { activitiesAuthorized && liveActivityEnabled },
                set: { newValue in
                    handleLiveActivityToggle(newValue)
                }
            )) {
                HStack(spacing: 8) {
                    Text("Meme Live Activity")
                    if liveActivityBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(!activitiesAuthorized || liveActivityBusy)
            .accessibilityIdentifier("memeLiveActivityToggle")

            if !activitiesAuthorized {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Live Activities are turned off for tyDB in iOS Settings.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("openLiveActivitySettingsButton")
                }
                .padding(.vertical, 2)
            } else if let liveActivityError {
                Text(liveActivityError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Lock Screen")
        } footer: {
            if activitiesAuthorized {
                Text("Shows a meme on your Lock Screen and Dynamic Island. Tap Reroll anytime to swap—iOS requires a push server for automatic background updates.")
            }
        }
    }

    // MARK: - Section 4: More

    private var moreSection: some View {
        Section {
            Button {
                let targetWebView = webView
                dismiss()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    Feedback.offer(webView: targetWebView)
                }
            } label: {
                Label("Send Feedback", systemImage: "exclamationmark.bubble")
            }
            .accessibilityIdentifier("sendFeedbackButton")
        } header: {
            Text("More")
        }
    }

    // MARK: - Helpers

    private func syncLiveActivityState() {
        let authorized = MemeLiveActivityManager.shared.areActivitiesEnabled
        activitiesAuthorized = authorized
        if authorized {
            liveActivityEnabled = WidgetSharedStore.shared.memeLiveActivityEnabled
        } else {
            liveActivityEnabled = false
        }
    }

    private func handleLiveActivityToggle(_ enabled: Bool) {
        liveActivityError = nil
        let authorized = MemeLiveActivityManager.shared.areActivitiesEnabled
        activitiesAuthorized = authorized
        guard authorized else {
            liveActivityEnabled = false
            return
        }

        if enabled {
            liveActivityEnabled = true
            liveActivityBusy = true
            WidgetSharedStore.shared.memeLiveActivityEnabled = true
            Task { @MainActor in
                defer { liveActivityBusy = false }
                do {
                    let started = try await MemeLiveActivityManager.shared.startRandomMeme()
                    if !started {
                        activitiesAuthorized = false
                        liveActivityEnabled = false
                        WidgetSharedStore.shared.memeLiveActivityEnabled = false
                    }
                } catch {
                    liveActivityEnabled = false
                    WidgetSharedStore.shared.memeLiveActivityEnabled = false
                    liveActivityError = "Couldn't start Live Activity: \(error.localizedDescription)"
                }
            }
        } else {
            liveActivityEnabled = false
            liveActivityBusy = true
            WidgetSharedStore.shared.memeLiveActivityEnabled = false
            Task { @MainActor in
                defer { liveActivityBusy = false }
                await MemeLiveActivityManager.shared.stopAll()
            }
        }
    }

    private func statusColor(_ status: ShareItem.Status) -> Color {
        switch status {
        case .uploaded: return .green
        case .uploading, .downloading, .queued: return .blue
        case .waitingForDestination, .needsResolver, .linkOnly: return .orange
        case .failed: return .red
        case .unconfirmed: return .yellow
        }
    }
}
