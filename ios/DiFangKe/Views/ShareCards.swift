import SwiftUI
import UIKit
import Photos
import CoreLocation
import MapKit

private struct DFKAutoSelectingTextView: UIViewRepresentable {
    @Binding var text: String
    let selectionRequest: UUID

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.font = .preferredFont(forTextStyle: .body)
        textView.delegate = context.coordinator
        // Same input box as every multiline field (DFKInputFieldStyle).
        textView.backgroundColor = .tertiarySystemFill
        textView.layer.cornerRadius = DFKInputFieldStyle.cornerRadius
        textView.layer.cornerCurve = .continuous
        textView.clipsToBounds = true
        textView.textContainerInset = UIEdgeInsets(
            top: DFKInputFieldStyle.verticalPadding,
            left: DFKInputFieldStyle.horizontalPadding,
            bottom: DFKInputFieldStyle.verticalPadding,
            right: DFKInputFieldStyle.horizontalPadding
        )
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = true
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        // Never overwrite text while an input method is composing.
        if textView.markedTextRange == nil, textView.text != text {
            textView.text = text
        }
        guard context.coordinator.lastSelectionRequest != selectionRequest else { return }
        context.coordinator.lastSelectionRequest = selectionRequest

        DispatchQueue.main.async {
            textView.becomeFirstResponder()
            textView.selectedTextRange = textView.textRange(
                from: textView.beginningOfDocument,
                to: textView.endOfDocument
            )
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        @Binding var text: String
        var lastSelectionRequest: UUID?

        init(text: Binding<String>) {
            _text = text
        }

        func textViewDidChange(_ textView: UITextView) {
            text = textView.text
        }
    }
}

struct ShareCardQRCode: View {
    let scale: CGFloat
    let dark: Bool
    private func s(_ value: CGFloat) -> CGFloat { value * scale }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: s(16))
                .fill(Color.white.opacity(0.98))
            if let image = UIImage(named: "ShareQRCode") {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .padding(s(9))
            } else {
                Image("ShareQRCode")
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .padding(s(9))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: s(16))
                .stroke(Color.black.opacity(0.08), lineWidth: max(1, s(1)))
        )
        .shadow(color: .black.opacity(dark ? 0.24 : 0.10), radius: s(10), x: 0, y: s(4))
    }
}

enum DFKShareCardTheme: String, CaseIterable, Identifiable {
    case light
    case dark
    case journal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "浅色"
        case .dark: return "深色"
        case .journal: return "手账"
        }
    }

    var background: Color {
        switch self {
        case .light: return Color(red: 0.97, green: 0.97, blue: 0.95)
        case .dark: return Color(red: 0.07, green: 0.08, blue: 0.09)
        case .journal: return Color(red: 0.98, green: 0.95, blue: 0.88)
        }
    }

    var foreground: Color {
        switch self {
        case .dark: return .white
        default: return Color(red: 0.12, green: 0.12, blue: 0.11)
        }
    }

    var secondary: Color {
        switch self {
        case .dark: return .white.opacity(0.68)
        default: return Color(red: 0.36, green: 0.36, blue: 0.34)
        }
    }

    var card: Color {
        switch self {
        case .dark: return .white.opacity(0.09)
        case .journal: return .white.opacity(0.58)
        default: return .white.opacity(0.72)
        }
    }

    var accent: Color {
        switch self {
        case .light: return Color.dfkAccent
        case .dark: return Color(red: 0.55, green: 0.78, blue: 1.0)
        case .journal: return Color(red: 0.66, green: 0.42, blue: 0.24)
        }
    }
}

enum DFKShareCardKind {
    case moment
    case timeline
    case stats
}

struct DFKShareCardPayload: Identifiable {
    var id = UUID()
    var version = UUID()
    var kind: DFKShareCardKind
    var title: String
    var subtitle: String
    var rangeText: String
    var locationText: String? = nil
    var heroImage: UIImage?
    var heroImages: [UIImage] = []
    /// Library IDs of `heroImages`, index for index, when known.
    var heroImageAssetIDs: [String] = []
    /// Every photo of the period, for drawing a new random set.
    var photoAssetPool: [String] = []
    /// Where each photo was taken, by library ID.
    var photoCaptionsByAssetID: [String: String] = [:]
    var backgroundMapImage: UIImage?
    var backgroundMapLightImage: UIImage?
    var backgroundMapDarkImage: UIImage?
    var contentMapImage: UIImage?
    var contentMapLightImage: UIImage?
    var contentMapDarkImage: UIImage?
    /// Portrait map for the map templates, drawn like the content map.
    var templateTallMapImage: UIImage?
    var templateWideMapImage: UIImage?
    var coordinates: [CLLocationCoordinate2D] = []
    // Keep the raw map inputs so place toggles can filter pins without deleting transport overlays.
    var mapFootprints: [Footprint] = []
    var mapTransports: [TransportRecord] = []
    var mapActivities: [ActivityType] = []
    /// Value copies of `mapFootprints` by ID, built with the payload, so the
    /// templates never walk the model objects while rendering.
    var mapFootprintSnapshots: [UUID: DFKShareFootprintSnapshot] = [:]
    /// Normalized trace for `DFKShareMapFallbackView`, precomputed from
    /// `coordinates` off main when available; nil means not precomputed.
    var mapFallbackPoints: [CGPoint]?
    var isTripShare: Bool = false
    var tripTemplate: DFKTripShareTemplate = .ticket
    /// Set for a trip still ahead: it is shared with the plan templates.
    var tripPlan: DFKTripPlanShare?
    var tripPlanTemplate: DFKTripPlanShareTemplate = .itinerary
    /// The day the single-day plan templates show.
    var tripPlanDayIndex = 0
    /// Bumped each time a plan map finishes drawing in the background.
    var tripPlanMapRevision = 0
    var footprintTemplate: DFKFootprintShareTemplate = .dial
    var reviewTemplate: DFKReviewShareTemplate = .wrapped
    var tripSummary: DFKTripShareSummary?
    /// Draws a new random set of trip photos for every template.
    var tripPhotoShuffler: (@MainActor (DFKTripShareSummary) async -> DFKTripShareSummary)?
    var entries: [DFKShareEntry] = []
    var stats: [DFKShareStatEntry] = []
    var placeRankings: [DFKShareRankingEntry] = []
    var activityRankings: [DFKShareRankingEntry] = []
    var transportRankings: [DFKShareRankingEntry] = []
    var reviewRhythmValues: [Int] = []
    var reviewRhythmStartText: String?
    var reviewRhythmEndText: String?
    var reviewMemoryReason: String?
    var reviewMemoryTitle: String?
    var reviewMemoryDetail: String?
    var reviewMemories: [DFKShareReviewMemory] = []
    var summary: String?
    var isLoading: Bool = false
    static let defaultBrandName = "地方客"
    var brandName = Self.defaultBrandName
    var brandSlogan = AppConfig.shared.randomShareBrandSlogan()
}

/// The footprint fields share payloads and templates read, copied once on the
/// model's actor so grouping, sorting and text work can run off main.
struct DFKShareFootprintSnapshot: Sendable {
    let footprintID: UUID
    let startTime: Date
    let endTime: Date
    let duration: TimeInterval
    let latitudes: [Double]
    let longitudes: [Double]
    let address: String?
    let reason: String?
    let placeID: UUID?
    let countryCode: String?
    let countryName: String?
    let cityName: String?
    let photoAssetIDs: [String]
    let activityName: String?
    let activityIcon: String?
    let activityColor: Color?

    init(footprint: Footprint, activities: [ActivityType]) {
        let activity = footprint.getActivityType(from: activities)
        footprintID = footprint.footprintID
        startTime = footprint.startTime
        endTime = footprint.endTime
        duration = footprint.duration
        latitudes = footprint.latitudeArray
        longitudes = footprint.longitudeArray
        address = footprint.address
        reason = footprint.reason
        placeID = footprint.placeID
        countryCode = footprint.countryCode
        countryName = footprint.countryName
        cityName = footprint.cityName
        photoAssetIDs = footprint.photoAssetIDs
        activityName = activity?.name
        activityIcon = activity?.icon
        activityColor = activity?.color
    }

    // Same arithmetic as `Footprint.latitude` / `longitude` / `coordinates`.
    var latitude: Double {
        guard !latitudes.isEmpty else { return 0 }
        return latitudes.reduce(0, +) / Double(latitudes.count)
    }

    var longitude: Double {
        guard !longitudes.isEmpty else { return 0 }
        return longitudes.reduce(0, +) / Double(longitudes.count)
    }

    var coordinates: [CLLocationCoordinate2D] {
        zip(latitudes, longitudes).map { CLLocationCoordinate2D(latitude: $0, longitude: $1) }
    }
}

struct DFKShareReviewMemory: Identifiable {
    let id: String
    var reason: String
    var title: String
    var detail: String
    var image: UIImage?
    /// More photos of the same moment, so a card is not one picture each.
    var extraImages: [UIImage] = []
    var photoAssetIDs: [String] = []
}

struct DFKShareEntry: Identifiable {
    let id = UUID()
    var time: String
    var title: String
    var detail: String?
    var tag: String?
    var activityIcon: String?
    var activityColor: Color?
    var coordinate: CLLocationCoordinate2D?
    var count: Int = 1
    var mergeText: String?
    var isIncluded: Bool = true
    var dayDividerText: String?
    var footprintIDs: [UUID] = []
}

struct DFKShareStatEntry: Identifiable {
    let id = UUID()
    var label: String
    var value: String
    var detail: String?
}

struct DFKShareRankingEntry: Identifiable {
    let id = UUID()
    var title: String
    var detail: String?
    var value: String
    var icon: String
    var color: Color
    var fraction: Double? = nil
}

/// The sheet item identifies the presentation; the binding supplies subsequent
/// asynchronous media updates for that same presentation.
struct DFKShareCardSheet: View {
    @Binding var payload: DFKShareCardPayload?

    var body: some View {
        if let payload {
            DFKShareCardPreviewView(payload: payload)
                .id(payload.version)
        }
    }
}

struct DFKShareCardPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let payload: DFKShareCardPayload

    @State private var editablePayload: DFKShareCardPayload
    @State private var selectedTheme: DFKShareCardTheme = .light
    /// One image, or a long itinerary split into several.
    @State private var renderedImageURLs: [URL] = []
    @State private var isRendering = false
    @State private var showingShareSheet = false
    @State private var previewZoom: CGFloat = 1
    @State private var hasInitializedPreviewZoom = false
    @GestureState private var magnificationGesture: CGFloat = 1
    @State private var editingText = ""
    @State private var editingCommit: ((String) -> Void)?
    @State private var showingTextEditor = false
    @State private var timelineTitleWasEdited = false
    @State private var isGeneratingShareTitle = false
    @State private var editingSelectionRequest = UUID()
    @AppStorage("isAiAssistantEnabled") private var isAiAssistantEnabled = false
    @State private var showingAINotEnabledAlert = false
    @State private var pendingShareTitleGeneration: Bool?
    @State private var hasRequestedAutomaticShareTitle = false
    @State private var isShareTitleBreathing = false
    @State private var mapRefreshRequest = UUID()
    @State private var visibleTemplate: DFKShareTemplate?
    @State private var isShufflingPhotos = false
    /// Photos reshuffled for one template only; the others keep theirs.
    @State private var photoPayloadByTemplate: [DFKShareTemplate: DFKShareCardPayload] = [:]
    /// Plain-text plan being shared, for pasting into a chat.
    @State private var sharedPlanText: String?

    init(payload: DFKShareCardPayload) {
        self.payload = payload
        _editablePayload = State(initialValue: payload)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let availableWidth = max(1, proxy.size.width - 28)
                    let availableHeight = max(1, proxy.size.height - 12)

                    ZStack(alignment: .top) {
                        Color(uiColor: .secondarySystemBackground)
                        if editablePayload.isLoading {
                            ProgressView("正在生成分享卡片...")
                                .controlSize(.large)
                                .foregroundStyle(.secondary)
                        } else if editablePayload.usesTemplates {
                            templatePager(
                                availableSize: CGSize(width: availableWidth, height: availableHeight)
                            )
                        } else {
                            zoomableCardPreview(
                                editablePayload,
                                availableSize: CGSize(width: availableWidth, height: availableHeight)
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        photoShuffleButton
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground))

                VStack(spacing: 12) {
                    titleEditorRow
                    templatePicker
                    planDayPicker
                    shareItemPicker
                    if !editablePayload.usesTemplates {

                        Picker("主题", selection: $selectedTheme) {
                            ForEach(DFKShareCardTheme.allCases) { theme in
                                Text(theme.title).tag(theme)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 10) {
                        if let plan = editablePayload.tripPlan, !editablePayload.isLoading {
                            Button {
                                sharedPlanText = planText(plan)
                            } label: {
                                Label("文字版", systemImage: "text.alignleft")
                                    .font(.headline)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .accessibilityHint("以文字分享这份行程，可直接粘贴到聊天里")
                        }
                        Button {
                            renderAndShare()
                        } label: {
                            Label(isRendering ? "生成中..." : "分享给朋友", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .dfkPrimaryActionButtonStyle()
                        .disabled(isRendering || editablePayload.isLoading)
                    }

                }
                .padding(16)
                .background(.bar)
            }
            .navigationTitle("分享预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").dfkToolbarDismissIcon()
                    }
                }
            }
            .sheet(isPresented: $showingShareSheet) {
                if !renderedImageURLs.isEmpty {
                    ActivityView(activityItems: renderedImageURLs)
                }
            }
            .sheet(isPresented: Binding(
                get: { sharedPlanText != nil },
                set: { if !$0 { sharedPlanText = nil } }
            )) {
                if let sharedPlanText {
                    ActivityView(activityItems: [sharedPlanText])
                }
            }
            .sheet(isPresented: $showingTextEditor) {
                NavigationStack {
                    VStack(spacing: 12) {
                        DFKAutoSelectingTextView(
                            text: $editingText,
                            selectionRequest: editingSelectionRequest
                        )
                            .padding(.horizontal, 12)
                            .frame(height: 92)

                        HStack {
                            Spacer()
                            Button {
                                generateShareTitle()
                            } label: {
                                Label(isGeneratingShareTitle ? "生成中..." : "AI 生成", systemImage: "sparkles")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isGeneratingShareTitle)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .navigationTitle("修改文字")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") {
                                editingCommit = nil
                                showingTextEditor = false
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                let trimmed = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                editingCommit?(trimmed)
                                editingCommit = nil
                                showingTextEditor = false
                            }
                        }
                    }
                }
                .presentationDetents([.height(270)])
            }
            .alert("开启 AI 智能助手", isPresented: $showingAINotEnabledAlert) {
                Button("立刻开启") {
                    isAiAssistantEnabled = true
                    let applyDirectlyToPreview = pendingShareTitleGeneration ?? true
                    pendingShareTitleGeneration = nil
                    generateShareTitle(applyDirectlyToPreview: applyDirectlyToPreview)
                }
                Button("暂时不用", role: .cancel) {
                    pendingShareTitleGeneration = nil
                }
            } message: {
                Text("请先在设置中开启 AI 智能辅助，才能生成分享标题。")
            }
            .onChange(of: payload.tripPlanMapRevision) { _, _ in
                mergePlanMaps()
            }
            .onChange(of: payload.version) { _, _ in
                editablePayload = payload
                photoPayloadByTemplate = [:]
                timelineTitleWasEdited = false
                requestAutomaticShareTitleIfNeeded()
            }
            .onAppear {
                requestAutomaticShareTitleIfNeeded()
            }
        }
    }

    @ViewBuilder
    private var titleEditorRow: some View {
        if !editablePayload.isLoading {
            HStack(spacing: 12) {
                Button {
                    beginEditing(editablePayload.title) { newText in
                        timelineTitleWasEdited = true
                        editablePayload.title = newText
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("标题")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(editablePayload.title.isEmpty ? "修改标题" : editablePayload.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .opacity(isGeneratingShareTitle && isShareTitleBreathing ? 0.42 : 1)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    generateShareTitle(applyDirectlyToPreview: true)
                } label: {
                    if isGeneratingShareTitle {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.dfkAccent)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.dfkAccent)
                    }
                }
                .disabled(isGeneratingShareTitle)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    @ViewBuilder
    private var templatePicker: some View {
        if editablePayload.usesTemplates,
           !editablePayload.isLoading {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(editablePayload.shareTemplates) { template in
                            templateThumbnail(template)
                                .id(template)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onChange(of: editablePayload.template) { _, template in
                    withAnimation { proxy.scrollTo(template, anchor: .center) }
                }
            }
        }
    }

    /// The single-day plan cards show the day picked here.
    @ViewBuilder
    private var planDayPicker: some View {
        if case .tripPlan(let template) = editablePayload.template,
           template.isSingleDay,
           let plan = editablePayload.tripPlan,
           plan.days.count > 1,
           !editablePayload.isLoading {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(plan.days) { day in
                            let isSelected = day.index == editablePayload.tripPlanDayIndex
                            Button {
                                editablePayload.tripPlanDayIndex = day.index
                            } label: {
                                Text(plan.dayChipText(day))
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(isSelected ? Color.dfkAccent : Color.secondary)
                            .id(day.index)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onAppear { proxy.scrollTo(editablePayload.tripPlanDayIndex, anchor: .center) }
            }
        }
    }

    /// Takes what the background pass filled in (lodging, maps) into the
    /// preview. The plan itself is never edited here, so it is replaced
    /// whole; the title, template and day picked meanwhile are kept.
    private func mergePlanMaps() {
        guard let incoming = payload.tripPlan, editablePayload.tripPlan != nil else { return }
        editablePayload.tripPlan = incoming
    }

    /// The single-day cards share their day; the others the whole plan.
    private func planText(_ plan: DFKTripPlanShare) -> String {
        if case .tripPlan(let template) = editablePayload.template, template.isSingleDay {
            return plan.plainText(title: editablePayload.title, dayIndex: editablePayload.tripPlanDayIndex)
        }
        return plan.plainText(title: editablePayload.title)
    }

    private func templateThumbnail(_ template: DFKShareTemplate) -> some View {
        let isSelected = editablePayload.template == template
        let thumbnailWidth: CGFloat = 64
        let thumbnailHeight = thumbnailWidth * 16 / 9
        let preview = templatePayload(for: template)
        return Button {
            // Scroll the pager itself; its page then becomes the template.
            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                visibleTemplate = template
            }
        } label: {
            VStack(spacing: 6) {
                // Same view as the exported card, scaled down; tall templates
                // show their top 9:16 portion.
                DFKShareCardView(payload: preview, theme: selectedTheme, displayScale: thumbnailWidth / 1080)
                    .frame(width: thumbnailWidth, height: thumbnailHeight, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isSelected ? Color.dfkAccent : Color.primary.opacity(0.12), lineWidth: isSelected ? 2 : 1)
                    )
                Text(template.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.dfkAccent : Color.secondary)
                    .lineLimit(1)
            }
            .padding(2)
            // The whole thumbnail is the tap target, not just its title.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(template.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var hasShufflablePhotos: Bool {
        switch editablePayload.template {
        case .trip:
            return editablePayload.tripPhotoShuffler != nil
                && !(editablePayload.tripSummary?.placePhotos.isEmpty ?? true)
        case .tripPlan:
            return false
        case .footprint:
            return editablePayload.heroImages.count > 1
        case .review:
            return editablePayload.photoAssetPool.count > 1
                || editablePayload.reviewMemories.contains { $0.photoAssetIDs.count > 1 }
        }
    }

    /// Floats over the bottom corner of the card preview.
    @ViewBuilder
    private var photoShuffleButton: some View {
        if editablePayload.usesTemplates,
           hasShufflablePhotos,
           !editablePayload.isLoading {
            Button {
                shufflePhotos()
            } label: {
                Group {
                    if isShufflingPhotos {
                        ProgressView()
                    } else {
                        // Photo with a shuffle badge: "new photos, at random".
                        Image(systemName: "photo")
                            .font(.system(size: 19, weight: .semibold))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 8, weight: .heavy))
                                    .foregroundStyle(.white)
                                    .frame(width: 16, height: 16)
                                    .background(Color.dfkAccent, in: Circle())
                                    .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1.5))
                                    .offset(x: 6, y: 5)
                            }
                    }
                }
                .frame(width: 28, height: 28)
            }
            .dfkCircleGlassButtonStyle()
            .disabled(isShufflingPhotos)
            .accessibilityLabel("更换照片")
            .padding(16)
        }
    }

    /// Draws a new set of photos for the current template only.
    private func shufflePhotos() {
        let template = editablePayload.template
        let current = templatePayload(for: template)
        isShufflingPhotos = true
        Task { @MainActor in
            var shuffled = current
            switch template {
            case .trip:
                if let summary = current.tripSummary, let shuffler = current.tripPhotoShuffler {
                    shuffled.tripSummary = await shuffler(summary)
                }
            case .tripPlan:
                break
            case .footprint:
                let order = Array(current.heroImages.indices).shuffled()
                shuffled.heroImages = order.map { current.heroImages[$0] }
                if current.heroImageAssetIDs.count == current.heroImages.count {
                    shuffled.heroImageAssetIDs = order.map { current.heroImageAssetIDs[$0] }
                }
                shuffled.heroImage = shuffled.heroImages.first
            case .review:
                for index in shuffled.reviewMemories.indices {
                    let assetIDs = shuffled.reviewMemories[index].photoAssetIDs
                    guard assetIDs.count > 1 else { continue }
                    let images = await DFKShareImageLoader.loadSampledImages(assetIDs: assetIDs).images
                    guard let first = images.first else { continue }
                    shuffled.reviewMemories[index].image = first
                    shuffled.reviewMemories[index].extraImages = Array(images.dropFirst())
                }
                if current.photoAssetPool.count > 1 {
                    let media = await DFKShareImageLoader.loadSampledImages(assetIDs: current.photoAssetPool, limit: 6)
                    shuffled.heroImages = media.images
                    shuffled.heroImageAssetIDs = media.imageAssetIDs
                }
                shuffled.heroImage = shuffled.heroImages.first ?? shuffled.reviewMemories.first?.image ?? shuffled.heroImage
            }
            photoPayloadByTemplate[template] = shuffled
            isShufflingPhotos = false
        }
    }

    /// The payload one template page shows and exports, with that
    /// template's own reshuffled photos when it has them.
    private func templatePayload(for template: DFKShareTemplate) -> DFKShareCardPayload {
        var payload = editablePayload
        payload.template = template
        if let photos = photoPayloadByTemplate[template] {
            payload.tripSummary = photos.tripSummary
            payload.heroImage = photos.heroImage
            payload.heroImages = photos.heroImages
            payload.heroImageAssetIDs = photos.heroImageAssetIDs
            payload.reviewMemories = photos.reviewMemories
        }
        return payload
    }

    /// The pinch / tap-to-zoom card preview. Zoom never exceeds fit-width,
    /// so it stays compatible with the horizontal template pager.
    private func zoomableCardPreview(_ payload: DFKShareCardPayload, availableSize: CGSize) -> some View {
        let targetSize = DFKShareCardView.pixelSize(for: payload)
        let previewScale = availableSize.width / targetSize.width
        let fullHeightZoom = min(1, (availableSize.height / targetSize.height) / previewScale)
        let baseZoom = hasInitializedPreviewZoom ? previewZoom : fullHeightZoom
        let activeZoom = min(max(baseZoom * magnificationGesture, fullHeightZoom), 1)
        let cardScale = previewScale * activeZoom
        let cardSize = CGSize(
            width: targetSize.width * cardScale,
            height: targetSize.height * cardScale
        )
        // Trip templates are laid out proportionally, so they can be laid out
        // at the fit-width size the zoom never exceeds. A 1080 pt canvas gives
        // every text and shape layer a full-size bitmap per page, which drove
        // the pager past the per-process memory limit.
        let layoutScale = payload.usesTemplates ? previewScale : 1

        return ScrollViewReader { scrollProxy in
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    DFKShareCardView(payload: payload, theme: selectedTheme, displayScale: layoutScale)
                        .frame(
                            width: targetSize.width * layoutScale,
                            height: targetSize.height * layoutScale,
                            alignment: .topLeading
                        )
                        // Scale the finished canvas. Do not rerun the internal
                        // layout while zooming, or photos/text reflow.
                        .scaleEffect(cardScale / layoutScale, anchor: .topLeading)

                    // ScrollViewReader needs concrete targets to focus the
                    // expanded preview at the point the user tapped.
                    VStack(spacing: 0) {
                        ForEach(0 ... 100, id: \.self) { index in
                            Color.clear
                                .frame(height: cardSize.height / 101)
                                .id("share-card-anchor-\(index)")
                        }
                    }
                }
                .frame(width: cardSize.width, height: cardSize.height, alignment: .topLeading)
                .id("share-card-preview")
                .shadow(color: .black.opacity(0.16), radius: 18, x: 0, y: 10)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.visible)
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($magnificationGesture) { value, state, _ in
                        state = value.magnification
                    }
                    .onEnded { value in
                        previewZoom = min(max(baseZoom * value.magnification, fullHeightZoom), 1)
                        hasInitializedPreviewZoom = true
                    }
            )
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        let isExpanding = abs(baseZoom - 1) >= 0.02
                        let tapRatio = min(max(value.location.y / max(cardSize.height, 1), 0), 1)
                        let targetAnchor = Int((tapRatio * 100).rounded())
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            previewZoom = isExpanding ? 1 : fullHeightZoom
                    hasInitializedPreviewZoom = true
                }
                // Wait for the expanded canvas to get its new scroll range;
                // resolving earlier makes every anchor collapse to the top.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            scrollProxy.scrollTo(
                                isExpanding ? "share-card-anchor-\(targetAnchor)" : "share-card-preview",
                                anchor: isExpanding ? .center : .top
                            )
                    }
                }
                    }
            )
        }
    }

    /// One real page per template: the horizontal scroll view follows the
    /// finger and snaps page by page, like browsing photos.
    private func templatePager(availableSize: CGSize) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(editablePayload.shareTemplates) { template in
                    templatePage(template, availableSize: availableSize)
                        .containerRelativeFrame(.horizontal)
                        .id(template)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $visibleTemplate)
        .onAppear {
            visibleTemplate = editablePayload.template
        }
        .onChange(of: visibleTemplate) { _, template in
            guard let template, template != editablePayload.template else { return }
            editablePayload.template = template
        }
    }

    private func templatePage(_ template: DFKShareTemplate, availableSize: CGSize) -> some View {
        zoomableCardPreview(templatePayload(for: template), availableSize: availableSize)
    }

    @ViewBuilder
    private var shareItemPicker: some View {
        // Trip templates are built from the trip itself, not this list.
        if editablePayload.kind == .timeline,
           !(editablePayload.isTripShare && editablePayload.usesTemplates),
           !editablePayload.entries.isEmpty,
           !editablePayload.isLoading {
            shareEntryToggleList
        }
    }

    private var shareEntryToggleList: some View {
        List {
            ForEach($editablePayload.entries) { $entry in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        if let subtitle = (entry.time.isEmpty ? entry.dayDividerText : entry.time) {
                            Text(subtitle)
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { entry.isIncluded },
                        set: { isIncluded in
                            entry.isIncluded = isIncluded
                            refreshAutomaticTimelineTitleIfNeeded()
                            refreshSelectedMap()
                        }
                    ))
                        .labelsHidden()
                }
                .listRowInsets(.init(top: 8, leading: 12, bottom: 8, trailing: 12))
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxHeight: 156)
    }

    private func refreshAutomaticTimelineTitleIfNeeded() {
        guard editablePayload.kind == .timeline,
              !editablePayload.isTripShare,
              !timelineTitleWasEdited else { return }
        let includedCount = editablePayload.entries.filter(\.isIncluded).count
        let title = includedCount == 0 ? "这段时间还没有足迹" : "这段时间去了 \(includedCount) 个地方"
        guard editablePayload.title != title else { return }
        editablePayload.title = title
    }

    private func refreshSelectedMap() {
        let coordinates: [CLLocationCoordinate2D]
        var selectedTimelineEntries: [DFKShareEntry] = []
        switch editablePayload.kind {
        case .timeline:
            selectedTimelineEntries = editablePayload.entries.filter(\.isIncluded)
            coordinates = selectedTimelineEntries.compactMap(\.coordinate)
        case .moment, .stats:
            return
        }

        let requestID = UUID()
        mapRefreshRequest = requestID
        editablePayload.coordinates = coordinates
        // The precomputed trace belongs to the old coordinates; rebuild it off main.
        editablePayload.mapFallbackPoints = nil
        Task { @MainActor in
            let points = await Task.detached(priority: .userInitiated) {
                DFKShareCardFactory.mapFallbackPoints(for: coordinates)
            }.value
            guard mapRefreshRequest == requestID else { return }
            editablePayload.mapFallbackPoints = points
        }
        let hasTransportOverlay: Bool
        if case .timeline = editablePayload.kind {
            hasTransportOverlay = !editablePayload.mapTransports.isEmpty
        } else {
            hasTransportOverlay = false
        }
        guard !coordinates.isEmpty || hasTransportOverlay else {
            editablePayload.contentMapImage = nil
            editablePayload.contentMapLightImage = nil
            editablePayload.contentMapDarkImage = nil
            editablePayload.backgroundMapImage = nil
            editablePayload.backgroundMapLightImage = nil
            editablePayload.backgroundMapDarkImage = nil
            return
        }

        let applyMapImages: ((light: UIImage?, dark: UIImage?)) -> Void = { mapImages in
            guard mapRefreshRequest == requestID else { return }
            editablePayload.contentMapImage = mapImages.light ?? mapImages.dark
            editablePayload.contentMapLightImage = mapImages.light
            editablePayload.contentMapDarkImage = mapImages.dark
        }

        DFKShareImageLoader.loadBackgroundMapImages(coordinates: coordinates) { mapImages in
            guard mapRefreshRequest == requestID else { return }
            editablePayload.backgroundMapImage = mapImages.light ?? mapImages.dark
            editablePayload.backgroundMapLightImage = mapImages.light
            editablePayload.backgroundMapDarkImage = mapImages.dark
        }
        if !editablePayload.mapFootprints.isEmpty || !editablePayload.mapTransports.isEmpty {
            let includedFootprintIDs = Set(selectedTimelineEntries.flatMap(\.footprintIDs))
            let selectedFootprints = editablePayload.mapFootprints.filter {
                includedFootprintIDs.contains($0.footprintID)
            }
            DFKShareImageLoader.loadMapImages(
                coordinates: coordinates,
                footprints: selectedFootprints,
                transports: editablePayload.mapTransports,
                activities: editablePayload.mapActivities,
                markerScale: selectedFootprints.count <= 1 ? 2.2 : 1.5,
                completion: applyMapImages
            )
        } else {
            DFKShareImageLoader.loadSelectedTimelineMapImages(
                entries: selectedTimelineEntries,
                completion: applyMapImages
            )
        }
    }

    private func beginEditing(_ text: String, commit: @escaping (String) -> Void) {
        guard !editablePayload.isLoading else { return }
        editingText = text
        editingCommit = commit
        editingSelectionRequest = UUID()
        showingTextEditor = true
    }

    private func requestAutomaticShareTitleIfNeeded() {
        guard isAiAssistantEnabled,
              !editablePayload.isLoading,
              !hasRequestedAutomaticShareTitle else { return }
        hasRequestedAutomaticShareTitle = true
        generateShareTitle(applyDirectlyToPreview: true)
    }

    private func generateShareTitle(applyDirectlyToPreview: Bool = false) {
        guard isAiAssistantEnabled else {
            pendingShareTitleGeneration = applyDirectlyToPreview
            showingAINotEnabledAlert = true
            return
        }
        guard !isGeneratingShareTitle else { return }
        isGeneratingShareTitle = true
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
            isShareTitleBreathing = true
        }

        let styles = ["轻松口语", "有画面感", "俏皮有梗", "简洁有力", "温暖治愈", "旅行感"]
        let facts = editablePayload.entries.filter(\.isIncluded).map { entry in
            [entry.time, entry.title, entry.tag, entry.detail]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "｜")
        }.joined(separator: "\n")
        let transports = editablePayload.mapTransports
            .filter { $0.statusRaw == "active" }
            .sorted { $0.startTime < $1.startTime }
            .map { transport in
                let type = TransportType(rawValue: transport.manualTypeRaw ?? transport.typeRaw)?.localizedName ?? "出行"
                let distance = transport.distance >= 1_000
                    ? String(format: "%.1f公里", transport.distance / 1_000)
                    : "\(Int(transport.distance.rounded()))米"
                let time = "\(transport.startTime.formatted(.dateTime.hour().minute()))-\(transport.endTime.formatted(.dateTime.hour().minute()))"
                return [time, type, distance, transport.startLocation, transport.endLocation]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "｜")
            }
            .joined(separator: "\n")
        let prompt = """
        为一张地方客分享卡片写一个适合传播的中文标题。
        请随机采用“\(styles.randomElement()!)”风格，标题要自然、有记忆点，控制在 8 到 22 个字，只输出标题本身，不要引号、解释、标签或换行。标题绝对不要包含日期、年份、月份、几号、星期、今天、昨天、明天等任何日期表达。
        必须以提供的时间、地点、活动、交通等事实为依据；交通信息若没有明确提供，绝不能虚构交通方式或行程。不要编造心情、人物、事件或具体细节。不要罗列地点名称，要提炼行程的主线，用一句话概括重点。

        标题场景要求：
        \(shareTitleScenarioInstruction)

        分享类型：\(shareKindName)
        时间范围：\(editablePayload.rangeText)
        时间语境：\(shareDurationDescription)
        足迹与活动：
        \(facts.isEmpty ? "无" : facts)
        交通：
        \(transports.isEmpty ? "无" : transports)
        """

        OpenAIService.shared.getCustomSummary(prompt: prompt) { title in
            isGeneratingShareTitle = false
            isShareTitleBreathing = false
            guard let title else { return }
            let singleLineTitle = title
                .components(separatedBy: .newlines)
                .joined(separator: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !singleLineTitle.isEmpty else { return }
            if applyDirectlyToPreview {
                timelineTitleWasEdited = true
                editablePayload.title = singleLineTitle
            } else {
                editingText = singleLineTitle
            }
        }
    }

    private var shareKindName: String {
        switch editablePayload.kind {
        case .moment: "单次足迹"
        case .timeline: "时间线"
        case .stats: "生活统计"
        }
    }

    private var shareTitleScenarioInstruction: String {
        if editablePayload.tripPlan != nil {
            return "这是一份还没有完成的行程计划，用来分享给同行的人或亲友。标题要体现目的地和这趟行程的主线，可以带一点出发前的期待，但不能写成已经去过、已经玩过的经历。"
        }
        switch editablePayload.kind {
        case .stats:
            return "这是一个统计时间区间内的生活总结，不是单日行程。必须基于所给时间范围概括整个统计周期，严禁写成“一日盘点”“一天”“今日”“当日”或任何单日叙事。"
        case .moment, .timeline:
            return "这是已经发生的足迹或生活记录。标题应基于已提供的事实概括经历，不要虚构未发生的安排。"
        }
    }

    private var shareDurationDescription: String {
        let range = editablePayload.rangeText
        if case .stats = editablePayload.kind {
            return "统计周期为“\(range)”，应概括该时间区间的整体生活状态，不能按单日行程理解。"
        }
        let isDateRange = range.contains(" - ") || range.contains("至") || range.contains("~")
        if !isDateRange {
            return "单日行程。标题必须围绕当天的主线，禁止使用“这段时间”“近期”“一段旅程”等跨日措辞。"
        }
        return "多日行程。标题应概括整段行程的主线，不能逐日或逐地点罗列。"
    }

    @MainActor
    private func renderAndShare() {
        guard !editablePayload.isLoading else { return }
        isRendering = true
        renderedImageURLs = []
        // WeChat and pasteboard providers are unreliable with extra-tall raw
        // bitmaps. Keep all content but scale long cards to an 8192 px maximum.
        let maximumHeight: CGFloat = 8_192
        var rendered: [(image: CGImage, scale: CGFloat)] = []
        for exportPayload in Self.exportPages(templatePayload(for: editablePayload.template), maximumHeight: maximumHeight) {
            let targetSize = DFKShareCardView.pixelSize(for: exportPayload)
            let renderer = ImageRenderer(
                content: DFKShareCardView(payload: exportPayload, theme: selectedTheme)
                    .frame(width: targetSize.width, height: targetSize.height)
            )
            renderer.proposedSize = ProposedViewSize(targetSize)
            let exportScale = min(CGFloat(1), maximumHeight / targetSize.height)
            renderer.scale = exportScale
            // The card has a fully opaque canvas. Avoid an AlphaPremulLast bitmap,
            // which doubles decode memory for long timeline exports.
            renderer.isOpaque = true
            // ImageRenderer must run on main; flattening, JPEG encoding and file IO
            // run off main with only the rendered bitmap and resolved color.
            guard let renderedCGImage = renderer.cgImage else { continue }
            rendered.append((renderedCGImage, exportScale))
        }
        guard !rendered.isEmpty else {
            isRendering = false
            showingShareSheet = false
            return
        }
        let backgroundColor = UIColor(selectedTheme.background).cgColor
        Task { @MainActor in
            let urls = await Task.detached(priority: .userInitiated) {
                rendered.compactMap { page in
                    Self.writeShareJPEG(
                        cgImage: page.image,
                        scale: page.scale,
                        backgroundColor: backgroundColor
                    )
                }
            }.value
            renderedImageURLs = urls
            isRendering = false
            showingShareSheet = !urls.isEmpty
        }
    }

    /// The images one export produces. A plan itinerary too tall for one
    /// legible image is split into consecutive days, each part a full card
    /// with the header and footer; everything else is a single image.
    private static func exportPages(_ payload: DFKShareCardPayload, maximumHeight: CGFloat) -> [DFKShareCardPayload] {
        guard case .tripPlan(let template) = payload.template,
              template == .itinerary,
              let plan = payload.tripPlan,
              DFKShareCardView.pixelSize(for: payload).height > maximumHeight else {
            return [payload]
        }
        func page(_ days: [DFKTripPlanShare.Day]) -> DFKShareCardPayload {
            var page = payload
            page.tripPlan?.days = days
            return page
        }
        var pages: [DFKShareCardPayload] = []
        var current: [DFKTripPlanShare.Day] = []
        for day in plan.days {
            let candidate = current + [day]
            if !current.isEmpty, DFKShareCardView.pixelSize(for: page(candidate)).height > maximumHeight {
                pages.append(page(current))
                current = [day]
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { pages.append(page(current)) }
        return pages
    }

    nonisolated private static func writeShareJPEG(
        cgImage: CGImage,
        scale: CGFloat,
        backgroundColor: CGColor
    ) -> URL? {
        let image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        let flattenedImage = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            UIColor(cgColor: backgroundColor).setFill()
            UIRectFill(CGRect(origin: .zero, size: image.size))
            image.draw(at: .zero)
        }
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("difangke-share-\(UUID().uuidString).jpg")
        guard let jpegData = flattenedImage.jpegData(compressionQuality: 0.88) else { return nil }
        do {
            try jpegData.write(to: temporaryURL, options: .atomic)
            return temporaryURL
        } catch {
            return nil
        }
    }

}

private struct DFKShareDateRangeCalendar: View {
    @Binding var startDate: Date?
    @Binding var endDate: Date?
    @State private var displayedMonth: Date

    private let calendar: Calendar = {
        var calendar = Calendar.current
        calendar.firstWeekday = 1
        return calendar
    }()
    private let weekdays = ["日", "一", "二", "三", "四", "五", "六"]

    init(initialMonth: Date, startDate: Binding<Date?>, endDate: Binding<Date?>) {
        _startDate = startDate
        _endDate = endDate
        let components = Calendar.current.dateComponents([.year, .month], from: initialMonth)
        _displayedMonth = State(initialValue: Calendar.current.date(from: components) ?? initialMonth)
    }

    private var monthTitle: String {
        displayedMonth.formatted(.dateTime.year().month())
    }

    private var monthPages: [Date] {
        guard let firstMonth = calendar.date(byAdding: .month, value: -120, to: displayedMonthOfToday) else {
            return []
        }
        return (0 ... 120).compactMap { calendar.date(byAdding: .month, value: $0, to: firstMonth) }
    }

    private var displayedMonthOfToday: Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
    }

    private func days(for month: Date) -> [Date?] {
        guard let dayRange = calendar.range(of: .day, in: .month, for: month),
              let firstDay = calendar.date(from: calendar.dateComponents([.year, .month], from: month)) else {
            return []
        }
        let leadingDays = calendar.component(.weekday, from: firstDay) - 1
        var result = Array<Date?>(repeating: nil, count: leadingDays)
        result += dayRange.compactMap { calendar.date(bySetting: .day, value: $0, of: firstDay) }
        result += Array(repeating: nil, count: (7 - result.count % 7) % 7)
        return result
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 0) {
                rangeLabel("起始日期", date: startDate)
                Divider().frame(height: 34)
                rangeLabel("结束日期", date: endDate)
            }
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .secondarySystemBackground)))

            HStack {
                Button { moveMonth(by: -1) } label: { Image(systemName: "chevron.left") }
                Spacer()
                Text(monthTitle).font(.headline)
                Spacer()
                Button { moveMonth(by: 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(!canMoveToNextMonth)
            }
            .buttonStyle(.plain)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 10) {
                ForEach(weekdays, id: \.self) { weekday in
                    Text(weekday).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }

            TabView(selection: $displayedMonth) {
                ForEach(monthPages, id: \.self) { month in
                    monthGrid(for: month)
                        .tag(month)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 278)
            .onChange(of: displayedMonth) { _, _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        .padding(.vertical, 6)
    }

    private func monthGrid(for month: Date) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 10) {
            ForEach(Array(days(for: month).enumerated()), id: \.offset) { _, day in
                if let day {
                    dayButton(day)
                } else {
                    Color.clear.frame(height: 38)
                }
            }
        }
        .padding(.horizontal, 1)
    }

    private func rangeLabel(_ title: String, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(date?.formatted(.dateTime.month().day()) ?? "请选择")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(date == nil ? .secondary : .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    private func dayButton(_ day: Date) -> some View {
        let isDisabled = day > calendar.startOfDay(for: Date())
        let isStart = startDate.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let isEnd = endDate.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let isInRange: Bool = {
            guard let startDate, let endDate else { return false }
            return day >= startDate && day <= endDate
        }()
        return Button { select(day) } label: {
            ZStack {
                if isInRange {
                    GeometryReader { proxy in
                        let highlight = Color.dfkAccent.opacity(0.22)
                        if isStart && !isEnd {
                            highlight
                                .frame(width: proxy.size.width / 2)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else if isEnd && !isStart {
                            highlight
                                .frame(width: proxy.size.width / 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if !isStart && !isEnd {
                            highlight
                        }
                    }
                }
                if isStart || isEnd {
                    Circle().fill(Color.dfkAccent)
                        .frame(width: 38, height: 38)
                }
                Text("\(calendar.component(.day, from: day))")
                    .font(.subheadline.weight(isStart || isEnd ? .bold : .regular))
                    .foregroundStyle(isStart || isEnd ? Color.white : (isDisabled ? Color.secondary.opacity(0.35) : Color.primary))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private var canMoveToNextMonth: Bool {
        guard let next = calendar.date(byAdding: .month, value: 1, to: displayedMonth) else { return false }
        return next <= calendar.startOfDay(for: Date())
    }

    private func moveMonth(by value: Int) {
        guard let month = calendar.date(byAdding: .month, value: value, to: displayedMonth) else { return }
        if value > 0, month > calendar.startOfDay(for: Date()) { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            displayedMonth = month
        }
    }

    private func select(_ date: Date) {
        let selected = calendar.startOfDay(for: date)
        if startDate == nil || endDate != nil {
            startDate = selected
            endDate = nil
        } else if let startDate, selected < startDate {
            self.startDate = selected
        } else {
            endDate = selected
        }
    }
}

struct DFKTimelineShareRangePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var startDate: Date?
    @State private var endDate: Date?
    let onConfirm: (Date, Date) -> Void

    init(initialDate: Date, onConfirm: @escaping (Date, Date) -> Void) {
        let normalized = Calendar.current.startOfDay(for: min(initialDate, Date()))
        _startDate = State(initialValue: nil)
        _endDate = State(initialValue: nil)
        self.initialDate = normalized
        self.onConfirm = onConfirm
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DFKShareDateRangeCalendar(
                        initialMonth: startDate ?? normalizedInitialMonth,
                        startDate: $startDate,
                        endDate: $endDate
                    )
                } footer: {
                    Text(startDate == nil ? "先选起始日期；若不选结束日期，将只分享当天足迹。" : "分享会包含所选日期范围内的全部足迹。")
                }
            }
            .navigationTitle("选择分享日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").dfkToolbarDismissIcon()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        guard let startDate else { return }
                        dismiss()
                        let selectedStart = startDate
                        let selectedEnd = endDate ?? startDate
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onConfirm(selectedStart, selectedEnd)
                        }
                    } label: {
                        Image(systemName: "checkmark").dfkToolbarConfirmIcon()
                    }
                    .disabled(startDate == nil)
                }
            }
        }
    }

    private var normalizedInitialMonth: Date {
        Calendar.current.startOfDay(for: min(initialDate, Date()))
    }

    private let initialDate: Date
}

struct DFKShareCardView: View {
    let payload: DFKShareCardPayload
    let theme: DFKShareCardTheme
    var displayScale: CGFloat = 1
    var onTextEdit: ((String, @escaping (String) -> Void) -> Void)? = nil
    var onPayloadChange: ((DFKShareCardPayload) -> Void)? = nil

    static func pixelSize(for payload: DFKShareCardPayload) -> CGSize {
        if payload.usesTemplates {
            return payload.templatePixelSize
        }
        let width: CGFloat = 1080
        let hasPhoto = payload.heroImages.first != nil || payload.heroImage != nil
        let locationExtraHeight: CGFloat = payload.locationText == nil ? 0 : 64
        if case .stats = payload.kind {
            let titleLineCount = max(1, Int(ceil(CGFloat(payload.title.count) / 10)))
            let titleExtraHeight = CGFloat(titleLineCount - 1) * 120
            return CGSize(width: width, height: 2_540 + titleExtraHeight + locationExtraHeight)
        }
        guard case .timeline = payload.kind else {
            return CGSize(width: width, height: (hasPhoto ? 1970 : 1440) + locationExtraHeight)
        }

        // One consistent card width; estimate from the text that is actually
        // rendered instead of reserving a two-line/detail row for every place.
        let entries = payload.entries.filter(\.isIncluded)
        let entryHeight = entries.reduce(CGFloat.zero) { partialResult, entry in
            var height: CGFloat = 195 // icon, time, one-line title and vertical padding
            if entry.title.count > 14 { height += 76 }
            if let detail = entry.detail, !detail.isEmpty {
                height += detail.count > 18 ? 102 : 54
            }
            return partialResult + height
        }
        let dayDividerCount = entries.filter { $0.dayDividerText != nil }.count
        let photoSectionHeight: CGFloat = hasPhoto ? 370 : 0
        let titleLineCount = max(1, Int(ceil(CGFloat(payload.title.count) / 10)))
        let titleExtraHeight = CGFloat(titleLineCount - 1) * 180
        let height = max(CGFloat(1080), 900 + photoSectionHeight + titleExtraHeight + entryHeight + CGFloat(dayDividerCount) * 76) + locationExtraHeight
        return CGSize(width: width, height: height)
    }

    private var themedMapImage: UIImage? {
        switch theme {
        case .dark:
            return payload.backgroundMapDarkImage ?? payload.backgroundMapImage
        case .light, .journal:
            return payload.backgroundMapLightImage ?? payload.backgroundMapImage
        }
    }

    private var themedContentMapImage: UIImage? {
        switch theme {
        case .dark:
            return payload.contentMapDarkImage ?? payload.contentMapImage ?? themedMapImage
        case .light, .journal:
            return payload.contentMapLightImage ?? payload.contentMapImage ?? themedMapImage
        }
    }

    private var usesDarkMapStyle: Bool {
        theme == .dark
    }

    private func s(_ value: CGFloat) -> CGFloat {
        value * displayScale
    }

    private func fs(_ value: CGFloat) -> CGFloat {
        s(value * 1.12)
    }

    private var includedEntries: [DFKShareEntry] {
        payload.entries.filter(\.isIncluded)
    }

    private func onPayloadUpdate(_ updated: DFKShareCardPayload) {
        onPayloadChange?(updated)
    }

    @ViewBuilder
    private func editableText<Content: View>(
        _ text: String,
        update: @escaping (String) -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if let onTextEdit {
            Button {
                onTextEdit(text, update)
            } label: {
                content()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            content()
        }
    }

    private func updateEntry(_ id: UUID, mutate: (inout DFKShareEntry) -> Void) {
        var updated = payload
        guard let index = updated.entries.firstIndex(where: { $0.id == id }) else { return }
        mutate(&updated.entries[index])
        onPayloadUpdate(updated)
    }

    var body: some View {
        if payload.usesTemplates {
            switch payload.template {
            case .trip(let template):
                if let summary = payload.tripSummary {
                    DFKTripShareTemplateView(
                        template: template,
                        summary: summary,
                        title: payload.title,
                        brandName: payload.brandName,
                        brandSlogan: payload.brandSlogan,
                        displayScale: displayScale,
                        qrCode: qrCode
                    )
                }
            case .tripPlan(let template):
                if let plan = payload.tripPlan {
                    DFKTripPlanShareTemplateView(
                        template: template,
                        plan: plan,
                        title: payload.title,
                        dayIndex: payload.tripPlanDayIndex,
                        brandName: payload.brandName,
                        brandSlogan: payload.brandSlogan,
                        displayScale: displayScale,
                        qrCode: qrCode
                    )
                }
            case .footprint(let template):
                DFKFootprintShareTemplateView(template: template, payload: payload, displayScale: displayScale, qrCode: qrCode)
            case .review(let template):
                DFKReviewShareTemplateView(template: template, payload: payload, displayScale: displayScale, qrCode: qrCode)
            }
        } else {
            classicBody
        }
    }

    @ViewBuilder
    private var classicBody: some View {
        let canvasSize = Self.pixelSize(for: payload)
        let cardWidth = s(canvasSize.width)
        let cardHeight = s(canvasSize.height)
        let inset: CGFloat = s(68)
        let verticalGap: CGFloat = s(84)
        let qrSide: CGFloat = s(144)
        let footerClearance: CGFloat = {
            if case .stats = payload.kind { return s(300) }
            return s(220)
        }()

        ZStack {
            theme.background
                .frame(width: cardWidth, height: cardHeight)
            mapBackground(cardWidth: cardWidth, cardHeight: cardHeight)
            subtleBackground
                .frame(width: cardWidth, height: cardHeight)

            VStack(alignment: .leading, spacing: 0) {
                header
                Color.clear.frame(height: verticalGap)
                mainContent
            }
            .padding(.top, inset)
            .padding(.horizontal, inset)
            // Keep share content above the footer and QR-code branding area.
            .padding(.bottom, inset + footerClearance)
            .frame(width: cardWidth, height: cardHeight, alignment: .topLeading)
            .clipped()

            VStack {
                Spacer()
                footer
                    .padding(.horizontal, inset)
                    .padding(.bottom, inset)
            }
            .frame(width: cardWidth, height: cardHeight)

            qrCode
                .frame(width: qrSide, height: qrSide)
                .position(
                    x: cardWidth - inset - qrSide / 2,
                    y: cardHeight - inset - qrSide / 2
                )
                .zIndex(10)
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: 0))
        .clipped()
    }

    @ViewBuilder
    private func mapBackground(cardWidth: CGFloat, cardHeight: CGFloat) -> some View {
        // Statistics already carry their own heatmap. Never use the generic
        // coordinate fallback here: it connects unrelated stays into lines.
        if case .stats = payload.kind {
            EmptyView()
        } else if let image = themedMapImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: cardWidth, height: cardHeight)
                .opacity(theme == .journal ? 0.16 : (usesDarkMapStyle ? 0.30 : 0.38))
                .overlay(theme.background.opacity(theme == .journal ? 0.68 : (usesDarkMapStyle ? 0.54 : 0.42)))
                .blur(radius: s(1.2))
                .clipped()
        } else if !payload.coordinates.isEmpty {
            DFKShareMapFallbackView(coordinates: payload.coordinates, precomputedPoints: payload.mapFallbackPoints, theme: theme)
                .frame(width: cardWidth, height: cardHeight)
                .opacity(theme == .journal ? 0.10 : (usesDarkMapStyle ? 0.18 : 0.22))
                .overlay(theme.background.opacity(theme == .journal ? 0.72 : (usesDarkMapStyle ? 0.64 : 0.52)))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: s(16)) {
            Text(payload.rangeText)
                .font(.system(size: fs(40), weight: .medium))
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let locationText = payload.locationText {
                Text(locationText)
                    .font(.system(size: fs(34), weight: .medium))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            editableText(payload.title, update: { newText in
                var updated = payload
                updated.title = newText
                onPayloadUpdate(updated)
            }) {
                Text(payload.title)
                    .font(.system(size: fs(84), weight: .bold))
                    .foregroundStyle(theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var mainContent: some View {
        switch payload.kind {
        case .moment:
            momentContent
        case .timeline:
            timelineContent
        case .stats:
            statsContent
        }
    }

    private var momentContent: some View {
        VStack(alignment: .leading, spacing: s(30)) {
            mediaBlock(height: s(500))
            entryList(payload.entries.prefix(3).map { $0 })
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timelineContent: some View {
        VStack(alignment: .leading, spacing: s(28)) {
            mediaBlock(height: s(340))
            entryList(includedEntries, isTimeline: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statsContent: some View {
        VStack(alignment: .leading, spacing: s(34)) {
            statsMapBlock
            statsSummaryRow
            reviewMemorySnapshot

            HStack(alignment: .top, spacing: s(24)) {
                reviewActivitySnapshotCard
                reviewRhythmSnapshotCard
            }

            HStack(alignment: .top, spacing: s(24)) {
                reviewSnapshotRankingCard(
                    title: "最常用交通",
                    icon: "car.fill",
                    entries: payload.transportRankings
                )
                reviewSnapshotRankingCard(
                    title: "最常去的区域",
                    icon: "map.fill",
                    entries: payload.placeRankings
                )
            }
        }
    }

    @ViewBuilder
    private var reviewMemorySnapshot: some View {
        let memories = payload.reviewMemories.isEmpty
            ? legacyReviewMemories
            : Array(payload.reviewMemories.prefix(4))
        if let first = memories.first {
            VStack(alignment: .leading, spacing: s(16)) {
                reviewMemoryCard(first, isLarge: true)
                    .frame(height: s(280))

                if memories.count > 1 {
                    HStack(spacing: s(14)) {
                        ForEach(Array(memories.dropFirst().prefix(3))) { memory in
                            reviewMemoryCard(memory, isLarge: false)
                                .frame(maxWidth: .infinity)
                                .frame(height: s(150))
                        }
                    }
                }
            }
        }
    }

    private var legacyReviewMemories: [DFKShareReviewMemory] {
        guard let title = payload.reviewMemoryTitle else { return [] }
        return [DFKShareReviewMemory(
            id: "legacy-review-memory",
            reason: payload.reviewMemoryReason ?? "值得记住",
            title: title,
            detail: payload.reviewMemoryDetail ?? "",
            image: payload.heroImage
        )]
    }

    private func reviewMemoryCard(_ memory: DFKShareReviewMemory, isLarge: Bool) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottomLeading) {
                if let image = memory.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [theme.accent.opacity(0.32), theme.card],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }

                LinearGradient(
                    colors: [.clear, .black.opacity(0.78)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: proxy.size.width, height: proxy.size.height)

                VStack(alignment: .leading, spacing: isLarge ? s(7) : s(3)) {
                    Text(memory.reason)
                        .font(.system(size: fs(isLarge ? 23 : 14), weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                    Text(memory.title)
                        .font(.system(size: fs(isLarge ? 42 : 21), weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if isLarge, !memory.detail.isEmpty {
                        Text(memory.detail)
                            .font(.system(size: fs(23)))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                    }
                }
                .padding(isLarge ? s(26) : s(13))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: s(isLarge ? 26 : 18)))
        }
    }

    private func reviewSnapshotRankingCard(
        title: String,
        icon: String,
        entries: [DFKShareRankingEntry]
    ) -> some View {
        VStack(alignment: .leading, spacing: s(16)) {
            Label(title, systemImage: icon)
                .font(.system(size: fs(25), weight: .bold))
                .foregroundStyle(theme.foreground)

            ForEach(entries.prefix(3)) { entry in
                HStack(spacing: s(10)) {
                    Image(systemName: entry.icon)
                        .font(.system(size: fs(20), weight: .semibold))
                        .foregroundStyle(entry.color)
                        .frame(width: s(26))
                    VStack(alignment: .leading, spacing: s(2)) {
                        Text(entry.title)
                            .font(.system(size: fs(21), weight: .semibold))
                            .foregroundStyle(theme.foreground)
                            .lineLimit(1)
                        if let detail = entry.detail {
                            Text(detail)
                                .font(.system(size: fs(16)))
                                .foregroundStyle(theme.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: s(6))
                    Text(entry.value)
                        .font(.system(size: fs(18), weight: .semibold))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(s(24))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: s(22)).fill(theme.card))
    }

    private var reviewActivitySnapshotCard: some View {
        let entries = Array(payload.activityRankings.prefix(5))
        return VStack(alignment: .leading, spacing: s(16)) {
            Label("时间花在哪", systemImage: "clock.fill")
                .font(.system(size: fs(25), weight: .bold))
                .foregroundStyle(theme.foreground)

            HStack(spacing: s(20)) {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) / 2 - s(8)
                    var start = Angle.degrees(-90)
                    let suppliedTotal = entries.reduce(0.0) { $0 + max(0, $1.fraction ?? 0) }
                    let fallbackFraction = entries.isEmpty ? 0 : 1 / Double(entries.count)
                    for entry in entries {
                        let fraction = suppliedTotal > 0
                            ? max(0, entry.fraction ?? 0) / suppliedTotal
                            : fallbackFraction
                        let sweep = Angle.degrees(360 * fraction)
                        var path = Path()
                        path.addArc(
                            center: center,
                            radius: radius,
                            startAngle: start,
                            endAngle: start + sweep,
                            clockwise: false
                        )
                        context.stroke(
                            path,
                            with: .color(entry.color),
                            style: StrokeStyle(lineWidth: s(16), lineCap: .butt)
                        )
                        start += sweep
                    }
                }
                .frame(width: s(126), height: s(126))

                VStack(alignment: .leading, spacing: s(12)) {
                    ForEach(entries.prefix(3)) { entry in
                        HStack(spacing: s(8)) {
                            Circle()
                                .fill(entry.color)
                                .frame(width: s(10), height: s(10))
                            Text(entry.title)
                                .font(.system(size: fs(18), weight: .medium))
                                .foregroundStyle(theme.foreground)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(s(24))
        .frame(maxWidth: .infinity, minHeight: s(230), alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: s(22)).fill(theme.card))
    }

    private var reviewRhythmSnapshotCard: some View {
        VStack(alignment: .leading, spacing: s(16)) {
            Label("足迹节奏", systemImage: "waveform.path.ecg")
                .font(.system(size: fs(25), weight: .bold))
                .foregroundStyle(theme.foreground)

            GeometryReader { proxy in
                let values = payload.reviewRhythmValues
                let maximum = max(1, values.max() ?? 1)
                let spacing = s(3)
                let spacingWidth = CGFloat(max(0, values.count - 1)) * spacing
                let availableWidth = proxy.size.width - spacingWidth
                let barCount = CGFloat(max(1, values.count))
                let calculatedBarWidth = availableWidth / barCount
                let minimumBarWidth = s(2)
                let barWidth = max(minimumBarWidth, calculatedBarWidth)
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(values.indices, id: \.self) { index in
                        reviewRhythmSnapshotBar(
                            value: values[index],
                            maximum: maximum,
                            width: barWidth,
                            availableHeight: proxy.size.height
                        )
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .frame(height: s(126))
        }
        .padding(s(24))
        .frame(maxWidth: .infinity, minHeight: s(230), alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: s(22)).fill(theme.card))
    }

    private func reviewRhythmSnapshotBar(
        value: Int,
        maximum: Int,
        width: CGFloat,
        availableHeight: CGFloat
    ) -> some View {
        let opacity = value == 0 ? 0.12 : 0.38
        let color = value == maximum ? theme.accent : theme.accent.opacity(opacity)
        let height = max(s(6), availableHeight * CGFloat(value) / CGFloat(maximum))
        return Capsule()
            .fill(color)
            .frame(width: width, height: height)
    }

    private var statsMapBlock: some View {
        GeometryReader { proxy in
            ZStack {
                if let mapImage = themedContentMapImage {
                    Image(uiImage: mapImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                    DFKShareMapFallbackView(coordinates: payload.coordinates, precomputedPoints: payload.mapFallbackPoints, theme: theme)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: s(26)))
        }
        .frame(maxWidth: .infinity)
        .frame(height: s(460))
    }

    private var statsSummaryRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(payload.stats.prefix(3).enumerated()), id: \.element.id) { index, stat in
                VStack(spacing: s(5)) {
                    Text(stat.value)
                        .font(.system(size: fs(42), weight: .bold))
                        .foregroundStyle(theme.accent)
                    Text(stat.label)
                        .font(.system(size: fs(21), weight: .medium))
                        .foregroundStyle(theme.secondary)
                }
                .frame(maxWidth: .infinity)
                if index < min(2, payload.stats.count - 1) {
                    Rectangle()
                        .fill(theme.secondary.opacity(0.25))
                        .frame(width: 1, height: s(52))
                }
            }
        }
        .padding(.vertical, s(18))
        .background(RoundedRectangle(cornerRadius: s(22)).fill(theme.card))
    }

    private func mediaBlock(height: CGFloat) -> some View {
        let hasPhoto = payload.heroImages.first != nil || payload.heroImage != nil
        let totalHeight = hasPhoto ? height * 2 + s(30) : height
        return ZStack {
            if let image = payload.heroImages.first ?? payload.heroImage {
                VStack(spacing: s(30)) {
                    photoLayer(image: image, height: height)
                    mapLayer(height: height)
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: s(28),
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 0,
                                topTrailingRadius: s(28)
                            )
                        )
                }
            } else if let image = themedContentMapImage {
                shareMapImageLayer(image: image, height: height)
            } else {
                shareMapFallbackLayer(height: height)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: totalHeight)
        .clipShape(RoundedRectangle(cornerRadius: s(28)))
        .overlay(RoundedRectangle(cornerRadius: s(28)).stroke(.white.opacity(usesDarkMapStyle ? 0.08 : 0.35), lineWidth: max(1, s(1))))
        .clipped()
    }

    @ViewBuilder
    private func mapLayer(height: CGFloat) -> some View {
        if let image = themedContentMapImage {
            shareMapImageLayer(image: image, height: height)
        } else {
            shareMapFallbackLayer(height: height)
        }
    }

    @ViewBuilder
    private func photoLayer(image: UIImage, height: CGFloat) -> some View {
        let images = payload.heroImages.isEmpty ? [image] : Array(payload.heroImages.prefix(20))
        DFKSharePhotoStackView(images: images, theme: theme)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipped()
    }

    private func shareMapImageLayer(image: UIImage, height: CGFloat) -> some View {
        GeometryReader { proxy in
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .frame(height: height)
    }

    private func shareMapFallbackLayer(height: CGFloat) -> some View {
        DFKShareMapFallbackView(coordinates: payload.coordinates, precomputedPoints: payload.mapFallbackPoints, theme: theme)
            .frame(height: height)
            .clipped()
    }

    private func entryList(_ entries: [DFKShareEntry], isTimeline: Bool = false) -> some View {
        let markerSide = isTimeline ? s(48) : s(36)
        let timeFont = isTimeline ? fs(36) : fs(30)
        let titleFont = isTimeline ? fs(60) : fs(72)
        let detailFont = isTimeline ? fs(42) : fs(36)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                if isTimeline, let dayDividerText = entry.dayDividerText {
                    HStack(spacing: s(16)) {
                        Rectangle()
                            .fill(theme.secondary.opacity(0.28))
                            .frame(height: max(1, s(2)))
                        Text(dayDividerText)
                            .font(.system(size: fs(30), weight: .bold))
                            .foregroundStyle(theme.secondary)
                            .lineLimit(1)
                        Rectangle()
                            .fill(theme.secondary.opacity(0.28))
                            .frame(height: max(1, s(2)))
                    }
                    .padding(.top, s(24))
                    .padding(.bottom, s(8))
                }
                HStack(alignment: .top, spacing: s(20)) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(entry.activityColor ?? theme.accent)
                            .frame(width: markerSide, height: markerSide)
                            .overlay {
                                Image(systemName: entry.activityIcon ?? "mappin")
                                    .font(.system(size: isTimeline ? fs(24) : fs(18), weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        Rectangle().fill(theme.accent.opacity(0.28)).frame(width: max(1, s(3)), height: isTimeline ? s(88) : s(66))
                    }
                    VStack(alignment: .leading, spacing: s(8)) {
                        HStack(alignment: .firstTextBaseline, spacing: s(12)) {
                            editableText(entry.time, update: { newText in
                                updateEntry(entry.id) { $0.time = newText }
                            }) {
                                Text(entry.time)
                                    .font(.system(size: timeFont, weight: .medium).monospacedDigit())
                                    .foregroundStyle(theme.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        editableText(entry.title, update: { newText in
                            updateEntry(entry.id) { $0.title = newText }
                        }) {
                            Text(entry.title)
                                .font(.system(size: titleFont, weight: .semibold))
                                .foregroundStyle(theme.foreground)
                                .lineLimit(2)
                                .minimumScaleFactor(0.72)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let detail = entry.detail, !detail.isEmpty {
                            editableText(detail, update: { newText in
                                updateEntry(entry.id) { $0.detail = newText }
                            }) {
                                Text(detail)
                                    .font(.system(size: detailFont))
                                    .foregroundStyle(theme.secondary)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.76)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                }
                .padding(.top, isTimeline ? s(16) : 0)
                .padding(.bottom, s(20))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: s(24)) {
            Image("AppLogo")
                .resizable()
                .scaledToFit()
                .frame(width: s(120), height: s(120))
                .clipShape(RoundedRectangle(cornerRadius: s(22)))
            VStack(alignment: .leading, spacing: s(8)) {
                editableText(payload.brandName, update: { newText in
                    var updated = payload
                    updated.brandName = newText
                    onPayloadUpdate(updated)
                }) {
                    Text(payload.brandName)
                        .font(.system(size: fs(52), weight: .semibold))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                editableText(payload.brandSlogan, update: { newText in
                    var updated = payload
                    updated.brandSlogan = newText
                    onPayloadUpdate(updated)
                }) {
                    Text(payload.brandSlogan)
                        .font(.system(size: fs(38), weight: .regular))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
        }
        .padding(.trailing, s(164))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var qrCode: some View {
        ShareCardQRCode(scale: s(1), dark: usesDarkMapStyle)
    }

    private var subtleBackground: some View {
        ZStack {
            LinearGradient(
                colors: [theme.accent.opacity(usesDarkMapStyle ? 0.20 : 0.10), .clear],
                startPoint: .topTrailing,
                endPoint: .center
            )
            if theme == .journal {
                GeometryReader { proxy in
                    Path { path in
                        let step = max(1, s(54))
                        var y = step
                        while y < proxy.size.height {
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                            y += step
                        }
                    }
                    .stroke(Color.black.opacity(0.045), lineWidth: max(1, s(1)))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

private struct DFKShareMapMarker {
    let coordinate: CLLocationCoordinate2D
    let tag: String?
    let title: String?
}

private struct DFKShareMapTraceOverlay: View {
    let coordinates: [CLLocationCoordinate2D]
    let markers: [DFKShareMapMarker]
    let theme: DFKShareCardTheme

    private var normalizedPoints: [CGPoint] {
        Self.normalizedPoints(for: coordinates)
    }

    private var normalizedMarkers: [CGPoint] {
        Self.normalizedPoints(for: markers.map(\.coordinate), reference: coordinates)
    }

    var body: some View {
        GeometryReader { proxy in
            let points = normalizedPoints.map {
                CGPoint(x: $0.x * proxy.size.width, y: $0.y * proxy.size.height)
            }
            let markerPoints = normalizedMarkers.map {
                CGPoint(x: $0.x * proxy.size.width, y: $0.y * proxy.size.height)
            }

            ZStack {
                if points.count > 1 {
                    Path { path in
                        guard let first = points.first else { return }
                        path.move(to: first)
                        for point in points.dropFirst() {
                            path.addLine(to: point)
                        }
                    }
                    .stroke(theme.accent.opacity(0.92), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                    .shadow(color: .white.opacity(theme == .dark ? 0.12 : 0.55), radius: 3, x: 0, y: 0)
                }

                ForEach(Array(markerPoints.enumerated()), id: \.offset) { index, point in
                    markerView(for: markers.indices.contains(index) ? markers[index] : nil)
                        .position(point)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
    }

    private func markerView(for marker: DFKShareMapMarker?) -> some View {
        let style = markerStyle(for: marker)
        return ZStack {
            Circle()
                .fill(Color(uiColor: .systemBackground).opacity(theme == .dark ? 0.92 : 0.96))
                .frame(width: 38, height: 38)
                .shadow(color: .black.opacity(0.20), radius: 3, x: 0, y: 2)
            Circle()
                .fill(style.color)
                .frame(width: 30, height: 30)
            Image(systemName: style.icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(theme == .dark ? Color.black : Color.white)
        }
    }

    static func normalizedPoints(for coordinates: [CLLocationCoordinate2D]) -> [CGPoint] {
        normalizedPoints(for: coordinates, reference: coordinates)
    }

    static func normalizedPoints(for coordinates: [CLLocationCoordinate2D], reference: [CLLocationCoordinate2D]) -> [CGPoint] {
        DFKShareCardFactory.mapFallbackPoints(for: coordinates, reference: reference)
    }

    private func markerStyle(for marker: DFKShareMapMarker?) -> (icon: String, color: Color) {
        let text = [marker?.tag, marker?.title]
            .compactMap { $0 }
            .joined(separator: " ")
        if text.contains("家") || text.contains("宅") || text.contains("居") {
            return ("house.fill", Color(red: 1.0, green: 0.80, blue: 0.05))
        }
        if text.contains("学") || text.contains("书") || text.contains("校") {
            return ("book.fill", Color(red: 0.14, green: 0.68, blue: 0.95))
        }
        if text.contains("食") || text.contains("餐") || text.contains("饭") {
            return ("fork.knife", Color(red: 1.0, green: 0.28, blue: 0.20))
        }
        if text.contains("车") || text.contains("交通") || text.contains("机场") || text.contains("站") {
            return ("car.fill", Color(red: 0.12, green: 0.78, blue: 0.86))
        }
        if text.contains("运动") || text.contains("走") || text.contains("跑") {
            return ("figure.walk", Color(red: 0.18, green: 0.78, blue: 0.38))
        }
        return ("mappin", theme.accent)
    }
}

private struct DFKShareMapFallbackView: View {
    let coordinates: [CLLocationCoordinate2D]
    /// Precomputed trace (`DFKShareCardPayload.mapFallbackPoints`) when available.
    var precomputedPoints: [CGPoint]?
    let theme: DFKShareCardTheme

    var body: some View {
        // Resolve once per body; the trace is reused by the path and the dots.
        let normalizedPoints = precomputedPoints ?? DFKShareCardFactory.mapFallbackPoints(for: coordinates)
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: [theme.accent.opacity(0.20), theme.card.opacity(0.45)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Path { path in
                    let points = normalizedPoints.map { CGPoint(x: $0.x * proxy.size.width, y: $0.y * proxy.size.height) }
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for point in points.dropFirst() {
                        path.addLine(to: point)
                    }
                }
                .stroke(theme.accent.opacity(0.45), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))

                ForEach(Array(normalizedPoints.enumerated()), id: \.offset) { _, point in
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 24, height: 24)
                        .position(x: point.x * proxy.size.width, y: point.y * proxy.size.height)
                }
            }
        }
    }
}

private struct DFKSharePhotoStackView: View {
    let images: [UIImage]
    let theme: DFKShareCardTheme

    private let rotations: [Double] = [-7, 4.5, -3, 8, -5.5, 2, -8.5, 6, -1, 5, 7.5, -4, 3, -7.5, 5.5, -2, 8.5, -6, 1.5, 4]

    var body: some View {
        GeometryReader { proxy in
            let count = min(images.count, 20)
            let cardWidth = proxy.size.width * (count <= 2 ? 0.70 : (count <= 5 ? 0.56 : (count <= 10 ? 0.28 : 0.22)))
            let cardHeight = proxy.size.height * (count <= 5 ? 0.76 : (count <= 10 ? 0.42 : 0.34))
            let positions = stackPositions(count: count, size: proxy.size)

            ZStack {
                ForEach(Array(images.prefix(20).enumerated()), id: \.offset) { index, image in
                    let photoSize = fittedPhotoSize(
                        for: image,
                        maximumWidth: cardWidth,
                        maximumHeight: cardHeight
                    )
                    let verticalSafetyInset = max(36, photoSize.height * 0.14)
                    let safeY = min(
                        max(positions[index].y, photoSize.height / 2 + verticalSafetyInset),
                        proxy.size.height - photoSize.height / 2 - verticalSafetyInset
                    )
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: photoSize.width, height: photoSize.height)
                        .background(theme.background)
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                        .overlay(
                            RoundedRectangle(cornerRadius: 24)
                                .stroke(Color.white.opacity(theme == .dark ? 0.16 : 0.72), lineWidth: 8)
                        )
                        .shadow(color: .black.opacity(theme == .dark ? 0.30 : 0.16), radius: 18, x: 0, y: 12)
                        .rotationEffect(.degrees(rotations[index % rotations.count]))
                        .position(x: positions[index].x, y: safeY)
                        .zIndex(Double(index))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
    }

    private func fittedPhotoSize(for image: UIImage, maximumWidth: CGFloat, maximumHeight: CGFloat) -> CGSize {
        guard image.size.width > 0, image.size.height > 0 else {
            return CGSize(width: maximumWidth, height: maximumHeight)
        }
        let aspectRatio = image.size.width / image.size.height
        let boundingRatio = maximumWidth / maximumHeight
        if aspectRatio > boundingRatio {
            return CGSize(width: maximumWidth, height: maximumWidth / aspectRatio)
        }
        return CGSize(width: maximumHeight * aspectRatio, height: maximumHeight)
    }

    private func stackPositions(count: Int, size: CGSize) -> [CGPoint] {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        switch count {
        case 1:
            return [center]
        case 2:
            return [
                CGPoint(x: size.width * 0.37, y: size.height * 0.57),
                CGPoint(x: size.width * 0.65, y: size.height * 0.43)
            ]
        case 3:
            return [
                CGPoint(x: size.width * 0.30, y: size.height * 0.62),
                CGPoint(x: size.width * 0.60, y: size.height * 0.38),
                CGPoint(x: size.width * 0.70, y: size.height * 0.67)
            ]
        default:
            if count > 5 {
                let scatteredPoints: [(CGFloat, CGFloat)] = [
                    (0.16, 0.21), (0.46, 0.14), (0.78, 0.24),
                    (0.30, 0.38), (0.64, 0.39), (0.13, 0.55),
                    (0.49, 0.56), (0.85, 0.58), (0.26, 0.75),
                    (0.70, 0.78), (0.11, 0.32), (0.59, 0.20),
                    (0.89, 0.42), (0.40, 0.65), (0.18, 0.88),
                    (0.54, 0.88), (0.86, 0.86), (0.36, 0.25),
                    (0.72, 0.67), (0.44, 0.45)
                ]
                return scatteredPoints.prefix(count).map { point in
                    CGPoint(x: size.width * point.0, y: size.height * point.1)
                }
            }
            return [
                CGPoint(x: size.width * 0.21, y: size.height * 0.35),
                CGPoint(x: size.width * 0.53, y: size.height * 0.27),
                CGPoint(x: size.width * 0.77, y: size.height * 0.48),
                CGPoint(x: size.width * 0.36, y: size.height * 0.70),
                CGPoint(x: size.width * 0.69, y: size.height * 0.75)
            ]
        }
    }
}

enum DFKShareCardFactory {
    static func loadingPayload(kind: DFKShareCardKind, rangeText: String, coordinates: [CLLocationCoordinate2D] = []) -> DFKShareCardPayload {
        DFKShareCardPayload(
            kind: kind,
            title: "",
            subtitle: "",
            rangeText: rangeText,
            coordinates: coordinates,
            isLoading: true
        )
    }

    static func momentPayload(footprint: Footprint, activities: [ActivityType], images: [UIImage], mapImage: UIImage?, lightMapImage: UIImage? = nil, darkMapImage: UIImage? = nil) -> DFKShareCardPayload {
        let snapshot = DFKShareFootprintSnapshot(footprint: footprint, activities: activities)
        let place = displayPlace(address: snapshot.address)
        let entry = DFKShareEntry(
            time: timeRange(snapshot.startTime, snapshot.endTime),
            title: place,
            detail: snapshot.reason?.trimmingCharacters(in: .whitespacesAndNewlines),
            tag: snapshot.activityName,
            activityIcon: snapshot.activityIcon,
            activityColor: snapshot.activityColor,
            coordinate: CLLocationCoordinate2D(latitude: snapshot.latitude, longitude: snapshot.longitude),
            footprintIDs: [snapshot.footprintID]
        )
        var payload = DFKShareCardPayload(
            kind: .moment,
            title: place,
            subtitle: "这一刻，被认真留了下来",
            rangeText: dateText(snapshot.startTime),
            locationText: locationText(for: [snapshot]),
            heroImage: images.first,
            heroImages: images,
            backgroundMapImage: mapImage,
            backgroundMapLightImage: lightMapImage,
            backgroundMapDarkImage: darkMapImage,
            coordinates: snapshot.coordinates,
            entries: [entry],
            summary: nil
        )
        payload.mapFootprints = [footprint]
        payload.mapFootprintSnapshots = [snapshot.footprintID: snapshot]
        return payload
    }

    static func timelinePayload(date: Date, items: [TimelineItem], activities: [ActivityType], images: [UIImage], mapImage: UIImage?, lightMapImage: UIImage? = nil, darkMapImage: UIImage? = nil) -> DFKShareCardPayload {
        timelinePayload(rangeText: dateText(date), footprints: timelineFootprints(from: items), activities: activities, images: images, mapImage: mapImage, lightMapImage: lightMapImage, darkMapImage: darkMapImage)
    }

    static func timelinePayload(rangeText: String, footprints: [Footprint], activities: [ActivityType], images: [UIImage], mapImage: UIImage?, lightMapImage: UIImage? = nil, darkMapImage: UIImage? = nil) -> DFKShareCardPayload {
        let snapshots = footprints.map { DFKShareFootprintSnapshot(footprint: $0, activities: activities) }
        return timelinePayload(
            rangeText: rangeText,
            footprints: footprints,
            content: timelineContent(from: snapshots),
            activities: activities,
            images: images,
            mapImage: mapImage,
            lightMapImage: lightMapImage,
            darkMapImage: darkMapImage
        )
    }

    /// Same payload as the synchronous variant; only the model field copy
    /// stays on main, while sorting, merging and text work run detached.
    @MainActor
    static func makeTimelinePayload(date: Date, items: [TimelineItem], activities: [ActivityType], images: [UIImage], mapImage: UIImage?, lightMapImage: UIImage? = nil, darkMapImage: UIImage? = nil) async -> DFKShareCardPayload {
        await makeTimelinePayload(rangeText: dateText(date), footprints: timelineFootprints(from: items), activities: activities, images: images, mapImage: mapImage, lightMapImage: lightMapImage, darkMapImage: darkMapImage)
    }

    @MainActor
    static func makeTimelinePayload(rangeText: String, footprints: [Footprint], activities: [ActivityType], images: [UIImage], mapImage: UIImage?, lightMapImage: UIImage? = nil, darkMapImage: UIImage? = nil) async -> DFKShareCardPayload {
        let snapshots = footprints.map { DFKShareFootprintSnapshot(footprint: $0, activities: activities) }
        let content = await Task.detached(priority: .userInitiated) {
            var built = timelineContent(from: snapshots)
            built.fallbackPoints = mapFallbackPoints(for: built.coordinates)
            return built
        }.value
        return timelinePayload(
            rangeText: rangeText,
            footprints: footprints,
            content: content,
            activities: activities,
            images: images,
            mapImage: mapImage,
            lightMapImage: lightMapImage,
            darkMapImage: darkMapImage
        )
    }

    /// Normalized fallback trace for `coordinates`; safe to call off main.
    static func mapFallbackPoints(for coordinates: [CLLocationCoordinate2D]) -> [CGPoint] {
        mapFallbackPoints(for: coordinates, reference: coordinates)
    }

    static func mapFallbackPoints(for coordinates: [CLLocationCoordinate2D], reference: [CLLocationCoordinate2D]) -> [CGPoint] {
        guard !coordinates.isEmpty else {
            return [CGPoint(x: 0.28, y: 0.46), CGPoint(x: 0.58, y: 0.34), CGPoint(x: 0.72, y: 0.62)]
        }
        let validCoordinates = reference.filter { coordinate in
            CLLocationCoordinate2DIsValid(coordinate) &&
            abs(coordinate.latitude) > 0.000001 &&
            abs(coordinate.longitude) > 0.000001
        }
        let source = validCoordinates.isEmpty ? coordinates : validCoordinates
        let lats = source.map(\.latitude)
        let lons = source.map(\.longitude)
        let minLat = lats.min() ?? 0
        let maxLat = lats.max() ?? 1
        let minLon = lons.min() ?? 0
        let maxLon = lons.max() ?? 1
        let latSpan = max(maxLat - minLat, 0.0001)
        let lonSpan = max(maxLon - minLon, 0.0001)
        return coordinates.prefix(40).map {
            CGPoint(
                x: 0.10 + (($0.longitude - minLon) / lonSpan) * 0.80,
                y: 0.10 + (1 - (($0.latitude - minLat) / latSpan)) * 0.80
            )
        }
    }

    private struct TimelineContent {
        /// Indices into the input footprints, ordered by start time.
        var sortedOrder: [Int]
        var snapshotsByID: [UUID: DFKShareFootprintSnapshot]
        var entries: [DFKShareEntry]
        var locationText: String?
        var coordinates: [CLLocationCoordinate2D]
        var fallbackPoints: [CGPoint]?
    }

    private static func timelineFootprints(from items: [TimelineItem]) -> [Footprint] {
        items.compactMap { item -> Footprint? in
            if case .footprint(let footprint) = item { return footprint }
            return nil
        }.sorted { $0.startTime < $1.startTime }
    }

    private static func timelineContent(from snapshots: [DFKShareFootprintSnapshot]) -> TimelineContent {
        let sortedOrder = snapshots.indices.sorted { snapshots[$0].startTime < snapshots[$1].startTime }
        let sortedSnapshots = sortedOrder.map { snapshots[$0] }
        let calendar = Calendar.current
        let distinctDays = Set(sortedSnapshots.map { calendar.startOfDay(for: $0.startTime) })
        return TimelineContent(
            sortedOrder: sortedOrder,
            snapshotsByID: Dictionary(sortedSnapshots.map { ($0.footprintID, $0) }, uniquingKeysWith: { first, _ in first }),
            entries: mergedEntries(from: sortedSnapshots, showsDayDividers: distinctDays.count > 1),
            locationText: locationText(for: sortedSnapshots),
            coordinates: sortedSnapshots.flatMap(\.coordinates)
        )
    }

    private static func timelinePayload(
        rangeText: String,
        footprints: [Footprint],
        content: TimelineContent,
        activities: [ActivityType],
        images: [UIImage],
        mapImage: UIImage?,
        lightMapImage: UIImage?,
        darkMapImage: UIImage?
    ) -> DFKShareCardPayload {
        let entries = content.entries
        let title = entries.isEmpty ? "这段时间还没有足迹" : "这段时间去了 \(entries.count) 个地方"
        var payload = DFKShareCardPayload(
            kind: .timeline,
            title: title,
            subtitle: "我这一段时间去了哪里",
            rangeText: rangeText,
            locationText: content.locationText,
            heroImage: images.first,
            heroImages: images,
            backgroundMapImage: mapImage,
            backgroundMapLightImage: lightMapImage,
            backgroundMapDarkImage: darkMapImage,
            coordinates: content.coordinates,
            entries: entries
        )
        payload.mapFootprints = content.sortedOrder.map { footprints[$0] }
        payload.mapFootprintSnapshots = content.snapshotsByID
        payload.mapFallbackPoints = content.fallbackPoints
        payload.mapActivities = activities
        return payload
    }

    static func rangeText(from startDate: Date, to endDate: Date) -> String {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate)
        if calendar.isDate(start, inSameDayAs: end) {
            return dateText(start)
        }
        return "\(dateText(start)) - \(dateText(end))"
    }

    static func statsPayload(
        rangeText: String,
        coordinates: [CLLocationCoordinate2D],
        stats: [DFKShareStatEntry],
        memoryReason: String?,
        memoryTitle: String?,
        memoryDetail: String?,
        memoryImage: UIImage?,
        memories: [DFKShareReviewMemory] = [],
        activityRankings: [DFKShareRankingEntry],
        rhythmValues: [Int],
        rhythmStartText: String,
        rhythmEndText: String,
        transportRankings: [DFKShareRankingEntry],
        regionRankings: [DFKShareRankingEntry]
    ) -> DFKShareCardPayload {
        DFKShareCardPayload(
            kind: .stats,
            title: "我的回顾",
            subtitle: "这段时间的生活快照",
            rangeText: rangeText,
            heroImage: memoryImage,
            coordinates: coordinates,
            stats: stats,
            placeRankings: regionRankings,
            activityRankings: activityRankings,
            transportRankings: transportRankings,
            reviewRhythmValues: rhythmValues,
            reviewRhythmStartText: rhythmStartText,
            reviewRhythmEndText: rhythmEndText,
            reviewMemoryReason: memoryReason,
            reviewMemoryTitle: memoryTitle,
            reviewMemoryDetail: memoryDetail,
            reviewMemories: memories,
            summary: nil
        )
    }

    /// Expects `footprints` already ordered by start time.
    private static func locationText(for footprints: [DFKShareFootprintSnapshot]) -> String? {
        struct CountryCities {
            let country: String
            var cities: [String]
        }

        var locations: [CountryCities] = []
        for footprint in footprints {
            let countryCode = footprint.countryCode?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let storedCountry = footprint.countryName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let localizedCountry = countryCode.flatMap {
                chineseLocale.localizedString(forRegionCode: $0)
            }
            guard let country = [storedCountry, localizedCountry]
                .compactMap({ $0 })
                .first(where: { !$0.isEmpty }),
                  let city = footprint.cityName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !city.isEmpty else { continue }

            if let index = locations.firstIndex(where: { $0.country == country }) {
                if !locations[index].cities.contains(city) {
                    locations[index].cities.append(city)
                }
            } else {
                locations.append(CountryCities(country: country, cities: [city]))
            }
        }

        guard !locations.isEmpty else { return nil }
        return locations
            .map { "\($0.country)·\($0.cities.joined(separator: "、"))" }
            .joined(separator: " / ")
    }

    private static func displayPlace(address: String?) -> String {
        let text = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "一个生活现场" : text
    }

    /// Expects `footprints` already ordered by start time.
    private static func mergedEntries(
        from footprints: [DFKShareFootprintSnapshot],
        showsDayDividers: Bool
    ) -> [DFKShareEntry] {
        struct Accumulator {
            var weightedLatitude: Double
            var weightedLongitude: Double
            var totalDuration: TimeInterval
            var firstStartTime: Date
            var lastEndTime: Date
            var representative: DFKShareFootprintSnapshot
            var count: Int
            var detail: String?
            var tag: String?
            var activityIcon: String?
            var activityColor: Color?
            var footprintIDs: [UUID]
        }

        var buckets: [String: Accumulator] = [:]
        var orderedKeys: [String] = []

        let calendar = Calendar.current
        for footprint in footprints {
            let dayStart = calendar.startOfDay(for: footprint.startTime)
            // A place may merge within the same day, never across separate days.
            let key = "\(dayStart.timeIntervalSinceReferenceDate)|\(placeKey(for: footprint))"
            let detail = footprint.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = footprint.activityName
            let weight = max(footprint.duration, 1)
            let latitude = footprint.latitude
            let longitude = footprint.longitude

            if var existing = buckets[key] {
                existing.weightedLatitude += latitude * weight
                existing.weightedLongitude += longitude * weight
                existing.totalDuration += weight
                existing.firstStartTime = min(existing.firstStartTime, footprint.startTime)
                existing.lastEndTime = max(existing.lastEndTime, footprint.endTime)
                existing.count += 1
                existing.footprintIDs.append(footprint.footprintID)
                if footprint.duration > existing.representative.duration {
                    existing.representative = footprint
                }
                if existing.detail?.isEmpty ?? true {
                    existing.detail = detail
                }
                if existing.tag?.isEmpty ?? true {
                    existing.tag = tag
                }
                if existing.activityIcon?.isEmpty ?? true {
                    existing.activityIcon = footprint.activityIcon
                    existing.activityColor = footprint.activityColor
                }
                buckets[key] = existing
            } else {
                orderedKeys.append(key)
                buckets[key] = Accumulator(
                    weightedLatitude: latitude * weight,
                    weightedLongitude: longitude * weight,
                    totalDuration: weight,
                    firstStartTime: footprint.startTime,
                    lastEndTime: footprint.endTime,
                    representative: footprint,
                    count: 1,
                    detail: detail,
                    tag: tag,
                    activityIcon: footprint.activityIcon,
                    activityColor: footprint.activityColor,
                    footprintIDs: [footprint.footprintID]
                )
            }
        }

        var previousDay: Date?
        return orderedKeys.compactMap { key in
            guard let item = buckets[key] else { return nil }
            let duration = max(item.totalDuration, 1)
            let dayStart = calendar.startOfDay(for: item.firstStartTime)
            let dividerText: String?
            if showsDayDividers && (previousDay == nil || !calendar.isDate(previousDay!, inSameDayAs: dayStart)) {
                dividerText = formattedDayDivider(for: dayStart)
            } else {
                dividerText = nil
            }
            previousDay = dayStart
            return DFKShareEntry(
                time: startAndAccumulatedDurationText(start: item.firstStartTime, duration: duration),
                title: displayPlace(address: item.representative.address),
                detail: item.detail,
                tag: item.tag,
                activityIcon: item.activityIcon,
                activityColor: item.activityColor,
                coordinate: CLLocationCoordinate2D(
                    latitude: item.weightedLatitude / duration,
                    longitude: item.weightedLongitude / duration
                ),
                count: item.count,
                dayDividerText: dividerText,
                footprintIDs: item.footprintIDs
            )
        }
    }

    private static let chineseLocale = Locale(identifier: "zh_Hans_CN")

    // DateFormatter is thread-safe on iOS; reuse instead of one per call.
    private static let dayDividerFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    private static let dateTextFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter
    }()

    static func formattedDayDivider(for date: Date) -> String {
        dayDividerFormatter.string(from: date)
    }

    private static func placeKey(for footprint: DFKShareFootprintSnapshot) -> String {
        let normalizedName = displayPlace(address: footprint.address)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased()
        if !normalizedName.isEmpty, normalizedName != "一个生活现场" {
            return normalizedName
        }
        if let placeID = footprint.placeID {
            return placeID.uuidString
        }
        return String(format: "%.5f,%.5f", footprint.latitude, footprint.longitude)
    }

    private static func timeRange(_ start: Date, _ end: Date) -> String {
        "\(start.formatted(date: .omitted, time: .shortened)) - \(end.formatted(date: .omitted, time: .shortened))"
    }

    private static func startAndAccumulatedDurationText(start: Date, duration: TimeInterval) -> String {
        let startText = start.formatted(date: .omitted, time: .shortened)
        let totalMinutes = max(1, Int(duration / 60))
        let durationText: String
        if totalMinutes >= 1_440 {
            durationText = "\(totalMinutes / 1_440)天"
        } else if totalMinutes >= 60 {
            durationText = "\(totalMinutes / 60)小时"
        } else {
            durationText = "\(totalMinutes)分钟"
        }
        return "\(startText) · \(durationText)"
    }

    static func dateText(_ date: Date) -> String {
        dateTextFormatter.string(from: date)
    }

    private static func cityName(from address: String) -> String? {
        let normalized = address.replacingOccurrences(of: "中国", with: "")
        if let provinceRange = normalized.range(of: "省") {
            let afterProvince = String(normalized[provinceRange.upperBound...])
            if let cityRange = afterProvince.range(of: "市") {
                return String(afterProvince[..<cityRange.upperBound])
            }
        }
        if let cityRange = normalized.range(of: "市") {
            let beforeCity = String(normalized[..<cityRange.upperBound])
            return beforeCity
                .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
                .last
                .map(String.init)
        }
        return nil
    }

}

struct DFKShareMedia {
    var images: [UIImage]
    var imageAssetIDs: [String] = []
    var mapImage: UIImage?
    var lightMapImage: UIImage?
    var darkMapImage: UIImage?
    var backgroundMapImage: UIImage?
    var backgroundLightMapImage: UIImage?
    var backgroundDarkMapImage: UIImage?
    var templateTallMapImage: UIImage?
    var templateWideMapImage: UIImage?
}

private struct DFKShareMapSnapshotMarker {
    let coordinate: CLLocationCoordinate2D
    let iconName: String
    let color: UIColor
    let duration: TimeInterval
    let scale: CGFloat
}

/// Collects `loadShareMedia` results from photo, map and template callbacks
/// that finish on different threads.
private final class DFKShareMediaAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var selectedAssetIDs: [String] = []
    private var loadedImages: [(String, UIImage)] = []
    private var mapImages: (light: UIImage?, dark: UIImage?) = (nil, nil)
    private var backgroundMapImages: (light: UIImage?, dark: UIImage?) = (nil, nil)
    private var templateMapImages: (tall: UIImage?, wide: UIImage?) = (nil, nil)

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func setSelectedAssetIDs(_ ids: [String]) { withLock { selectedAssetIDs = ids } }
    func appendImage(_ image: UIImage, for assetID: String) { withLock { loadedImages.append((assetID, image)) } }
    func setMapImages(_ images: (light: UIImage?, dark: UIImage?)) { withLock { mapImages = images } }
    func setBackgroundMapImages(_ images: (light: UIImage?, dark: UIImage?)) { withLock { backgroundMapImages = images } }
    func setTemplateMapImages(tall: UIImage?, wide: UIImage?) { withLock { templateMapImages = (tall, wide) } }

    func media() -> DFKShareMedia {
        withLock {
            let imagesByID = Dictionary(loadedImages, uniquingKeysWith: { first, _ in first })
            let orderedAssetIDs = selectedAssetIDs.filter { imagesByID[$0] != nil }
            return DFKShareMedia(
                images: orderedAssetIDs.compactMap { imagesByID[$0] },
                imageAssetIDs: orderedAssetIDs,
                mapImage: mapImages.light ?? mapImages.dark,
                lightMapImage: mapImages.light,
                darkMapImage: mapImages.dark,
                backgroundMapImage: backgroundMapImages.light ?? backgroundMapImages.dark,
                backgroundLightMapImage: backgroundMapImages.light,
                backgroundDarkMapImage: backgroundMapImages.dark,
                templateTallMapImage: templateMapImages.tall,
                templateWideMapImage: templateMapImages.wide
            )
        }
    }
}

/// Lets an opportunistic photo request leave its dispatch group exactly once.
private final class DFKShareOnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isClaimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isClaimed else { return false }
        isClaimed = true
        return true
    }
}

enum DFKShareImageLoader {
    static func loadStatisticsHeatmapImages(
        points: [DFKMapView.HeatmapPoint],
        completion: @escaping ((light: UIImage?, dark: UIImage?)) -> Void
    ) {
        Task {
            let validPoints = points.filter { $0.coordinate.isRenderableMapCoordinate }
            guard !validPoints.isEmpty else {
                await MainActor.run { completion((nil, nil)) }
                return
            }
            async let light = makeMapSnapshot(
                coordinates: validPoints.map(\.coordinate),
                markers: [],
                style: .light,
                drawsFootprintOverlays: false,
                heatmapPoints: validPoints
            )
            async let dark = makeMapSnapshot(
                coordinates: validPoints.map(\.coordinate),
                markers: [],
                style: .dark,
                drawsFootprintOverlays: false,
                heatmapPoints: validPoints
            )
            let images = await (light, dark)
            await MainActor.run { completion(images) }
        }
    }

    static func loadShareMedia(
        assetIDs: [String],
        coordinates: [CLLocationCoordinate2D],
        footprints: [Footprint] = [],
        transports: [TransportRecord] = [],
        widgetDate: Date? = nil,
        activities: [ActivityType] = [],
        markerScale: CGFloat = 1,
        photoTargetSize: CGSize = CGSize(width: 1200, height: 1200),
        completion: @escaping (DFKShareMedia) -> Void
    ) {
        let group = DispatchGroup()
        let accumulator = DFKShareMediaAccumulator()

        // Dedup/shuffle of the ID pool runs off main; `requestImage` also does
        // its PHAsset lookup off main and delivers results on main.
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let selectedAssetIDs = Array(NSOrderedSet(array: assetIDs).array.compactMap { $0 as? String }.shuffled().prefix(20))
            accumulator.setSelectedAssetIDs(selectedAssetIDs)
            for assetID in selectedAssetIDs {
                group.enter()
                let didFinish = DFKShareOnceFlag()
                _ = PhotoService.shared.requestImage(for: assetID, targetSize: photoTargetSize) { image, _, _, isDegraded in
                    guard !isDegraded, didFinish.claim() else { return }
                    if let image {
                        accumulator.appendImage(image, for: assetID)
                    }
                    group.leave()
                }
            }
            group.leave()
        }

        group.enter()
        loadMapImages(
            coordinates: coordinates,
            footprints: footprints,
            transports: transports,
            widgetDate: widgetDate,
            activities: activities,
            markerScale: markerScale
        ) { images in
            accumulator.setMapImages(images)
            group.leave()
        }

        if !footprints.isEmpty || !transports.isEmpty {
            group.enter()
            Task {
                let tall = await WidgetDataSyncManager.shared.makeShareMapSnapshots(
                    footprints: footprints,
                    transports: transports,
                    activities: activities,
                    markerScale: markerScale * DFKShareTemplateStyle.portraitMapMarkerBoost,
                    size: DFKShareTemplateStyle.tallMapSize
                )
                let wide = await WidgetDataSyncManager.shared.makeShareMapSnapshots(
                    footprints: footprints,
                    transports: transports,
                    activities: activities,
                    markerScale: markerScale * DFKShareTemplateStyle.portraitMapMarkerBoost,
                    size: DFKShareTemplateStyle.wideMapSize
                )
                accumulator.setTemplateMapImages(tall: tall.light, wide: wide.dark)
                group.leave()
            }
        }

        group.enter()
        loadBackgroundMapImages(coordinates: coordinates) { images in
            accumulator.setBackgroundMapImages(images)
            group.leave()
        }

        group.notify(queue: .main) {
            completion(accumulator.media())
        }
    }

    static func loadMapImage(coordinates: [CLLocationCoordinate2D], completion: @escaping (UIImage?) -> Void) {
        loadMapSnapshot(coordinates: coordinates, completion: completion)
    }

    static func loadBackgroundMapImages(
        coordinates: [CLLocationCoordinate2D],
        completion: @escaping ((light: UIImage?, dark: UIImage?)) -> Void
    ) {
        // Filter inside the task: the input can be every coordinate of a period.
        Task {
            let validCoordinates = coordinates.filter { CLLocationCoordinate2DIsValid($0) && abs($0.latitude) > 0.000001 && abs($0.longitude) > 0.000001 }
            guard !validCoordinates.isEmpty else {
                await MainActor.run { completion((nil, nil)) }
                return
            }
            async let light = makeMapSnapshot(coordinates: validCoordinates, markers: [], style: .light, drawsFootprintOverlays: false)
            async let dark = makeMapSnapshot(coordinates: validCoordinates, markers: [], style: .dark, drawsFootprintOverlays: false)
            let images = await (light, dark)
            await MainActor.run {
                completion(images)
            }
        }
    }

    static func loadMapImages(
        coordinates: [CLLocationCoordinate2D],
        footprints: [Footprint] = [],
        transports: [TransportRecord] = [],
        widgetDate: Date? = nil,
        activities: [ActivityType] = [],
        markerScale: CGFloat = 1,
        completion: @escaping ((light: UIImage?, dark: UIImage?)) -> Void
    ) {
        if let widgetDate, widgetOffset(for: widgetDate) != nil {
            Task {
                let generated = await WidgetDataSyncManager.shared.makeShareMapSnapshots(
                    footprints: footprints,
                    transports: transports,
                    activities: activities,
                    markerScale: markerScale
                )
                await MainActor.run {
                    completion(generated)
                }
            }
            return
        }

        if !footprints.isEmpty || !transports.isEmpty {
            Task {
                let images = await WidgetDataSyncManager.shared.makeShareMapSnapshots(
                    footprints: footprints,
                    transports: transports,
                    activities: activities,
                    markerScale: markerScale
                )
                await MainActor.run {
                    completion(images)
                }
            }
            return
        }

        loadMapImages(
            coordinates: coordinates,
            markers: snapshotMarkers(from: footprints, activities: activities),
            completion: completion
        )
    }

    static func loadReviewMapImages(
        footprints: [Footprint],
        transports: [TransportRecord],
        activities: [ActivityType],
        places: [Place],
        size: CGSize = CGSize(width: 329, height: 119),
        markerScale: CGFloat = 1.5,
        completion: @escaping ((light: UIImage?, dark: UIImage?)) -> Void
    ) {
        Task {
            let images = await WidgetDataSyncManager.shared.makeShareMapSnapshots(
                footprints: footprints,
                transports: transports,
                activities: activities,
                markerScale: markerScale,
                reviewPlaces: places,
                size: size
            )
            await MainActor.run {
                completion(images)
            }
        }
    }

    static func loadSelectedTimelineMapImages(
        entries: [DFKShareEntry],
        completion: @escaping ((light: UIImage?, dark: UIImage?)) -> Void
    ) {
        let markers = entries.compactMap { entry -> DFKShareMapSnapshotMarker? in
            guard let coordinate = entry.coordinate,
                  CLLocationCoordinate2DIsValid(coordinate),
                  abs(coordinate.latitude) > 0.000001,
                  abs(coordinate.longitude) > 0.000001 else { return nil }
            return DFKShareMapSnapshotMarker(
                coordinate: coordinate,
                iconName: entry.activityIcon ?? "mappin",
                color: UIColor(entry.activityColor ?? Color.dfkAccent),
                duration: 0,
                scale: 2.2
            )
        }
        loadMapImages(
            coordinates: markers.map(\.coordinate),
            markers: markers,
            drawsPath: false,
            completion: completion
        )
    }

    private static func widgetOffset(for date: Date) -> Int? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let target = calendar.startOfDay(for: date)
        guard let offset = calendar.dateComponents([.day], from: today, to: target).day,
              (-6 ... 0).contains(offset) else {
            return nil
        }
        return offset
    }

    private static func loadMapImages(
        coordinates: [CLLocationCoordinate2D],
        markers: [DFKShareMapSnapshotMarker],
        drawsPath: Bool = true,
        completion: @escaping ((light: UIImage?, dark: UIImage?)) -> Void
    ) {
        Task {
            let validCoordinates = coordinates.filter { coordinate in
                CLLocationCoordinate2DIsValid(coordinate) &&
                abs(coordinate.latitude) > 0.000001 &&
                abs(coordinate.longitude) > 0.000001
            }
            guard !validCoordinates.isEmpty else {
                await MainActor.run { completion((nil, nil)) }
                return
            }
            async let light = makeMapSnapshot(coordinates: validCoordinates, markers: markers, style: .light, drawsPath: drawsPath)
            async let dark = makeMapSnapshot(coordinates: validCoordinates, markers: markers, style: .dark, drawsPath: drawsPath)
            let images = await (light, dark)
            await MainActor.run {
                completion(images)
            }
        }
    }

    static func loadHeroImage(assetIDs: [String], coordinates: [CLLocationCoordinate2D], completion: @escaping (UIImage?) -> Void) {
        loadShareMedia(assetIDs: assetIDs, coordinates: coordinates) { media in
            completion(media.images.first ?? media.mapImage)
        }
    }

    /// Card-sized photos for small template slots; a full 1200 px load per
    /// slot adds up quickly across a review's many photos.
    static let sampledPhotoTargetSize = CGSize(width: 720, height: 720)

    /// A few randomly chosen photos from `assetIDs`, loaded together.
    static func loadSampledImages(assetIDs: [String], limit: Int = 3, completion: @escaping (DFKShareMedia) -> Void) {
        // The pool can hold every photo of a period; sample it off main.
        DispatchQueue.global(qos: .userInitiated).async {
            let sampled = Array(NSOrderedSet(array: assetIDs).array.compactMap { $0 as? String }.shuffled().prefix(limit))
            guard !sampled.isEmpty else {
                DispatchQueue.main.async { completion(DFKShareMedia(images: [])) }
                return
            }
            loadShareMedia(assetIDs: sampled, coordinates: [], photoTargetSize: sampledPhotoTargetSize, completion: completion)
        }
    }

    @MainActor
    static func loadSampledImages(assetIDs: [String], limit: Int = 3) async -> DFKShareMedia {
        await withCheckedContinuation { continuation in
            loadSampledImages(assetIDs: assetIDs, limit: limit) { continuation.resume(returning: $0) }
        }
    }

    static func loadFirstImage(assetIDs: [String], completion: @escaping (UIImage?) -> Void) {
        loadHeroImage(assetIDs: assetIDs, coordinates: [], completion: completion)
    }

    private static func loadMapSnapshot(coordinates: [CLLocationCoordinate2D], completion: @escaping (UIImage?) -> Void) {
        Task {
            let validCoordinates = coordinates.filter { coordinate in
                CLLocationCoordinate2DIsValid(coordinate) &&
                abs(coordinate.latitude) > 0.000001 &&
                abs(coordinate.longitude) > 0.000001
            }
            guard !validCoordinates.isEmpty else {
                await MainActor.run { completion(nil) }
                return
            }
            let image = await makeMapSnapshot(coordinates: validCoordinates, markers: [])
            await MainActor.run {
                completion(image)
            }
        }
    }

    private static func makeMapSnapshot(
        coordinates: [CLLocationCoordinate2D],
        markers: [DFKShareMapSnapshotMarker],
        style: UIUserInterfaceStyle = .unspecified,
        drawsFootprintOverlays: Bool = true,
        drawsPath: Bool = true,
        heatmapPoints: [DFKMapView.HeatmapPoint] = [],
        size: CGSize = CGSize(width: 1200, height: 720),
        spanMultiplier: CLLocationDegrees = 2.2,
        minimumSpan: CLLocationDegrees = 0.012,
        verticalCenterBias: CLLocationDegrees = 0
    ) async -> UIImage? {
        guard let region = snapshotRegion(
            for: coordinates,
            spanMultiplier: spanMultiplier,
            minimumSpan: minimumSpan,
            verticalCenterBias: verticalCenterBias
        ) else { return nil }

        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = size
        options.scale = await MainActor.run { UIScreen.main.scale }
        options.mapType = .mutedStandard
        options.showsBuildings = true
        options.pointOfInterestFilter = .includingAll
        if style != .unspecified {
            options.traitCollection = UITraitCollection(userInterfaceStyle: style)
        }

        do {
            let snapshot = try await MKMapSnapshotter(options: options).start()
            let format = UIGraphicsImageRendererFormat()
            format.scale = snapshot.image.scale
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: snapshot.image.size, format: format)

            return renderer.image { context in
                snapshot.image.draw(at: .zero)
                if drawsFootprintOverlays {
                    if drawsPath {
                        drawPath(coordinates: coordinates, snapshot: snapshot, in: context.cgContext)
                    }
                    if markers.isEmpty {
                        drawEndpointMarkers(coordinates: coordinates, snapshot: snapshot, in: context.cgContext)
                    } else {
                        drawFootprintMarkers(markers: markers, snapshot: snapshot, style: style, in: context.cgContext)
                    }
                }
                drawHeatmap(points: heatmapPoints, snapshot: snapshot, in: context.cgContext)
            }
        } catch {
            return nil
        }
    }

    private static func drawHeatmap(
        points: [DFKMapView.HeatmapPoint],
        snapshot: MKMapSnapshotter.Snapshot,
        in context: CGContext
    ) {
        for point in points {
            let mapped = snapshot.point(for: point.coordinate)
            let ratio = pow(Double(point.intensity) / Double(max(1, point.maxIntensity)), 0.4)
            let color: UIColor = ratio < 0.25 ? .systemOrange : (ratio < 0.85 ? .systemRed : UIColor(Color.dfkDeepRed))
            let radius = CGFloat(18 + ratio * 24)
            let colors = [color.withAlphaComponent(0.48).cgColor, color.withAlphaComponent(0.04).cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { continue }
            context.drawRadialGradient(
                gradient,
                startCenter: mapped,
                startRadius: 0,
                endCenter: mapped,
                endRadius: radius,
                options: []
            )
        }
    }

    private static func snapshotMarkers(from footprints: [Footprint], activities: [ActivityType]) -> [DFKShareMapSnapshotMarker] {
        var seen = Set<String>()
        return footprints.sorted { $0.startTime < $1.startTime }.compactMap { footprint in
            let coordinate = CLLocationCoordinate2D(latitude: footprint.latitude, longitude: footprint.longitude)
            guard CLLocationCoordinate2DIsValid(coordinate),
                  abs(coordinate.latitude) > 0.000001,
                  abs(coordinate.longitude) > 0.000001 else { return nil }
            let key = snapshotMarkerKey(for: footprint)
            guard !seen.contains(key) else { return nil }
            seen.insert(key)
            let activity = footprint.getActivityType(from: activities)
            return DFKShareMapSnapshotMarker(
                coordinate: coordinate,
                iconName: activity?.icon ?? FootprintIconDefaults.card,
                color: UIColor(activity?.color ?? Color.gray),
                duration: footprint.duration,
                scale: 2.2
            )
        }
    }

    private static func snapshotMarkerKey(for footprint: Footprint) -> String {
        if let placeID = footprint.placeID {
            return placeID.uuidString
        }
        let name = footprint.address?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased() ?? ""
        if !name.isEmpty {
            return name
        }
        return String(format: "%.5f,%.5f", footprint.latitude, footprint.longitude)
    }

    private static func snapshotRegion(
        for coordinates: [CLLocationCoordinate2D],
        spanMultiplier: CLLocationDegrees = 2.2,
        minimumSpan: CLLocationDegrees = 0.012,
        verticalCenterBias: CLLocationDegrees = 0
    ) -> MKCoordinateRegion? {
        guard let first = coordinates.first else { return nil }
        guard coordinates.count > 1 else {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(
                    latitude: first.latitude + minimumSpan * verticalCenterBias,
                    longitude: first.longitude
                ),
                span: MKCoordinateSpan(latitudeDelta: minimumSpan, longitudeDelta: minimumSpan)
            )
        }

        let lats = coordinates.map(\.latitude)
        let lons = coordinates.map(\.longitude)
        guard let minLat = lats.min(),
              let maxLat = lats.max(),
              let minLon = lons.min(),
              let maxLon = lons.max() else { return nil }

        let latDelta = max(minimumSpan, (maxLat - minLat) * spanMultiplier)
        let lonDelta = max(minimumSpan, (maxLon - minLon) * spanMultiplier)
        let center = CLLocationCoordinate2D(
            latitude: (minLat + maxLat) / 2 + latDelta * verticalCenterBias,
            longitude: (minLon + maxLon) / 2
        )
        return MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        )
    }

    private static func drawPath(coordinates: [CLLocationCoordinate2D], snapshot: MKMapSnapshotter.Snapshot, in context: CGContext) {
        guard coordinates.count > 1 else { return }
        let sampled = sample(coordinates, maxCount: 240)
        let points = sampled.map { snapshot.point(for: $0) }
        guard let first = points.first else { return }

        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(9)
        context.setStrokeColor(UIColor(Color.dfkAccent).withAlphaComponent(0.92).cgColor)
        context.beginPath()
        context.move(to: first)
        for point in points.dropFirst() {
            context.addLine(to: point)
        }
        context.strokePath()
        context.restoreGState()
    }

    private static func drawEndpointMarkers(coordinates: [CLLocationCoordinate2D], snapshot: MKMapSnapshotter.Snapshot, in context: CGContext) {
        let points: [CGPoint]
        if coordinates.count <= 2 {
            points = coordinates.map { snapshot.point(for: $0) }
        } else {
            points = [coordinates.first, coordinates.last].compactMap { coordinate in
                coordinate.map { snapshot.point(for: $0) }
            }
        }

        context.saveGState()
        for point in points {
            let outer = CGRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32)
            let inner = CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)
            context.setFillColor(UIColor.white.withAlphaComponent(0.95).cgColor)
            context.fillEllipse(in: outer)
            context.setFillColor(UIColor(Color.dfkAccent).cgColor)
            context.fillEllipse(in: inner)
        }
        context.restoreGState()
    }

    private static func drawFootprintMarkers(
        markers: [DFKShareMapSnapshotMarker],
        snapshot: MKMapSnapshotter.Snapshot,
        style: UIUserInterfaceStyle,
        in context: CGContext
    ) {
        let iconColor: UIColor = .white
        context.saveGState()
        for marker in markers.prefix(12) {
            let scale = marker.scale
            let point = snapshot.point(for: marker.coordinate)
            let center: CGPoint
            let radius: CGFloat
            let iconSize: CGFloat

            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 3), blur: 5, color: UIColor.black.withAlphaComponent(0.22).cgColor)

            let markerSize = 20 * scale
            radius = markerSize / 2
            iconSize = 23 * scale * 0.52
            center = CGPoint(x: point.x, y: point.y - radius * 1.4)

            let pinPath = CGMutablePath()
            pinPath.addArc(center: center, radius: radius, startAngle: 125 * .pi / 180, endAngle: 55 * .pi / 180, clockwise: false)
            pinPath.addLine(to: CGPoint(x: center.x, y: center.y + radius * 1.4))
            pinPath.closeSubpath()

            context.setFillColor(marker.color.cgColor)
            context.addPath(pinPath)
            context.fillPath()
            context.restoreGState()

            if let iconImage = UIImage(systemName: marker.iconName) {
                let image = iconImage.withTintColor(iconColor, renderingMode: .alwaysOriginal)
                let iconRect = CGRect(
                    x: center.x - iconSize / 2,
                    y: center.y - iconSize / 2,
                    width: iconSize,
                    height: iconSize
                )
                let drawScale = min(iconRect.width / image.size.width, iconRect.height / image.size.height)
                let drawSize = CGSize(width: image.size.width * drawScale, height: image.size.height * drawScale)
                image.draw(in: CGRect(
                    x: iconRect.midX - drawSize.width / 2,
                    y: iconRect.midY - drawSize.height / 2,
                    width: drawSize.width,
                    height: drawSize.height
                ))
            }

            if marker.duration >= AppConfig.shared.stayDurationThreshold {
                drawDurationBadge(
                    duration: marker.duration,
                    color: marker.color,
                    center: center,
                    radius: radius,
                    scale: scale,
                    in: context
                )
            }
        }
        context.restoreGState()
    }

    private static func drawDurationBadge(
        duration: TimeInterval,
        color: UIColor,
        center: CGPoint,
        radius: CGFloat,
        scale: CGFloat,
        in context: CGContext
    ) {
        let minutes = max(1, Int(duration / 60))
        let text: String
        if minutes >= 60 {
            let hours = Double(minutes) / 60
            text = hours >= 10 ? "\(Int(hours))小时" : String(format: "%.1f小时", hours)
        } else {
            text = "\(minutes)分钟"
        }

        let darkerColor: UIColor = {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return UIColor(hue: h, saturation: min(s * 1.1, 1), brightness: max(b - 0.30, 0), alpha: a)
        }()
        let font = UIFont.systemFont(ofSize: 6.2 * scale, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: darkerColor
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()
        let badgeWidth = textSize.width + 8
        let badgeHeight = textSize.height + 4
        let badgeY = center.y + radius - badgeHeight / 2 - 6 * scale
        let badgeRect = CGRect(x: center.x - badgeWidth / 2, y: badgeY, width: badgeWidth, height: badgeHeight)
        let badgePath = UIBezierPath(roundedRect: badgeRect, cornerRadius: 4)

        UIColor.systemBackground.setFill()
        badgePath.fill()
        color.setStroke()
        badgePath.lineWidth = 0.8 * scale
        badgePath.stroke()
        attributed.draw(in: CGRect(
            x: center.x - textSize.width / 2,
            y: badgeY + (badgeHeight - textSize.height) / 2,
            width: textSize.width,
            height: textSize.height
        ))
    }

    private static func sample(_ coordinates: [CLLocationCoordinate2D], maxCount: Int) -> [CLLocationCoordinate2D] {
        guard coordinates.count > maxCount else { return coordinates }
        let stride = Double(coordinates.count - 1) / Double(maxCount - 1)
        return (0..<maxCount).map { index in
            coordinates[min(coordinates.count - 1, Int((Double(index) * stride).rounded()))]
        }
    }
}
