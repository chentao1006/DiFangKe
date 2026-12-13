import SwiftUI
import SwiftData
import MapKit
import Photos
import CryptoKit
import Combine
import UniformTypeIdentifiers

struct TripView: View {
    var isActive = true
    @Environment(\.isLandscapePhone) private var isLandscapePhone
    @Environment(\.usesWideDuoLayout) private var usesWideDuoLayout
    @Environment(\.modelContext) private var context
    @Query(sort: \Trip.plannedStartDay, order: .reverse) private var trips: [Trip]
    @Query private var homeCities: [HomeCity]
    @Query private var tripDays: [TripDay]
    @Query private var tripCities: [TripDayCity]
    @Query private var tripItems: [TripItem]
    @State private var scanManager = TripScanManager.shared
    @State private var showingCreate = false
    @State private var showingCreatePurpose = false
    @State private var createPurpose: TripCreationPurpose?
    @State private var createdTripToArrange: Trip?
    @State private var createdTripToScrollID: UUID?
    @State private var showingOptions = false
    @State private var showingIntroduction = false
    @State private var selectedTrip: Trip?
    @State private var editorPresentation: TripEditorPresentation?
    @State private var splittingTrip: Trip?
    @State private var deletingTrip: Trip?
    @State private var isSelecting = false
    @State private var selectedTripIDs = Set<UUID>()
    @State private var confirmingDelete = false
    @State private var confirmingMerge = false
    @State private var isPhotoImportRequested = false
    @State private var isActiveCardScrolledAway = false
    @State private var listIndex = TripListIndex()
    @State private var listSaveRevision = 0
    @State private var activityStyles: [TripActivityStyle] = []
    @State private var createActivityStyles: [TripActivityStyle] = []

    // Section membership and ordering come from the background-built index;
    // the body only resolves IDs against the live query results.
    private var tripLookup: [UUID: Trip] {
        Dictionary(trips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private var activeTrip: Trip? {
        guard let id = listIndex.activeTripID else { return nil }
        return trips.first { $0.id == id }
    }
    private func plannedTrips(in lookup: [UUID: Trip]) -> [Trip] {
        listIndex.plannedTripIDs.compactMap { lookup[$0] }
    }
    private func yearSections(in lookup: [UUID: Trip]) -> [TripYearSection] {
        listIndex.yearSections.compactMap { section in
            let trips = section.tripIDs.compactMap { lookup[$0] }
            return trips.isEmpty ? nil : TripYearSection(year: section.year, trips: trips)
        }
    }
    private var listIndexKey: TripListIndexKey {
        TripListIndexKey(
            tripCount: trips.count,
            dayCount: tripDays.count,
            cityCount: tripCities.count,
            itemCount: tripItems.count,
            homeCount: homeCities.count,
            saveRevision: listSaveRevision
        )
    }
    /// Saves to the trip store from any context (editor, scanner, background
    /// work) rebuild the list index. The filter runs on the posting thread.
    private var tripStoreDidSave: Publishers.ReceiveOn<Publishers.Filter<NotificationCenter.Publisher>, RunLoop> {
        let container = context.container
        return NotificationCenter.default.publisher(for: ModelContext.didSave)
            .filter { ($0.object as? ModelContext)?.container === container }
            .receive(on: RunLoop.main)
    }
    private var tripGridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
            count: UIDevice.current.userInterfaceIdiom == .pad ? 3 : (usesWideDuoLayout || isLandscapePhone ? 2 : 1)
        )
    }

    var body: some View {
        let lookup = tripLookup
        let plannedList = plannedTrips(in: lookup)
        ScrollViewReader { listProxy in
        ScrollView {
            LazyVStack(spacing: 14, pinnedViews: [.sectionHeaders]) {
                if let activeTrip {
                    LazyVGrid(columns: tripGridColumns, alignment: .leading, spacing: 14) {
                        TripListCard(
                            trip: activeTrip,
                            homeCity: homeCities.first,
                            activityStyle: activityStyle(for: activeTrip),
                            model: listIndex.cards[activeTrip.id],
                            prominent: true,
                            isSelecting: isSelecting,
                            isSelected: selectedTripIDs.contains(activeTrip.id)
                        ) {
                            selectOrOpen(activeTrip)
                        } onSelectionTap: {
                            toggleSelection(activeTrip)
                        }
                        .contextMenu {
                            tripContextMenu(for: activeTrip)
                        }
                        .id(activeTrip.id)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: ActiveTripBottomPreferenceKey.self,
                                    value: proxy.frame(in: .named("tripScroll")).maxY
                                )
                            }
                        }
                    }
                    .padding(.horizontal)
                }

                if !plannedList.isEmpty {
                    Section {
                        LazyVGrid(columns: tripGridColumns, alignment: .leading, spacing: 14) {
                            ForEach(plannedList) { trip in
                                TripListCard(
                                    trip: trip,
                                    homeCity: homeCities.first,
                                    activityStyle: activityStyle(for: trip),
                                    model: listIndex.cards[trip.id],
                                    prominent: false,
                                    isSelecting: isSelecting,
                                    isSelected: selectedTripIDs.contains(trip.id)
                                ) {
                                    selectOrOpen(trip)
                                } onSelectionTap: {
                                    toggleSelection(trip)
                                }
                                .contextMenu { tripContextMenu(for: trip) }
                                .id(trip.id)
                            }
                        }
                        .padding(.horizontal)
                    } header: {
                        Text("计划行程")
                            .font(.title2.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .dfkDetailMaterial(in: Capsule())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.vertical, 4)
                    }
                }

                ForEach(yearSections(in: lookup)) { section in
                    Section {
                        LazyVGrid(columns: tripGridColumns, alignment: .leading, spacing: 14) {
                            ForEach(section.trips) { trip in
                                TripListCard(
                                    trip: trip,
                                    homeCity: homeCities.first,
                                    activityStyle: activityStyle(for: trip),
                                    model: listIndex.cards[trip.id],
                                    prominent: false,
                                    isSelecting: isSelecting,
                                    isSelected: selectedTripIDs.contains(trip.id)
                                ) {
                                    selectOrOpen(trip)
                                } onSelectionTap: {
                                    toggleSelection(trip)
                                }
                                .contextMenu {
                                    tripContextMenu(for: trip)
                                }
                                .id(trip.id)
                            }
                        }
                        .padding(.horizontal)
                    } header: {
                        Text(verbatim: "\(section.year)年")
                            .font(.title2.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .dfkDetailMaterial(in: Capsule())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.vertical, 4)
                    }
                }

                if trips.isEmpty {
                    ContentUnavailableView(
                        "还没有行程",
                        systemImage: "map",
                        description: Text("从照片导入足迹，或点右上角创建第一段行程。")
                    )
                    .padding(.top, 80)
                }

                if scanManager.isScanning {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在整理行程…")
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
                }
            }
            .padding(.bottom, 40)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .refreshable {
            await scanManager.scanMissingTrips()
        }
        .coordinateSpace(name: "tripScroll")
        .onPreferenceChange(ActiveTripBottomPreferenceKey.self) { bottom in
            // Only the threshold crossing matters; avoid invalidating the
            // list on every scroll frame.
            let scrolledAway = bottom < 12
            if isActiveCardScrolledAway != scrolledAway { isActiveCardScrolledAway = scrolledAway }
        }
        .onChange(of: listIndex.tripIDsKey) { _, _ in
            guard let tripID = createdTripToScrollID,
                  tripLookup[tripID] != nil else { return }
            Task { @MainActor in
                await Task.yield()
                withAnimation(.easeInOut) {
                    listProxy.scrollTo(tripID, anchor: .center)
                }
                createdTripToScrollID = nil
            }
        }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let activeTrip, isActiveCardScrolledAway, !isSelecting {
                Button {
                    selectedTrip = activeTrip
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(.green).frame(width: 8, height: 8)
                        Text(activeTrip.title).fontWeight(.semibold).lineLimit(1)
                        Text("· \(activeTripDayText(activeTrip))")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .padding(.horizontal)
                    .frame(height: 46)
                    .background(.regularMaterial)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottom) { Divider() }
            }
        }
        .navigationTitle(isSelecting ? "已选择 \(selectedTripIDs.count) 项" : "出行")
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                if isSelecting {
                    Button(selectedTripIDs.count == trips.count ? "取消全选" : "全选") {
                        selectedTripIDs = selectedTripIDs.count == trips.count ? [] : Set(trips.map(\.id))
                    }
                } else {
                    Button { isPhotoImportRequested = true } label: {
                        Image(systemName: "square.and.arrow.down.badge.clock")
                    }
                    .accessibilityLabel("从照片导入足迹")
                    .disabled(scanManager.recordModelContainer == nil)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isSelecting {
                    Button("完成") { endSelection() }
                } else {
                    Button {
                        createActivityStyles = activityStyles
                        showingCreatePurpose = true
                    } label: {
                        Label("创建行程", systemImage: "plus")
                    }
                    .confirmationDialog("创建行程", isPresented: $showingCreatePurpose, titleVisibility: .visible) {
                        Button("规划一次出行") {
                            createPurpose = .planned
                            showingCreate = true
                        }
                        Button("补记过去行程") {
                            createPurpose = .historical
                            showingCreate = true
                        }
                        Button("取消", role: .cancel) { }
                    }
                    Button { showingOptions = true } label: {
                        Label("出行设置", systemImage: "slider.horizontal.3")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting {
                HStack(spacing: 12) {
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Label("删除", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(selectedTripIDs.isEmpty)

                    Button { confirmingMerge = true } label: {
                        Label("合并", systemImage: "arrow.triangle.merge")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedTripIDs.count < 2)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .sheet(isPresented: $showingCreate, onDismiss: {
            createPurpose = nil
            if let trip = createdTripToArrange {
                createdTripToArrange = nil
                editorPresentation = TripEditorPresentation(trip: trip, mode: .itinerary)
            }
        }) {
            if createPurpose == .planned {
                PlanTripCreateView {
                    createdTripToScrollID = $0.id
                    createdTripToArrange = $0
                }
            } else {
                CreateTripView(activityStyles: createActivityStyles, forcesHistorical: true) {
                    createdTripToScrollID = $0.id
                }
            }
        }
        .sheet(isPresented: $showingOptions) { TripOptionsView() }
        .sheet(item: $editorPresentation) { presentation in
            IsolatedTripEditorHost(
                container: context.container,
                tripID: presentation.trip.id,
                mode: presentation.mode
            )
                .presentationDetents(
                    presentation.mode == .itinerary
                        ? [.large]
                        : presentation.mode == .basic
                        ? [.fraction(0.72)]
                        : [.large]
                )
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $splittingTrip) { trip in
            TripSplitView(
                trip: trip,
                days: tripDays.filter { $0.tripID == trip.id },
                cities: tripCities
            ) { secondStartDay in
                splitTrip(trip, secondStartDay: secondStartDay)
            }
        }
        .photoImportFlow(
            isRequested: $isPhotoImportRequested,
            modelContainer: scanManager.recordModelContainer
        )
        .fullScreenCover(item: $selectedTrip) { selected in
            let currentTrip = trips.first(where: { $0.id == selected.id }) ?? selected
            if currentTrip.state == .planned || currentTrip.state == .active {
                PlannedTripDetailView(trip: currentTrip) { selectedTrip = nil }
            } else {
                TripDetailView(trip: currentTrip) { selectedTrip = nil }
            }
        }
        .onChange(of: isActive) { _, isActive in
            // Deep links (including Live Activity taps) switch to Records
            // while this full-screen cover can still be presented. Dismiss it
            // with the tab transition so the Records timeline is never layered
            // over a stale trip detail.
            if !isActive {
                selectedTrip = nil
            }
        }
        .onAppear {
            openRequestedTripIfNeeded()
            scanManager.refreshActiveTripProgress()
        }
        .onChange(of: scanManager.requestedTripID) { _, _ in openRequestedTripIfNeeded() }
        .onChange(of: listIndex.tripIDsKey) { _, _ in openRequestedTripIfNeeded() }
        .sheet(isPresented: $showingIntroduction) {
            TripIntroductionView {
                scanManager.scanIfNeeded(force: true)
            }
        }
        .alert(
            "删除所选的 \(selectedTripIDs.count) 个行程？",
            isPresented: $confirmingDelete
        ) {
            Button("删除行程", role: .destructive) { deleteSelectedTrips() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("所选行程将从出行列表中删除，原来的足迹、交通和照片仍会保留。")
        }
        .alert(
            "删除行程？",
            isPresented: Binding(
                get: { deletingTrip != nil },
                set: { if !$0 { deletingTrip = nil } }
            ),
            presenting: deletingTrip
        ) { trip in
            Button("删除行程", role: .destructive) {
                deleteTrips(ids: [trip.id])
                deletingTrip = nil
            }
            Button("取消", role: .cancel) { deletingTrip = nil }
        } message: { trip in
            Text("“\(trip.title)”将从出行列表中删除，原来的足迹、交通和照片仍会保留。")
        }
        .confirmationDialog(
            "合并所选的 \(selectedTripIDs.count) 个行程？",
            isPresented: $confirmingMerge,
            titleVisibility: .visible
        ) {
            Button("合并行程") { mergeSelectedTrips() }
        } message: {
            Text("所选行程将合成一段，日期、城市、照片和备注都会保留。")
        }
        .task {
            refreshScheduledTripStates()
            activityStyles = await TripScanManager.shared.activityStyles()
            if !UserDefaults.standard.bool(forKey: "tripIntroductionCompleted") {
                showingIntroduction = true
            } else {
                scanManager.scanIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            DFKMapSnapshotCache.shared.removeAllMemoryImages()
            PhotoService.shared.clearTransientCaches()
            scanManager.pauseForAppBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshScheduledTripStates()
            scanManager.resumeAfterAppForeground()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshScheduledTripStates()
        }
        .onChange(of: listIndex.lifecycleSignature) { _, _ in
            refreshScheduledTripStates()
        }
        .onReceive(tripStoreDidSave) { _ in listSaveRevision &+= 1 }
        .task(id: listIndexKey) {
            await rebuildListIndex()
        }
    }

    @MainActor
    private func rebuildListIndex() async {
        // O(n) value copy on the main thread; grouping, sorting and digests run detached.
        let snapshot = TripListSnapshot(
            trips: trips,
            days: tripDays,
            cities: tripCities,
            items: tripItems,
            home: homeCities.first
        )
        let index = await Task.detached(priority: .userInitiated) {
            TripListIndex.build(from: snapshot)
        }.value
        guard !Task.isCancelled else { return }
        listIndex = index
    }

    private func activityStyle(for trip: Trip) -> TripActivityStyle? {
        guard let value = trip.activityTypeValue else { return nil }
        return activityStyles.first { $0.id == value || $0.name == value }
    }


    private func activeTripDayText(_ trip: Trip) -> String {
        let start = Calendar.current.startOfDay(for: trip.actualStartedAt ?? trip.plannedStartDay)
        let days = max(1, (Calendar.current.dateComponents([.day], from: start, to: Date()).day ?? 0) + 1)
        return "第\(days)天"
    }

    private func refreshScheduledTripStates() {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        var changed = false

        for trip in trips where trip.datesUserEdited && (trip.kind == .planned || trip.state == .planned) {
            if trip.state == .planned,
               trip.actualStartedAt == nil,
               trip.actualEndedAt != nil,
               trip.endReasonRaw == TripEndReason.corrected.rawValue {
                continue
            }
            let start = calendar.startOfDay(for: trip.plannedStartDay)
            let end = calendar.startOfDay(for: trip.plannedEndDay)
            let state: TripState
            let kind: TripKind

            if end < today {
                state = .historical
                kind = .historical
            } else if start <= today {
                state = .active
                kind = .planned
            } else {
                state = .planned
                kind = .planned
            }

            guard trip.state != state || trip.kind != kind else { continue }
            trip.state = state
            trip.kind = kind
            if state == .active, trip.actualStartedAt == nil {
                trip.actualStartedAt = start
            } else if state == .planned {
                trip.actualStartedAt = nil
                trip.actualEndedAt = nil
            }
            trip.updatedAt = Date()
            changed = true
        }

        if changed {
            try? context.save()
            scanManager.refreshActiveTripProgress()
        }
    }

    private func openRequestedTripIfNeeded() {
        guard isActive,
              let requestedID = scanManager.requestedTripID,
              let trip = trips.first(where: { $0.id == requestedID }) else { return }
        selectedTrip = trip
        scanManager.consumeRequestedTripID()
    }

    private func selectOrOpen(_ trip: Trip) {
        guard isSelecting else {
            selectedTrip = trip
            return
        }
        if selectedTripIDs.contains(trip.id) { selectedTripIDs.remove(trip.id) }
        else { selectedTripIDs.insert(trip.id) }
    }

    private func beginSelection(with trip: Trip) {
        isSelecting = true
        selectedTripIDs = [trip.id]
    }

    @ViewBuilder
    private func tripContextMenu(for trip: Trip) -> some View {
        Button {
            beginSelection(with: trip)
        } label: {
            Label("选择", systemImage: "checkmark.circle")
        }

        if trip.state == .planned || trip.state == .active {
            Button {
                editorPresentation = TripEditorPresentation(trip: trip, mode: .basic)
            } label: {
                Label("基本信息", systemImage: "info.circle")
            }
            Button {
                editorPresentation = TripEditorPresentation(trip: trip, mode: .itinerary)
            } label: {
                Label("行程安排", systemImage: tripItinerarySymbolName)
            }
        } else {
            Button {
                editorPresentation = TripEditorPresentation(trip: trip, mode: nil)
            } label: {
                Label("编辑", systemImage: "pencil")
            }
        }

        if canSplit(trip) {
            Button {
                splittingTrip = trip
            } label: {
                Label("拆分", systemImage: "scissors")
            }
        }

        Divider()

        Button(role: .destructive) {
            deletingTrip = trip
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private func toggleSelection(_ trip: Trip) {
        if !isSelecting {
            beginSelection(with: trip)
        } else if selectedTripIDs.contains(trip.id) {
            selectedTripIDs.remove(trip.id)
        } else {
            selectedTripIDs.insert(trip.id)
        }
    }

    private func endSelection() {
        isSelecting = false
        selectedTripIDs.removeAll()
    }

    private func deleteSelectedTrips() {
        deleteTrips(ids: selectedTripIDs)
        endSelection()
    }

    private func deleteTrips(ids tripIDs: Set<UUID>) {
        let selected = trips.filter { tripIDs.contains($0.id) }
        scanManager.suppressAutomaticRegeneration(for: selected)
        let selectedDays = fetchDays(tripIDs: tripIDs)
        let dayIDs = Set(selectedDays.map(\.id))
        fetchItems(dayIDs: dayIDs).forEach { context.delete($0) }
        fetchCities(dayIDs: dayIDs).forEach { context.delete($0) }
        selectedDays.forEach { context.delete($0) }
        selected.forEach { scanManager.endTripProgressActivity(for: $0.id) }
        selected.forEach { context.delete($0) }
        try? context.save()
        Task { await TripAIConversationStore.shared.remove(tripIDs: tripIDs) }
    }

    private func canSplit(_ trip: Trip) -> Bool {
        listIndex.splittableTripIDs.contains(trip.id)
    }

    private func splitTrip(_ trip: Trip, secondStartDay: Date) {
        let calendar = Calendar.autoupdatingCurrent
        let splitDay = calendar.startOfDay(for: secondStartDay)
        let days = fetchDays(tripIDs: [trip.id]).sorted { $0.day < $1.day }
        let firstDays = days.filter { calendar.startOfDay(for: $0.day) < splitDay }
        let secondDays = days.filter { calendar.startOfDay(for: $0.day) >= splitDay }
        guard !firstDays.isEmpty, !secondDays.isEmpty,
              let firstEndDay = calendar.date(byAdding: .day, value: -1, to: splitDay) else { return }

        scanManager.suppressAutomaticRegeneration(for: [trip])
        let tripDayIDs = Set(days.map(\.id))
        let cities = fetchCities(dayIDs: tripDayIDs)
        let items = fetchItems(dayIDs: tripDayIDs)
        let originalTitle = trip.title
        let originalEndDay = trip.plannedEndDay
        let originalActualStartedAt = trip.actualStartedAt
        let originalActualEndedAt = trip.actualEndedAt
        let originalEndReasonRaw = trip.endReasonRaw
        let newTrip = Trip(
            title: originalTitle,
            notes: trip.notes,
            kind: trip.kind,
            state: trip.state,
            origin: .manual,
            plannedStartDay: splitDay,
            plannedEndDay: originalEndDay
        )
        newTrip.activityTypeValue = trip.activityTypeValue
        newTrip.homeCityKeyAtCreation = trip.homeCityKeyAtCreation
        newTrip.titleUserEdited = trip.titleUserEdited
        newTrip.datesUserEdited = trip.datesUserEdited
        newTrip.citiesUserEdited = trip.citiesUserEdited
        newTrip.coverTypeRaw = trip.coverTypeRaw
        newTrip.coverPhotoIdentifier = trip.coverPhotoIdentifier
        newTrip.endReasonRaw = originalEndReasonRaw
        newTrip.createdAt = Date()
        newTrip.updatedAt = Date()
        context.insert(newTrip)

        secondDays.forEach { $0.tripID = newTrip.id }
        for (index, day) in firstDays.enumerated() { day.orderIndex = index }
        for (index, day) in secondDays.enumerated() { day.orderIndex = index }

        trip.plannedEndDay = firstEndDay
        trip.originRaw = TripOrigin.manual.rawValue
        trip.datesUserEdited = newTrip.datesUserEdited
        trip.endReasonRaw = nil
        trip.updatedAt = Date()

        if !trip.titleUserEdited {
            trip.title = title(for: firstDays, cities: cities, fallback: originalTitle)
            newTrip.title = title(for: secondDays, cities: cities, fallback: originalTitle)
        }

        let firstDayIDs = Set(firstDays.map(\.id))
        let secondDayIDs = Set(secondDays.map(\.id))
        let firstItems = items.filter { firstDayIDs.contains($0.tripDayID) }
        let secondItems = items.filter { secondDayIDs.contains($0.tripDayID) }
        trip.actualStartedAt = originalActualStartedAt
        trip.actualEndedAt = firstItems.compactMap { $0.endTime ?? $0.startTime }.max()
            ?? originalActualEndedAt.flatMap { $0 < splitDay ? $0 : nil }
        newTrip.actualStartedAt = secondItems.compactMap(\.startTime).min()
            ?? originalActualStartedAt.flatMap { $0 >= splitDay ? $0 : nil }
        newTrip.actualEndedAt = originalActualEndedAt

        applyDateDerivedState(to: trip)
        applyDateDerivedState(to: newTrip)
        try? context.save()
    }

    private func title(for days: [TripDay], cities: [TripDayCity], fallback: String) -> String {
        let title = uniqueJoined(
            days.sorted { $0.day < $1.day }.flatMap { day in
                cities.filter { $0.tripDayID == day.id }
                    .sorted { $0.orderIndex < $1.orderIndex }
                    .map(\.cityName)
            },
            separator: "、"
        )
        return title.isEmpty ? fallback : title
    }

    private func mergeSelectedTrips() {
        let selected = trips.filter { selectedTripIDs.contains($0.id) }
            .sorted { $0.plannedStartDay < $1.plannedStartDay }
        guard let target = selected.first, selected.count > 1 else { return }
        let sources = Array(selected.dropFirst())
        // Only the selected trips' rows are fetched; nothing else is touched.
        let allDays = fetchDays(tripIDs: Set(selected.map(\.id)))
        let selectedDayIDs = Set(allDays.map(\.id))
        let allCities = fetchCities(dayIDs: selectedDayIDs)
        let allItems = fetchItems(dayIDs: selectedDayIDs)
        var targetDays = allDays.filter { $0.tripID == target.id }
        let calendar = Calendar.autoupdatingCurrent

        for source in sources {
            for sourceDay in allDays where sourceDay.tripID == source.id {
                if let existingDay = targetDays.first(where: { calendar.isDate($0.day, inSameDayAs: sourceDay.day) }) {
                    existingDay.notes = mergedText(existingDay.notes, sourceDay.notes)
                    var cityKeys = Set(allCities.filter { $0.tripDayID == existingDay.id }.map(cityKey))
                    for city in allCities where city.tripDayID == sourceDay.id {
                        if cityKeys.insert(cityKey(city)).inserted { city.tripDayID = existingDay.id }
                        else { context.delete(city) }
                    }
                    var itemKeys = Set(allItems.filter { $0.tripDayID == existingDay.id }.map(itemKey))
                    for item in allItems where item.tripDayID == sourceDay.id {
                        if itemKeys.insert(itemKey(item)).inserted { item.tripDayID = existingDay.id }
                        else { context.delete(item) }
                    }
                    context.delete(sourceDay)
                } else {
                    sourceDay.tripID = target.id
                    targetDays.append(sourceDay)
                }
            }
            context.delete(source)
        }

        target.title = mergedTripTitle(selected.map(\.title))
        target.notes = uniqueJoined(selected.map(\.notes), separator: "\n\n")
        target.activityTypeValue = selected.compactMap(\.activityTypeValue).first
        target.plannedStartDay = selected.map(\.plannedStartDay).min() ?? target.plannedStartDay
        target.plannedEndDay = selected.map(\.plannedEndDay).max() ?? target.plannedEndDay
        var cursor = calendar.startOfDay(for: target.plannedStartDay)
        let finalDay = calendar.startOfDay(for: target.plannedEndDay)
        while cursor <= finalDay {
            if !targetDays.contains(where: { calendar.isDate($0.day, inSameDayAs: cursor) }) {
                let day = TripDay(tripID: target.id, day: cursor, orderIndex: targetDays.count)
                context.insert(day)
                targetDays.append(day)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        target.actualStartedAt = selected.compactMap(\.actualStartedAt).min()
        target.actualEndedAt = selected.compactMap(\.actualEndedAt).max()
        target.originRaw = selected.contains { $0.originRaw == TripOrigin.manual.rawValue }
            ? TripOrigin.manual.rawValue : TripOrigin.automatic.rawValue
        target.titleUserEdited = selected.contains { $0.titleUserEdited }
        target.datesUserEdited = true
        target.citiesUserEdited = selected.contains { $0.citiesUserEdited }
        applyDateDerivedState(to: target)
        if target.state == .active, target.actualStartedAt == nil { target.actualStartedAt = target.plannedStartDay }
        target.updatedAt = Date()
        for (index, day) in targetDays.sorted(by: { $0.day < $1.day }).enumerated() { day.orderIndex = index }
        for day in targetDays {
            for (index, city) in allCities.filter({ $0.tripDayID == day.id }).sorted(by: { $0.orderIndex < $1.orderIndex }).enumerated() {
                city.orderIndex = index
            }
            for (index, item) in allItems.filter({ $0.tripDayID == day.id }).sorted(by: {
                ($0.startTime ?? .distantPast) < ($1.startTime ?? .distantPast)
            }).enumerated() {
                item.orderIndex = index
            }
        }
        try? context.save()
        endSelection()
    }

    private func applyDateDerivedState(to trip: Trip) {
        let today = Calendar.autoupdatingCurrent.startOfDay(for: Date())
        if trip.plannedEndDay < today { trip.state = .historical; trip.kind = .historical }
        else if trip.plannedStartDay <= today { trip.state = .active; trip.kind = .historical }
        else { trip.state = .planned; trip.kind = .planned }
    }

    private func fetchDays(tripIDs: Set<UUID>) -> [TripDay] {
        let ids = Array(tripIDs)
        return (try? context.fetch(FetchDescriptor<TripDay>(predicate: #Predicate { ids.contains($0.tripID) }))) ?? []
    }
    private func fetchCities(dayIDs: Set<UUID>) -> [TripDayCity] {
        let ids = Array(dayIDs)
        return (try? context.fetch(FetchDescriptor<TripDayCity>(predicate: #Predicate { ids.contains($0.tripDayID) }))) ?? []
    }
    private func fetchItems(dayIDs: Set<UUID>) -> [TripItem] {
        let ids = Array(dayIDs)
        return (try? context.fetch(FetchDescriptor<TripItem>(predicate: #Predicate { ids.contains($0.tripDayID) }))) ?? []
    }
    private func cityKey(_ city: TripDayCity) -> String {
        tripCityIdentityKey(identifier: city.cityIdentifier, countryCode: city.countryCode, cityName: city.cityName)
    }
    private func itemKey(_ item: TripItem) -> String {
        if let id = item.sourceFootprintID { return "f:\(id)" }
        if let id = item.sourceTransportRecordID { return "t:\(id)" }
        return "\(item.kindRaw)|\(item.startTime?.timeIntervalSince1970 ?? 0)|\(item.placeName ?? "")|\(item.lineName ?? "")"
    }
    private func uniqueJoined(_ values: [String], separator: String) -> String {
        var seen = Set<String>()
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: separator)
    }
    private func mergedTripTitle(_ titles: [String]) -> String {
        let separators = CharacterSet(charactersIn: "、,，·")
        let parts = titles.flatMap { title in
            title.components(separatedBy: separators)
        }
        return uniqueJoined(parts, separator: "、")
    }
    private func mergedText(_ target: String, _ source: String) -> String {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !target.contains(value) else { return target }
        return target.isEmpty ? value : "\(target)\n\n\(value)"
    }
}

private struct TripSplitView: View {
    @Environment(\.dismiss) private var dismiss
    let trip: Trip
    let days: [TripDay]
    let cities: [TripDayCity]
    let onSplit: (Date) -> Void
    @State private var secondStartDay: Date
    @State private var isSplitting = false

    private let calendar = Calendar.autoupdatingCurrent

    init(trip: Trip, days: [TripDay], cities: [TripDayCity], onSplit: @escaping (Date) -> Void) {
        self.trip = trip
        self.days = days
        self.cities = cities
        self.onSplit = onSplit
        let start = Calendar.autoupdatingCurrent.startOfDay(for: trip.plannedStartDay)
        _secondStartDay = State(initialValue: Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1, to: start) ?? start)
    }

    private var earliestDay: Date {
        let start = calendar.startOfDay(for: trip.plannedStartDay)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start
    }

    private var latestDay: Date {
        calendar.startOfDay(for: trip.plannedEndDay)
    }

    private var firstSegmentDays: [TripDay] {
        days.filter { calendar.startOfDay(for: $0.day) < calendar.startOfDay(for: secondStartDay) }
    }

    private var secondSegmentDays: [TripDay] {
        days.filter { calendar.startOfDay(for: $0.day) >= calendar.startOfDay(for: secondStartDay) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(
                        "第二段开始日期",
                        selection: $secondStartDay,
                        in: earliestDay...latestDay,
                        displayedComponents: .date
                    )
                } footer: {
                    Text("这一天及之后的行程内容会移到第二段，原来的足迹、交通和照片不会改变。")
                }
                Section("拆分预览") {
                    segmentPreview(
                        title: "第一段",
                        start: calendar.startOfDay(for: trip.plannedStartDay),
                        end: calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: secondStartDay)) ?? trip.plannedStartDay,
                        days: firstSegmentDays
                    )
                    segmentPreview(
                        title: "第二段",
                        start: calendar.startOfDay(for: secondStartDay),
                        end: calendar.startOfDay(for: trip.plannedEndDay),
                        days: secondSegmentDays
                    )
                }
            }
            .navigationTitle("拆分行程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("拆分") {
                        guard !isSplitting else { return }
                        isSplitting = true
                        onSplit(calendar.startOfDay(for: secondStartDay))
                        dismiss()
                    }
                    .disabled(isSplitting)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func segmentPreview(title: String, start: Date, end: Date, days: [TripDay]) -> some View {
        let cityNames = orderedCityNames(for: days)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Text(dateRangeText(start, end)).foregroundStyle(.secondary)
            }
            if cityNames.isEmpty {
                Text("暂无城市").font(.subheadline).foregroundStyle(.tertiary)
            } else {
                Text(cityNames.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func orderedCityNames(for days: [TripDay]) -> [String] {
        var seen = Set<String>()
        return days.sorted { $0.day < $1.day }.flatMap { day in
            cities.filter { $0.tripDayID == day.id }
                .sorted { $0.orderIndex < $1.orderIndex }
        }.map(\.cityName).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func dateRangeText(_ start: Date, _ end: Date) -> String {
        let format = Date.FormatStyle.dateTime.year().month().day()
        return calendar.isDate(start, inSameDayAs: end)
            ? start.formatted(format)
            : "\(start.formatted(format))–\(end.formatted(format))"
    }
}

private struct ActiveTripBottomPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct TripYearSection: Identifiable {
    let year: Int
    let trips: [Trip]
    var id: Int { year }
}

/// Value copy of a stop the list card shows for the active trip's next leg.
struct TripCardStop: Sendable, Equatable {
    let id: UUID
    let placeName: String?
    let address: String?
    let cityName: String?
    let notes: String
    let latitude: Double?
    let longitude: Double?
    let transportTypeRaw: String?
}

/// Everything a list card derives from the trip's days, cities and items,
/// computed once per data change off the main thread.
struct TripCardModel: Sendable {
    let cityNames: [String]
    let mapItems: [TripCardMapInput.Item]
    let mapCities: [TripCardMapInput.City]
    let footprintIDs: [UUID]
    let actualDayRequests: [TripActualDayRequest]
    let includesHomeCityActualItems: Bool
    let usesPlannedStopMarkers: Bool
    let nextStop: TripCardStop?
    let previousStop: TripCardStop?
    /// Stable digest of every input the card map depends on.
    let signature: String
}

private struct TripYearIDSection: Sendable {
    let year: Int
    let tripIDs: [UUID]
}

private struct TripListIndexKey: Equatable {
    let tripCount: Int
    let dayCount: Int
    let cityCount: Int
    let itemCount: Int
    let homeCount: Int
    let saveRevision: Int
}

/// Value snapshot of the trip list queries. Copied on the main thread once per
/// data change; all grouping and sorting happens in `TripListIndex.build`.
private struct TripListSnapshot: Sendable {
    struct TripRow: Sendable {
        let id: UUID
        let kind: TripKind
        let state: TripState
        let kindRaw: String
        let stateRaw: String
        let plannedStartDay: Date
        let plannedEndDay: Date
        let originRaw: String
        let datesUserEdited: Bool
    }

    struct DayRow: Sendable {
        let id: UUID
        let tripID: UUID
        let day: Date
        let orderIndex: Int
        let timeZoneIdentifier: String
    }

    struct CityRow: Sendable {
        let id: UUID
        let tripDayID: UUID
        let orderIndex: Int
        let city: TripCardMapInput.City
    }

    struct ItemRow: Sendable {
        let id: UUID
        let tripDayID: UUID
        let orderIndex: Int
        let planStatusRaw: String
        let placeName: String?
        let address: String?
        let notes: String
        let sourceFootprintID: UUID?
        let mapItem: TripCardMapInput.Item
    }

    struct HomeRow: Sendable {
        let cityName: String
        let countryCode: String
        let latitude: Double?
        let longitude: Double?
    }

    let trips: [TripRow]
    let days: [DayRow]
    let cities: [CityRow]
    let items: [ItemRow]
    let home: HomeRow?

    @MainActor
    init(trips: [Trip], days: [TripDay], cities: [TripDayCity], items: [TripItem], home: HomeCity?) {
        self.trips = trips.map {
            TripRow(
                id: $0.id,
                kind: $0.kind,
                state: $0.state,
                kindRaw: $0.kindRaw,
                stateRaw: $0.stateRaw,
                plannedStartDay: $0.plannedStartDay,
                plannedEndDay: $0.plannedEndDay,
                originRaw: $0.originRaw,
                datesUserEdited: $0.datesUserEdited
            )
        }
        self.days = days.map {
            DayRow(id: $0.id, tripID: $0.tripID, day: $0.day, orderIndex: $0.orderIndex, timeZoneIdentifier: $0.timeZoneIdentifier)
        }
        self.cities = cities.map {
            CityRow(id: $0.id, tripDayID: $0.tripDayID, orderIndex: $0.orderIndex, city: TripCardMapInput.City($0))
        }
        self.items = items.map {
            ItemRow(
                id: $0.id,
                tripDayID: $0.tripDayID,
                orderIndex: $0.orderIndex,
                planStatusRaw: $0.planStatusRaw,
                placeName: $0.placeName,
                address: $0.address,
                notes: $0.notes,
                sourceFootprintID: $0.sourceFootprintID,
                mapItem: TripCardMapInput.Item($0)
            )
        }
        self.home = home.map {
            HomeRow(cityName: $0.cityName, countryCode: $0.countryCode, latitude: $0.latitude, longitude: $0.longitude)
        }
    }
}

private struct TripListIndex: Sendable {
    var cards: [UUID: TripCardModel] = [:]
    var activeTripID: UUID?
    var plannedTripIDs: [UUID] = []
    var yearSections: [TripYearIDSection] = []
    var splittableTripIDs: Set<UUID> = []
    var lifecycleSignature = 0
    var tripIDsKey = 0

    static func build(from snapshot: TripListSnapshot) -> TripListIndex {
        let calendar = Calendar.autoupdatingCurrent
        let daysByTrip = Dictionary(grouping: snapshot.days, by: \.tripID)
        let citiesByDay = Dictionary(grouping: snapshot.cities, by: \.tripDayID)
            .mapValues { $0.sorted { $0.orderIndex < $1.orderIndex } }
        let itemsByDay = Dictionary(grouping: snapshot.items, by: \.tripDayID)
        let homePart = snapshot.home.map { "\($0.countryCode)|\($0.cityName)|\($0.latitude ?? 0)|\($0.longitude ?? 0)" } ?? ""

        var index = TripListIndex()
        for trip in snapshot.trips {
            let unorderedDays = daysByTrip[trip.id] ?? []
            let tripDays = unorderedDays.sorted {
                $0.day == $1.day ? $0.orderIndex < $1.orderIndex : $0.day < $1.day
            }
            var dayOrder: [UUID: Int] = [:]
            for (offset, day) in tripDays.enumerated() where dayOrder[day.id] == nil {
                dayOrder[day.id] = offset
            }
            let tripCities = tripDays.flatMap { citiesByDay[$0.id] ?? [] }
            var seenNames = Set<String>()
            let cityNames = tripCities.compactMap { row -> String? in
                let name = row.city.cityName.trimmingCharacters(in: .whitespacesAndNewlines)
                return !name.isEmpty && seenNames.insert(name).inserted ? name : nil
            }
            var seenDayIDs = Set<UUID>()
            let tripItems = tripDays
                .filter { seenDayIDs.insert($0.id).inserted }
                .flatMap { itemsByDay[$0.id] ?? [] }
                .sorted {
                    let leftDay = dayOrder[$0.tripDayID] ?? .max
                    let rightDay = dayOrder[$1.tripDayID] ?? .max
                    return leftDay == rightDay ? $0.orderIndex < $1.orderIndex : leftDay < rightDay
                }
            let actualDayRequests = trip.kind == .historical ? unorderedDays.map {
                TripActualDayRequest(id: $0.id, day: $0.day, timeZoneIdentifier: $0.timeZoneIdentifier)
            } : []
            let stopKind = TripItemKind.stop.rawValue
            let nextIndex = tripItems.firstIndex {
                $0.mapItem.kindRaw == stopKind && $0.planStatusRaw == "planned"
            }
            let previousRow = nextIndex.flatMap { index in
                index > 0 ? tripItems[..<index].last { $0.mapItem.kindRaw == stopKind } : nil
            }
            let usesPlannedStopMarkers = trip.kind == .planned

            let itemPart = tripItems.map { row in
                let item = row.mapItem
                return "\(row.id)|\(item.latitude ?? 0)|\(item.longitude ?? 0)|\(item.activityTypeValue ?? "")|\(item.transportTypeRaw ?? "")|\(row.sourceFootprintID?.uuidString ?? "")|\(item.sourceTransportRecordID?.uuidString ?? "")"
            }.joined(separator: ";")
            let cityPart = tripCities.map { "\($0.id)|\($0.city.latitude ?? 0)|\($0.city.longitude ?? 0)" }.joined(separator: ";")
            let dayPart = actualDayRequests.map { "\($0.id)|\($0.day.timeIntervalSinceReferenceDate)|\($0.timeZoneIdentifier)" }.joined(separator: ";")
            let signatureSource = "\(itemPart)#\(cityPart)#\(dayPart)#\(homePart)#plannedMarkers=\(usesPlannedStopMarkers)"
            let signature = SHA256.hash(data: Data(signatureSource.utf8))
                .map { String(format: "%02x", $0) }
                .joined()

            index.cards[trip.id] = TripCardModel(
                cityNames: cityNames,
                mapItems: tripItems.map(\.mapItem),
                mapCities: tripCities.map(\.city),
                footprintIDs: tripItems.compactMap(\.sourceFootprintID),
                actualDayRequests: actualDayRequests,
                includesHomeCityActualItems: trip.originRaw == TripOrigin.manual.rawValue,
                usesPlannedStopMarkers: usesPlannedStopMarkers,
                nextStop: nextIndex.map { stop(from: tripItems[$0]) },
                previousStop: previousRow.map(stop(from:)),
                signature: signature
            )

            if trip.kind == .historical, trip.state == .historical {
                let start = calendar.startOfDay(for: trip.plannedStartDay)
                let end = calendar.startOfDay(for: trip.plannedEndDay)
                if start < end && unorderedDays.contains(where: { calendar.startOfDay(for: $0.day) > start }) {
                    index.splittableTripIDs.insert(trip.id)
                }
            }
        }

        index.activeTripID = snapshot.trips.first { $0.state == .active }?.id
        index.plannedTripIDs = snapshot.trips.filter { $0.state == .planned }.sorted {
            if $0.datesUserEdited != $1.datesUserEdited { return $0.datesUserEdited }
            return $0.plannedStartDay < $1.plannedStartDay
        }.map(\.id)
        let remainingTrips = snapshot.trips.filter { $0.state != .active && $0.state != .planned }
            .sorted { $0.plannedStartDay > $1.plannedStartDay }
        let grouped = Dictionary(grouping: remainingTrips) {
            calendar.component(.year, from: $0.plannedStartDay)
        }
        index.yearSections = grouped.keys.sorted(by: >).map {
            TripYearIDSection(year: $0, tripIDs: (grouped[$0] ?? []).map(\.id))
        }

        var lifecycleHasher = Hasher()
        for trip in snapshot.trips where trip.datesUserEdited {
            lifecycleHasher.combine(trip.id)
            lifecycleHasher.combine(trip.kindRaw)
            lifecycleHasher.combine(trip.stateRaw)
            lifecycleHasher.combine(trip.plannedStartDay)
            lifecycleHasher.combine(trip.plannedEndDay)
        }
        index.lifecycleSignature = lifecycleHasher.finalize()
        var idHasher = Hasher()
        for trip in snapshot.trips { idHasher.combine(trip.id) }
        index.tripIDsKey = idHasher.finalize()
        return index
    }

    private static func stop(from row: TripListSnapshot.ItemRow) -> TripCardStop {
        TripCardStop(
            id: row.id,
            placeName: row.placeName,
            address: row.address,
            cityName: row.mapItem.cityName,
            notes: row.notes,
            latitude: row.mapItem.latitude,
            longitude: row.mapItem.longitude,
            transportTypeRaw: row.mapItem.transportTypeRaw
        )
    }
}

private struct TripListCard: View {
    let trip: Trip
    let homeCity: HomeCity?
    let activityStyle: TripActivityStyle?
    let model: TripCardModel?
    let prominent: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onSelectionTap: () -> Void
    @State private var activeRoute: TripPlannedRoute?
    private var cityNames: [String] { model?.cityNames ?? [] }

    private var nextStop: TripCardStop? {
        guard prominent else { return nil }
        return model?.nextStop
    }

    private var previousStop: TripCardStop? {
        guard nextStop != nil else { return nil }
        return model?.previousStop
    }

    private var activeRouteOrigin: TripPlanOrigin? {
        if let previousStop,
           let latitude = previousStop.latitude,
           let longitude = previousStop.longitude {
            return TripPlanOrigin(
                name: previousStop.placeName ?? previousStop.address ?? previousStop.cityName ?? "上一站",
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            )
        }
        guard let homeCity,
              let latitude = homeCity.latitude,
              let longitude = homeCity.longitude else { return nil }
        return TripPlanOrigin(
            name: homeCity.cityName.isEmpty ? "常居地" : homeCity.cityName,
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        )
    }

    private var nextStopTitle: String {
        guard let nextStop else { return "行程进行中" }
        return nextStop.placeName ?? nextStop.address ?? nextStop.cityName ?? "地点"
    }

    private var activeRouteKey: String {
        guard let nextStop, let activeRouteOrigin else { return "none" }
        return "\(activeRouteOrigin.name)|\(activeRouteOrigin.coordinate.latitude),\(activeRouteOrigin.coordinate.longitude)|\(nextStop.id)|\(nextStop.transportTypeRaw ?? "")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TripListCardHero(
                layoutSeed: trip.id.uuidString,
                model: model,
                homeCity: homeCity.map(TripHomeCitySnapshot.init),
                cardColor: cardColor
            )
                .frame(height: (prominent ? 154 : 132) + 36)
                .padding(.bottom, -36)
                .zIndex(0)
            VStack(alignment: .leading, spacing: prominent ? 12 : 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(trip.title.isEmpty ? "未命名行程" : trip.title)
                        .font(prominent ? .title2.bold() : .headline)
                        .lineLimit(2)
                    Spacer()
                }
                if !cityNames.isEmpty || activityStyle != nil {
                    HStack(spacing: 10) {
                        if !cityNames.isEmpty {
                            Label(cityNames.joined(separator: " · "), systemImage: "mappin.and.ellipse")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if let activityStyle {
                            Label(activityStyle.name, systemImage: activityStyle.icon)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color(hex: activityStyle.colorHex) ?? .secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                if trip.kind != .planned || trip.datesUserEdited {
                    HStack {
                        Label(dateRangeText, systemImage: "calendar")
                        Spacer()
                        Text(dayCountText)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                if trip.state == .planned {
                    HStack {
                        if trip.datesUserEdited {
                            Text(plannedStatusText)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.dfkAccent)
                        }
                        Spacer()
                    }
                }
                if prominent {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(.green.opacity(0.09))
                        .frame(height: 76)
                        .overlay {
                            HStack(spacing: 10) {
                                Image(systemName: nextStop?.transportTypeRaw.flatMap(TransportType.init(rawValue:))?.icon ?? "mappin.circle.fill")
                                    .foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(nextStopTitle)
                                        .fontWeight(.semibold)
                                        .lineLimit(1)
                                    Text(activeRouteText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                            }
                            .padding()
                        }
                }
            }
            .padding()
            .zIndex(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture(perform: onSelect)
        .overlay(alignment: .topLeading) {
            if isSelecting {
                Button(action: onSelectionTap) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.dfkAccent : .primary)
                        .frame(width: 36, height: 36)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? "取消选择行程" : "选择行程")
                .padding(12)
            }
        }
        .task(id: activeRouteKey) {
            guard prominent,
                  let origin = activeRouteOrigin,
                  let destination = nextStop,
                  let destinationLatitude = destination.latitude,
                  let destinationLongitude = destination.longitude,
                  destination.transportTypeRaw?.isEmpty == false else {
                activeRoute = nil
                return
            }
            let routes = await TencentTripDirections.routes(
                from: origin.coordinate,
                to: CLLocationCoordinate2D(latitude: destinationLatitude, longitude: destinationLongitude),
                transportTypeRaw: destination.transportTypeRaw
            )
            let preferredIndex = TripRouteOptionSelectionStore.selectedIndex(
                for: destination.id,
                optionCount: routes.count
            )
            activeRoute = routes.indices.contains(preferredIndex) ? routes[preferredIndex] : nil
        }
    }

    private var activeRouteText: String {
        guard let nextStop else { return "查看地图与行程安排" }
        if let route = activeRoute {
            return tripRouteSummaryText(route, transportTypeRaw: nextStop.transportTypeRaw)
        }
        if let activeRouteOrigin {
            return tripPlanTransportSummary(destination: nextStop, origin: activeRouteOrigin)
        }
        return nextStop.address?.nilIfEmpty ?? nextStop.notes.nilIfEmpty ?? "查看地图与行程安排"
    }

    private var cardColor: Color {
        Color(uiColor: .secondarySystemGroupedBackground)
    }

    private var dateRangeText: String {
        let startFormatter = DateFormatter()
        startFormatter.locale = Locale(identifier: "zh_CN")
        startFormatter.dateFormat = "M月d日"
        let endFormatter = DateFormatter()
        endFormatter.locale = Locale(identifier: "zh_CN")
        endFormatter.dateFormat = "M月d日"
        if Calendar.current.isDate(trip.plannedStartDay, inSameDayAs: trip.plannedEndDay) {
            return startFormatter.string(from: trip.plannedStartDay)
        }
        return "\(startFormatter.string(from: trip.plannedStartDay))—\(endFormatter.string(from: trip.plannedEndDay))"
    }

    private var dayCountText: String {
        let calendar = Calendar.autoupdatingCurrent
        let start = calendar.startOfDay(for: trip.plannedStartDay)
        let end = calendar.startOfDay(for: trip.plannedEndDay)
        let count = max(1, (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1)
        return "共\(count)天"
    }

    private var plannedStatusText: String {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let start = calendar.startOfDay(for: trip.plannedStartDay)
        let offset = calendar.dateComponents([.day], from: today, to: start).day ?? 0
        if offset > 0 { return "还有\(offset)天" }
        if offset == 0 { return "今天出发" }
        return "尚未开始"
    }
}

private struct TripListCardHero: View {
    let layoutSeed: String
    let model: TripCardModel?
    let homeCity: TripHomeCitySnapshot?
    let cardColor: Color
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var photoService = PhotoService.shared
    @State private var preparedMap: (signature: String, content: TripCardMapContent)?
    @State private var mapImage: UIImage?
    @State private var photos: [UIImage] = []
    @State private var renderSize: CGSize = .zero
    @State private var isVisible = false
    @State private var inferredRoutesRevision = TransportRouteCompletion.revision

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .trailing) {
                Group {
                    if let mapImage {
                        Image(uiImage: mapImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        cardColor.overlay {
                            Image(systemName: "map")
                                .font(.largeTitle)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()

                LinearGradient(
                    colors: [.clear, cardColor.opacity(0.2), cardColor],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: proxy.size.width, height: proxy.size.height)
                .allowsHitTesting(false)

                if !photos.isEmpty {
                    TripListPhotoStack(images: photos, layoutSeed: layoutSeed)
                        .padding(.trailing, 12)
                        .padding(.top, 18)
                        .offset(y: -8)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .onAppear {
                isVisible = true
                updateRenderSize(proxy.size)
            }
            .onDisappear {
                isVisible = false
            }
            .onChange(of: proxy.size) { _, size in updateRenderSize(size) }
        }
        .onReceive(NotificationCenter.default.publisher(for: TransportRouteCompletion.didChange)) { _ in
            inferredRoutesRevision = TransportRouteCompletion.revision
        }
        .task(id: "\(model?.signature ?? "")|photos:\(photoService.identifierResolutionRevision)|routes:\(inferredRoutesRevision)") {
            guard let model else { return }
            let actualDayRequests = model.actualDayRequests
            let actualSnapshots: [TripActualItemSnapshot]
            if actualDayRequests.isEmpty { actualSnapshots = [] }
            else {
                actualSnapshots = await TripScanManager.shared.actualItems(
                    for: actualDayRequests,
                    includingHomeCity: model.includesHomeCityActualItems
                )
            }
            let footprintIDs = actualDayRequests.isEmpty
                ? model.footprintIDs
                : actualSnapshots.compactMap(\.sourceFootprintID)
            let mapContent = await loadTripCardMapContent(input: TripCardMapInput(
                items: model.mapItems,
                cities: model.mapCities,
                homeCity: homeCity,
                usesPlannedStopMarkers: model.usesPlannedStopMarkers,
                actualSnapshots: actualDayRequests.isEmpty ? nil : actualSnapshots
            ))
            guard !Task.isCancelled else { return }
            preparedMap = ("\(model.signature)|routes:\(inferredRoutesRevision)", mapContent)
            let loadedAssetIDs: [String]
            if actualDayRequests.isEmpty {
                loadedAssetIDs = await TripScanManager.shared.tripCardPhotoAssetIDs(
                    for: footprintIDs,
                    perFootprintLimit: .max,
                    totalLimit: .max
                )
            } else {
                let snapshotAssetIDs = await Task.detached(priority: .utility) {
                    var seenAssetIDs = Set<String>()
                    return actualSnapshots
                        .flatMap(\.photoAssetIDs)
                        .filter { seenAssetIDs.insert($0).inserted }
                }.value
                if snapshotAssetIDs.isEmpty {
                    loadedAssetIDs = await TripScanManager.shared.tripCardPhotoAssetIDs(
                        for: footprintIDs,
                        perFootprintLimit: .max,
                        totalLimit: .max
                    )
                } else {
                    loadedAssetIDs = snapshotAssetIDs
                }
            }
            let displayableAssetIDs = await PhotoService.shared.displayableAssetIDsAsync(loadedAssetIDs)
            let seed = layoutSeed
            let sampledAssetIDs = await Task.detached(priority: .utility) {
                Self.sampledPhotoAssetIDs(from: displayableAssetIDs, limit: 5, layoutSeed: seed)
            }.value
            let loadedPhotos = await TripListPhotoLoader.images(for: sampledAssetIDs)
            guard !Task.isCancelled else { return }
            photos = loadedPhotos
        }
        .task(id: "\(preparedMap?.signature ?? "")|\(colorScheme)|\(BrowseMapSettings.shared.value.cacheKey)|\(Int(renderSize.width.rounded()))x\(Int(renderSize.height.rounded()))") {
            guard let preparedMap, renderSize.width > 1, renderSize.height > 1 else { return }
            let mapContent = preparedMap.content
            let renderedMap = await TripListCardMapRenderer.image(
                signature: preparedMap.signature,
                stopCoordinates: mapContent.stopCoordinates,
                stopMarkers: mapContent.stopMarkers,
                routeSegments: mapContent.routeSegments,
                transportMarkers: mapContent.transportMarkers,
                renderSize: renderSize,
                colorScheme: colorScheme,
                preferences: BrowseMapSettings.shared.value
            )
            guard !Task.isCancelled else { return }
            mapImage = renderedMap
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active, !isVisible else { return }
            // Foreground scrolling must not throw completed work away. Only
            // retained rows outside the viewport release images in background;
            // visible cards stay intact for the app-switcher snapshot.
            mapImage = nil
            photos.removeAll(keepingCapacity: false)
        }
    }

    private func updateRenderSize(_ size: CGSize) {
        guard abs(renderSize.width - size.width) > 1 || abs(renderSize.height - size.height) > 1 else { return }
        renderSize = size
    }

    nonisolated private static func sampledPhotoAssetIDs(from assetIDs: [String], limit: Int, layoutSeed: String) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        let uniqueAssetIDs = assetIDs.filter { seen.insert($0).inserted }
        // Rank each asset once instead of hashing inside the comparator.
        let candidates = uniqueAssetIDs
            .map { (assetID: $0, rank: stablePhotoRank($0, layoutSeed: layoutSeed)) }
            .sorted { $0.rank < $1.rank }
            .map(\.assetID)
        return Array(candidates.prefix(limit))
    }

    nonisolated private static func stablePhotoRank(_ assetID: String, layoutSeed: String) -> UInt64 {
        var value: UInt64 = 14_695_981_039_346_656_037
        for scalar in "\(layoutSeed)|\(assetID)".unicodeScalars {
            value ^= UInt64(scalar.value)
            value &*= 1_099_511_628_211
        }
        return value
    }

}

private struct TripMapStopCoordinate {
    let cityName: String?
    let countryCode: String?
    let latitude: Double
    let longitude: Double
    let activityTypeValue: String?
    let sequenceNumber: Int?
}

struct TripCardMapStopMarker {
    let itemID: UUID?
    let coordinate: CLLocationCoordinate2D
    let icon: String
    let tint: Color
    let sequenceNumber: Int?
    let isHome: Bool
}

struct TripCardMapTransportMarker {
    let coordinate: CLLocationCoordinate2D
    let icon: String
    let travelsWest: Bool
}

struct TripCardMapContent {
    let stopCoordinates: [CLLocationCoordinate2D]
    let stopMarkers: [TripCardMapStopMarker]
    let routeSegments: [TripMapRouteSegment]
    let transportMarkers: [TripCardMapTransportMarker]
}

/// Value snapshot of the home city so home matching can run off the main thread.
struct TripHomeCitySnapshot: Sendable, Hashable {
    let cityName: String
    let countryCode: String

    init(cityName: String, countryCode: String) {
        self.cityName = cityName
        self.countryCode = countryCode
    }

    init(_ homeCity: HomeCity) {
        cityName = homeCity.cityName
        countryCode = homeCity.countryCode
    }
}

/// Value snapshot of the inputs the trip card map needs, built once on the
/// main thread (or in a background index) so the geometry work runs detached.
struct TripCardMapInput: Sendable {
    struct Item: Sendable {
        let kindRaw: String
        let cityName: String?
        let countryCode: String?
        let latitude: Double?
        let longitude: Double?
        let activityTypeValue: String?
        let sourceTransportRecordID: UUID?
        let transportTypeRaw: String?
    }

    struct City: Sendable {
        let cityName: String
        let countryCode: String
        let latitude: Double?
        let longitude: Double?
    }

    let items: [Item]
    let cities: [City]
    let homeCity: TripHomeCitySnapshot?
    let usesPlannedStopMarkers: Bool
    let actualSnapshots: [TripActualItemSnapshot]?

    init(
        items: [Item],
        cities: [City],
        homeCity: TripHomeCitySnapshot?,
        usesPlannedStopMarkers: Bool,
        actualSnapshots: [TripActualItemSnapshot]?
    ) {
        self.items = items
        self.cities = cities
        self.homeCity = homeCity
        self.usesPlannedStopMarkers = usesPlannedStopMarkers
        self.actualSnapshots = actualSnapshots
    }

    var transportIDs: Set<UUID> {
        if let actualSnapshots {
            return Set(actualSnapshots.compactMap(\.sourceTransportRecordID))
        }
        return Set(items.compactMap(\.sourceTransportRecordID))
    }
}

extension TripCardMapInput.Item {
    init(_ item: TripItem) {
        self.init(
            kindRaw: item.kindRaw,
            cityName: item.cityName,
            countryCode: item.countryCode,
            latitude: item.latitude,
            longitude: item.longitude,
            activityTypeValue: item.activityTypeValue,
            sourceTransportRecordID: item.sourceTransportRecordID,
            transportTypeRaw: item.transportTypeRaw
        )
    }
}

extension TripCardMapInput.City {
    init(_ city: TripDayCity) {
        self.init(
            cityName: city.cityName,
            countryCode: city.countryCode,
            latitude: city.latitude,
            longitude: city.longitude
        )
    }
}

/// Shared by the trip list card and trip share so both draw the same map.
/// `actualSnapshots` is non-nil for historical trips, matching the list card.
@MainActor
private func loadTripCardMapContent(input: TripCardMapInput) async -> TripCardMapContent {
    async let routes = TripScanManager.shared.transportRoutes(for: input.transportIDs)
    async let activityStyles = TripScanManager.shared.activityStyles()
    let routeDictionary = await routes
    let loadedStyles = await activityStyles
    // Coordinate filtering, home matching and route segmentation run off the main thread.
    return await Task.detached(priority: .utility) {
        buildTripCardMapContent(input: input, routeDictionary: routeDictionary, loadedStyles: loadedStyles)
    }.value
}

private func buildTripCardMapContent(
    input: TripCardMapInput,
    routeDictionary: [UUID: [CodableCoordinate]],
    loadedStyles: [TripActivityStyle]
) -> TripCardMapContent {
    let items = input.items
    let cities = input.cities
    let homeCity = input.homeCity
    let usesPlannedStopMarkers = input.usesPlannedStopMarkers
    let actualSnapshots = input.actualSnapshots
    let itemStops: [TripMapStopCoordinate]
    if let actualSnapshots {
        itemStops = actualSnapshots.compactMap { item in
            guard item.kind == .stop, let latitude = item.latitude, let longitude = item.longitude else { return nil }
            return TripMapStopCoordinate(cityName: item.cityName, countryCode: item.countryCode, latitude: latitude, longitude: longitude, activityTypeValue: item.activityTypeValue, sequenceNumber: nil)
        }
    } else {
        var stopNumber = 0
        itemStops = items.compactMap { item in
            guard item.kindRaw == TripItemKind.stop.rawValue else { return nil }
            stopNumber += 1
            guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
            return TripMapStopCoordinate(
                cityName: item.cityName,
                countryCode: item.countryCode,
                latitude: latitude,
                longitude: longitude,
                activityTypeValue: item.activityTypeValue,
                sequenceNumber: usesPlannedStopMarkers ? stopNumber : nil
            )
        }
    }
    let cityStops = cities.compactMap { city -> TripMapStopCoordinate? in
        guard let latitude = city.latitude, let longitude = city.longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        guard coordinate.isRenderableMapCoordinate else { return nil }
        return TripMapStopCoordinate(
            cityName: city.cityName,
            countryCode: city.countryCode,
            latitude: latitude,
            longitude: longitude,
            activityTypeValue: nil,
            sequenceNumber: nil
        )
    }
    // Match the detail map: newly created trips can have recognised city
    // coordinates before their stop snapshots arrive, so the card uses those
    // cities instead of falling through to the empty-map placeholder.
    let displayedStops = itemStops.isEmpty ? cityStops : itemStops
    let itemCoordinates = displayedStops.compactMap { stop -> CLLocationCoordinate2D? in
        let coordinate = CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return coordinate
    }
    let nonHomeItemCoordinates = displayedStops.compactMap { stop -> CLLocationCoordinate2D? in
        let coordinate = CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return tripCityMatchesHome(cityName: stop.cityName, countryCode: stop.countryCode, homeCity: homeCity) ? nil : coordinate
    }
    let nonHomeCityCoordinates = cities.compactMap { city -> CLLocationCoordinate2D? in
        guard let latitude = city.latitude, let longitude = city.longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return tripCityMatchesHome(cityName: city.cityName, countryCode: city.countryCode, homeCity: homeCity) ? nil : coordinate
    }
    // Planned trips show the actual itinerary extent. Historical cards keep
    // home out of the frame when away content exists, but a manually dated
    // in-city trip must fall back to its real home-city footprints instead of
    // becoming an empty-map placeholder.
    let hasAwayContent = !nonHomeItemCoordinates.isEmpty || !nonHomeCityCoordinates.isEmpty
    let stopCoordinates = usesPlannedStopMarkers
        ? itemCoordinates
        : (!nonHomeCityCoordinates.isEmpty
            ? nonHomeCityCoordinates
            : (!nonHomeItemCoordinates.isEmpty ? nonHomeItemCoordinates : itemCoordinates))
    var styleByValue: [String: TripActivityStyle] = [:]
    for style in loadedStyles {
        styleByValue[style.id] = style
        styleByValue[style.name] = style
    }
    let stopMarkers = displayedStops.compactMap { stop -> TripCardMapStopMarker? in
        let coordinate = CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
        guard coordinate.isRenderableMapCoordinate,
              usesPlannedStopMarkers
                || !tripCityMatchesHome(cityName: stop.cityName, countryCode: stop.countryCode, homeCity: homeCity)
                || !hasAwayContent else { return nil }
        let style = usesPlannedStopMarkers ? nil : stop.activityTypeValue.flatMap { styleByValue[$0] }
        return TripCardMapStopMarker(
            itemID: nil,
            coordinate: coordinate,
            // A footprint without an activity is a plain pin in the theme colour.
            icon: usesPlannedStopMarkers ? FootprintIconDefaults.map : (style?.icon ?? FootprintIconDefaults.map),
            tint: usesPlannedStopMarkers ? Color.dfkAccent : (style.flatMap { Color(hex: $0.colorHex) } ?? Color.dfkAccent),
            sequenceNumber: stop.sequenceNumber,
            isHome: tripCityMatchesHome(cityName: stop.cityName, countryCode: stop.countryCode, homeCity: homeCity)
        )
    }
    var transportTypeByID: [UUID: String] = [:]
    if let actualSnapshots {
        for item in actualSnapshots {
            if let sourceID = item.sourceTransportRecordID { transportTypeByID[sourceID] = item.transportTypeRaw ?? "" }
        }
    } else {
        for item in items {
            if let sourceID = item.sourceTransportRecordID { transportTypeByID[sourceID] = item.transportTypeRaw ?? "" }
        }
    }
    // Each route is segmented and smoothed once; both the drawn segments and
    // the transport markers read from the same result, in dictionary order.
    let segmentsBySource = routeDictionary.map { sourceID, points in
        (sourceID: sourceID, segments: TripMapRouteSegment.make(sourceID: sourceID, points: points, typeRaw: transportTypeByID[sourceID]))
    }
    let routeSegments = segmentsBySource.flatMap(\.segments)
    let transportMarkers = segmentsBySource.compactMap { entry -> TripCardMapTransportMarker? in
        let coordinates = entry.segments
            .flatMap(\.coordinates)
            .filter(\.isRenderableMapCoordinate)
        guard let midpoint = coordinates.distanceMidpoint else { return nil }
        let icon = TransportType(rawValue: transportTypeByID[entry.sourceID] ?? "")?.icon ?? "arrow.triangle.swap"
        return TripCardMapTransportMarker(
            coordinate: midpoint,
            icon: icon,
            travelsWest: coordinates.travelsWest
        )
    }
    return TripCardMapContent(
        stopCoordinates: stopCoordinates,
        stopMarkers: stopMarkers,
        routeSegments: routeSegments,
        transportMarkers: transportMarkers
    )
}

private func tripCityMatchesHome(cityName: String?, countryCode: String?, homeCity: HomeCity?) -> Bool {
    tripCityMatchesHome(cityName: cityName, countryCode: countryCode, homeCity: homeCity.map(TripHomeCitySnapshot.init))
}

private func tripCityMatchesHome(cityName: String?, countryCode: String?, homeCity: TripHomeCitySnapshot?) -> Bool {
    guard let homeCity else { return false }
    let normalizedCity = cityName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let normalizedHomeCity = homeCity.cityName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard let normalizedCity, !normalizedCity.isEmpty, normalizedCity == normalizedHomeCity else { return false }
    let normalizedCountry = countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    let normalizedHomeCountry = homeCity.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    return normalizedCountry == nil
        || normalizedCountry?.isEmpty == true
        || normalizedHomeCountry.isEmpty
        || normalizedCountry == normalizedHomeCountry
}

private struct TripListPhotoStack: View {
    let images: [UIImage]
    let layoutSeed: String

    var body: some View {
        let rows = imageRows
        VStack(alignment: .trailing, spacing: -28) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(spacing: -20) {
                    ForEach(Array(row.enumerated()), id: \.offset) { columnIndex, image in
                        let index = rowIndex * 3 + columnIndex
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 52, height: 52)
                            .clipped()
                            .overlay {
                                Rectangle()
                                    .strokeBorder(Color.white, lineWidth: 2)
                            }
                            .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                            .rotationEffect(.degrees(rotation(for: index)))
                            .offset(offset(for: index))
                            .zIndex(Double(index))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(width: 196, height: 148, alignment: .bottomTrailing)
    }

    private var imageRows: [[UIImage]] {
        stride(from: 0, to: min(images.count, 5), by: 3).map { start in
            Array(images[start..<min(start + 3, min(images.count, 5))])
        }
    }

    private func rotation(for index: Int) -> Double {
        Double(-15 + randomUnit(index: index, salt: 1) * 30)
    }

    private func offset(for index: Int) -> CGSize {
        CGSize(
            width: -14 + randomUnit(index: index, salt: 2) * 28,
            height: -10 + randomUnit(index: index, salt: 3) * 20
        )
    }

    private func randomUnit(index: Int, salt: UInt64) -> CGFloat {
        var value: UInt64 = 14_695_981_039_346_656_037
        for scalar in layoutSeed.unicodeScalars {
            value ^= UInt64(scalar.value)
            value &*= 1_099_511_628_211
        }
        value ^= UInt64(index + 1) &* 0x9E3779B97F4A7C15
        value ^= salt &* 0xBF58476D1CE4E5B9
        value ^= value >> 30
        value &*= 0xBF58476D1CE4E5B9
        value ^= value >> 27
        value &*= 0x94D049BB133111EB
        value ^= value >> 31
        return CGFloat(value % 10_000) / 9_999
    }
}

private enum TripListPhotoLoader {
    private static let imageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 40
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func images(
        for assetIDs: [String],
        limit: Int = 5,
        targetSize: CGSize = CGSize(width: 180, height: 228)
    ) async -> [UIImage] {
        guard !assetIDs.isEmpty else { return [] }
        var result: [UIImage] = []
        for id in assetIDs {
            guard result.count < max(0, limit) else { break }
            guard let image = await image(for: id, targetSize: targetSize) else { continue }
            result.append(image)
        }
        return result
    }

    /// `allowsDegraded: false` waits for the full-quality image, as share
    /// cards do; list cards take the first (possibly degraded) delivery.
    static func image(for assetID: String, targetSize: CGSize, allowsDegraded: Bool = true) async -> UIImage? {
        let cacheKey = "\(assetID)|\(Int(targetSize.width.rounded()))x\(Int(targetSize.height.rounded()))|\(allowsDegraded)"
        if let cached = imageCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        return await withCheckedContinuation { continuation in
            var hasResumed = false
            PhotoService.shared.loadImage(
                for: assetID,
                targetSize: targetSize,
                contentMode: .aspectFit
            ) { image, exists, _, isDegraded in
                guard !hasResumed else { return }
                if let image, allowsDegraded || !isDegraded {
                    let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
                    imageCache.setObject(image, forKey: cacheKey as NSString, cost: cost)
                    hasResumed = true
                    continuation.resume(returning: image)
                } else if !exists || !isDegraded {
                    hasResumed = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

enum TripListCardMapRenderer {
    @MainActor
    static func image(
        signature: String,
        stopCoordinates: [CLLocationCoordinate2D],
        stopMarkers: [TripCardMapStopMarker],
        routeSegments: [TripMapRouteSegment],
        transportMarkers: [TripCardMapTransportMarker],
        renderSize: CGSize,
        colorScheme: ColorScheme,
        focusesContentLeft: Bool = true,
        stopMarkerScale: CGFloat = 1,
        routeLineScale: CGFloat = 1,
        preferences: BrowseMapPreferences = BrowseMapPreferences()
    ) async -> UIImage? {
        let colorScheme = preferences.scheme ?? colorScheme
        let key = "trip-record-map-style-v7|\(preferences.cacheKey)|\(focusesContentLeft)|\(stopMarkerScale)|\(routeLineScale)|\(signature)|\(Int(renderSize.width.rounded()))x\(Int(renderSize.height.rounded()))|\(colorScheme)|routes:\(TransportRouteCompletion.revision)"
        if let cached = DFKMapSnapshotCache.shared.image(for: key) { return cached }
        // Camera framing over every coordinate runs off the main thread.
        guard let mapRect = await Task.detached(priority: .utility, operation: {
            Self.cameraMapRect(
                stopCoordinates: stopCoordinates,
                routeSegments: routeSegments,
                focusesContentLeft: focusesContentLeft
            )
        }).value else { return nil }
        let options = MKMapSnapshotter.Options()
        if preferences.theme != .standard || preferences.places != .page {
            options.preferredConfiguration = preferences.configuration(defaultFilter: nil)
        }
        options.mapRect = mapRect
        options.size = renderSize
        let screenScale = min(UIScreen.main.scale, 2)
        options.scale = screenScale
        options.traitCollection = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        let renderedStopMarkers = stopMarkers.compactMap { marker -> (CLLocationCoordinate2D, UIImage)? in
            let content = Group {
                if let sequenceNumber = marker.sequenceNumber {
                    TripPlanSequenceMarker(
                        number: sequenceNumber,
                        size: ContinuousTimelineLayout.markerSize,
                        isEmphasized: true
                    )
                } else {
                    TimelineFootprintMarker(icon: marker.icon, tint: marker.tint)
                }
            }
            .padding(6)
            .environment(\.colorScheme, colorScheme)
            let renderer = ImageRenderer(content: content)
            // Rendered at the enlarged size's resolution so it stays sharp.
            renderer.scale = UIScreen.main.scale * stopMarkerScale
            return renderer.uiImage.map { (marker.coordinate, $0) }
        }
        let renderedTransportMarkers = transportMarkers.compactMap { marker -> (CLLocationCoordinate2D, UIImage, String)? in
            let renderer = ImageRenderer(
                content: TimelineTransportMarker(icon: marker.icon, tint: preferences.color())
                    .scaleEffect(x: marker.travelsWest ? -1 : 1, y: 1)
                    .padding(6)
                    .environment(\.colorScheme, colorScheme)
            )
            renderer.scale = UIScreen.main.scale
            return renderer.uiImage.map { (marker.coordinate, $0, marker.icon) }
        }
        let routeColor = UIColor(Color.dfkAccent).resolvedColor(with: options.traitCollection)
        // Route path drawing and marker compositing run off the main thread;
        // only the SwiftUI marker rendering above needs the main actor.
        let image = await Task.detached(priority: .userInitiated) {
            Self.composite(
                snapshot: snapshot,
                routeSegments: routeSegments,
                renderedTransportMarkers: renderedTransportMarkers,
                renderedStopMarkers: renderedStopMarkers,
                stopMarkerScale: stopMarkerScale,
                routeLineScale: routeLineScale,
                preferences: preferences,
                routeColor: routeColor,
                colorScheme: colorScheme
            )
        }.value
        DFKMapSnapshotCache.shared.setImage(image, for: key)
        return image
    }

    private static func cameraMapRect(
        stopCoordinates: [CLLocationCoordinate2D],
        routeSegments: [TripMapRouteSegment],
        focusesContentLeft: Bool
    ) -> MKMapRect? {
        let routeCoordinates = routeSegments.flatMap(\.coordinates)
        let cameraCoordinates = stopCoordinates.isEmpty ? routeCoordinates : stopCoordinates
        guard !cameraCoordinates.isEmpty else { return nil }
        var mapRect = MKMapRect.null
        for coordinate in cameraCoordinates {
            let point = MKMapPoint(coordinate)
            mapRect = mapRect.union(MKMapRect(x: point.x, y: point.y, width: 0, height: 0))
        }
        let minimumSpan: Double = 3_000
        if mapRect.width < minimumSpan { mapRect = mapRect.insetBy(dx: -(minimumSpan - mapRect.width) / 2, dy: 0) }
        if mapRect.height < minimumSpan { mapRect = mapRect.insetBy(dx: 0, dy: -(minimumSpan - mapRect.height) / 2) }
        mapRect = mapRect.insetBy(dx: -mapRect.width * 0.26, dy: -mapRect.height * 0.32)
        // Photos occupy the right side of the card, so place the geographic
        // content in the unobscured left side of the rendered snapshot.
        if focusesContentLeft {
            mapRect = mapRect.offsetBy(dx: mapRect.width * 0.14, dy: 0)
        }
        return mapRect
    }

    private static func composite(
        snapshot: MKMapSnapshotter.Snapshot,
        routeSegments: [TripMapRouteSegment],
        renderedTransportMarkers: [(CLLocationCoordinate2D, UIImage, String)],
        renderedStopMarkers: [(CLLocationCoordinate2D, UIImage)],
        stopMarkerScale: CGFloat,
        routeLineScale: CGFloat,
        preferences: BrowseMapPreferences,
        routeColor: UIColor,
        colorScheme: ColorScheme
    ) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: snapshot.image.size)
        return renderer.image { context in
            snapshot.image.draw(at: .zero)
            context.cgContext.setLineCap(.round)
            context.cgContext.setLineJoin(.round)
            for segment in routeSegments where segment.coordinates.count > 1 {
                let path = UIBezierPath()
                for (index, coordinate) in segment.coordinates.enumerated() {
                    let point = snapshot.point(for: coordinate)
                    index == 0 ? path.move(to: point) : path.addLine(to: point)
                }
                UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light).performAsCurrent {
                    preferences.draw(path, baseWidth: segment.isDashed ? 1.1 : 2.5,
                                     dash: segment.isDashed ? [4, 4] : [],
                                     baseAlpha: segment.isDashed ? 0.4 : 0.65,
                                     baseColor: routeColor, scale: routeLineScale)
                }
            }
            // Transport icons go under the stops; touching same-type icons
            // are drawn once. Marker images carry 6pt padding on each side.
            let transportPoints = renderedTransportMarkers.map { snapshot.point(for: $0.0) }
            let keptTransports = MapTransportIconMerge.keptIndices(
                points: transportPoints,
                types: renderedTransportMarkers.map(\.2),
                diameter: ContinuousTimelineLayout.markerSize - 4
            )
            for index in keptTransports {
                let markerImage = renderedTransportMarkers[index].1
                let point = transportPoints[index]
                markerImage.draw(at: CGPoint(x: point.x - markerImage.size.width / 2, y: point.y - markerImage.size.height / 2))
            }
            for (coordinate, markerImage) in renderedStopMarkers {
                let point = snapshot.point(for: coordinate)
                let size = CGSize(width: markerImage.size.width * stopMarkerScale, height: markerImage.size.height * stopMarkerScale)
                markerImage.draw(in: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height))
            }
        }
    }
}

private enum TripCreationPurpose: String, Identifiable {
    case planned
    case historical
    var id: String { rawValue }
}

private struct PlanTripCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let onCreated: (Trip) -> Void
    @State private var startDay = Calendar.current.startOfDay(for: Date())
    @State private var dayCount = 1
    @State private var hasPlannedDates = false
    /// Each day's cities by day index, so the plan works with or without dates.
    @State private var citiesByDay: [Int: [TripCitySelection]] = [:]
    @State private var citySearchDayIndex: Int?
    @State private var isSaving = false
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("什么时候") {
                    Toggle("设置日期", isOn: $hasPlannedDates)
                    if hasPlannedDates {
                        DatePicker("开始日期", selection: $startDay, displayedComponents: .date)
                    }
                    Stepper(value: $dayCount, in: 1...AppConfig.shared.tripMaximumDurationDays) {
                        LabeledContent("行程天数", value: "\(dayCount)天")
                    }
                    .onChange(of: dayCount) { _, count in
                        citiesByDay = citiesByDay.filter { $0.key < count }
                    }
                    if hasPlannedDates {
                        LabeledContent("结束日期", value: endDay.formatted(.dateTime.year().month().day()))
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(Array(planDays.enumerated()), id: \.offset) { index, day in
                    TripDayCitySection(
                        day: day,
                        title: dayTitle(index: index, day: day),
                        footer: index == planDays.count - 1
                            ? "第一步，先定下每天在哪个城市或地区，同一天可以有多座城市。创建后，再在行程里安排每天具体去哪些地方、几点到、怎么过去，也可以让 AI 帮你优化。"
                            : nil,
                        cities: citiesByDay[index] ?? [],
                        detectedCities: [],
                        onCopyPrevious: copyPreviousAction(for: index),
                        onAdd: { citySearchDayIndex = index },
                        onRemove: { city in
                            citiesByDay[index]?.removeAll { $0.key == city.key }
                            if citiesByDay[index]?.isEmpty == true { citiesByDay[index] = nil }
                        }
                    )
                }
            }
            .navigationTitle("规划一次出行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建", action: save)
                        .disabled(citiesByDay.values.allSatisfy(\.isEmpty) || isSaving)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { citySearchDayIndex != nil },
            set: { if !$0 { citySearchDayIndex = nil } }
        )) {
            if let dayIndex = citySearchDayIndex {
                TripCitySearchView { city in
                    var cities = citiesByDay[dayIndex] ?? []
                    if !cities.contains(where: { $0.key == city.key }) { cities.append(city) }
                    citiesByDay[dayIndex] = cities
                    citySearchDayIndex = nil
                }
            }
        }
        .alert("没有创建成功", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("知道了", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private var planDays: [Date] { tripDates(from: startDay, through: endDay) }

    private var endDay: Date {
        Calendar.autoupdatingCurrent.date(byAdding: .day, value: dayCount - 1, to: startDay) ?? startDay
    }

    /// Most days of a trip stay where the day before ended.
    private func copyPreviousAction(for index: Int) -> (() -> Void)? {
        guard index > 0, let previous = citiesByDay[index - 1], !previous.isEmpty else { return nil }
        return { citiesByDay[index] = previous }
    }

    private func dayTitle(index: Int, day: Date) -> String {
        guard hasPlannedDates else { return "第\(index + 1)天" }
        return "第\(index + 1)天 · \(day.formatted(.dateTime.month().day().weekday(.abbreviated)))"
    }

    private var generatedTitle: String {
        tripAutomaticTitle(
            cityNames: (0..<dayCount).flatMap { citiesByDay[$0] ?? [] }.map(\.cityName),
            dayCount: planDays.count
        )
    }

    private func save() {
        guard !citiesByDay.values.allSatisfy(\.isEmpty) else { return }
        isSaving = true
        let trip = Trip(
            title: generatedTitle,
            kind: .planned,
            state: .planned,
            plannedStartDay: Calendar.autoupdatingCurrent.startOfDay(for: startDay),
            plannedEndDay: Calendar.autoupdatingCurrent.startOfDay(for: endDay)
        )
        trip.titleUserEdited = false
        trip.datesUserEdited = hasPlannedDates
        trip.citiesUserEdited = true
        context.insert(trip)
        var insertedDays: [TripDay] = []
        var insertedCities: [TripDayCity] = []
        for (dayIndex, dayDate) in planDays.enumerated() {
            let dayCities = citiesByDay[dayIndex] ?? []
            let timeZone = dayCities.first?.timeZoneIdentifier ?? TimeZone.autoupdatingCurrent.identifier
            let day = TripDay(tripID: trip.id, day: dayDate, timeZoneIdentifier: timeZone, orderIndex: dayIndex)
            context.insert(day)
            insertedDays.append(day)
            for (cityIndex, city) in dayCities.enumerated() {
                let dayCity = TripDayCity(
                    tripDayID: day.id,
                    countryCode: city.countryCode,
                    countryName: city.countryName,
                    cityName: city.cityName,
                    latitude: city.latitude,
                    longitude: city.longitude,
                    timeZoneIdentifier: city.timeZoneIdentifier,
                    orderIndex: cityIndex,
                    isUserEdited: true
                )
                context.insert(dayCity)
                insertedCities.append(dayCity)
            }
        }
        do {
            try context.save()
            onCreated(trip)
            dismiss()
        } catch {
            insertedCities.forEach(context.delete)
            insertedDays.forEach(context.delete)
            context.delete(trip)
            isSaving = false
            saveError = "计划还没有创建，请稍后再试。"
        }
    }
}

/// A leg summary such as "汽车 · 4.8公里 · 约11分钟" with the transport name
/// set slightly apart from the distance and time.
private func tripTransportSummaryText(_ summary: String?, placeholder: String) -> Text {
    guard let summary else { return Text(placeholder) }
    let separator = " · "
    guard let range = summary.range(of: separator) else {
        return Text(summary).fontWeight(.medium).foregroundStyle(.primary)
    }
    return Text(summary[..<range.lowerBound]).fontWeight(.medium).foregroundStyle(.primary)
        + Text(summary[range.lowerBound...])
}

/// What a traveller typically writes down for each kind of leg.
private func tripTransportNotesPlaceholder(_ type: TransportType?) -> String {
    switch type {
    case .airplane: return "航班号、航站楼、起飞时间、座位"
    case .train: return "车次、车厢座位、出发站和到达站"
    case .subway: return "线路、换乘站、出站口"
    case .bus: return "线路或班次、上车站、集合点"
    case .ship: return "船班、码头、舱位"
    case .car: return "自驾、打车或包车，停车场、司机联系方式"
    case .motorcycle, .ebike, .bicycle: return "租车点、还车点、路线"
    case .slow, .running: return "路线、集合点"
    case nil: return "班次、站点、集合时间"
    }
}

/// A leg row's summary with the user's leg note underneath, so flight or
/// train details read straight from the timeline.
private func tripTransportRowLabel(summary: String?, placeholder: String, notes: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        tripTransportSummaryText(summary, placeholder: placeholder)
            .lineLimit(1)
        if let notes = notes.nilIfEmpty {
            Text(notes)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
    }
}

/// Icon for editing the itinerary. The symbol ships with iOS 18; earlier
/// systems would draw nothing, so they keep the previous icon.
private var tripItinerarySymbolName: String {
    if #available(iOS 18.0, *) {
        return "long.text.page.and.pencil"
    }
    return "list.bullet.rectangle"
}

private func tripDates(from start: Date, through end: Date) -> [Date] {
    let calendar = Calendar.autoupdatingCurrent
    let first = calendar.startOfDay(for: start)
    let last = max(first, calendar.startOfDay(for: end))
    var result: [Date] = []
    var cursor = first
    while cursor <= last {
        result.append(cursor)
        cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? last.addingTimeInterval(1)
    }
    return result
}

private func tripAutomaticTitle(cityNames: [String], dayCount: Int) -> String {
    var seen = Set<String>()
    let names = cityNames.compactMap { value -> String? in
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return nil }
        return trimmed.hasSuffix("市") ? String(trimmed.dropLast()) : trimmed
    }
    let destinations = names.count <= 2 ? names.joined() : names.prefix(2).joined() + "等"
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "zh_Hans_CN")
    formatter.numberStyle = .spellOut
    let days = formatter.string(from: NSNumber(value: max(1, dayCount))) ?? "\(max(1, dayCount))"
    return "\(destinations)\(days)日行"
}

struct TripShareHistory {
    var ordinal = 1
    var newCityCount = 0
}

/// Value copies of the trip rows a share card reads, so the summary can be
/// assembled off the main thread. Property names mirror the models.
struct TripShareTripSnapshot: Sendable {
    let id: UUID
    let title: String
    let kind: TripKind
    let originRaw: String
    let plannedStartDay: Date
    let plannedEndDay: Date
    let coverPhotoIdentifier: String?
    let state: TripState
    let datesUserEdited: Bool

    init(_ trip: Trip) {
        id = trip.id
        title = trip.title
        kind = trip.kind
        originRaw = trip.originRaw
        plannedStartDay = trip.plannedStartDay
        plannedEndDay = trip.plannedEndDay
        coverPhotoIdentifier = trip.coverPhotoIdentifier
        state = trip.state
        datesUserEdited = trip.datesUserEdited
    }
}

struct TripShareDaySnapshot: Sendable {
    let id: UUID
    let day: Date
    let orderIndex: Int
    let timeZoneIdentifier: String

    init(_ day: TripDay) {
        id = day.id
        self.day = day.day
        orderIndex = day.orderIndex
        timeZoneIdentifier = day.timeZoneIdentifier
    }
}

struct TripShareCitySnapshot: Sendable {
    let id: UUID
    let tripDayID: UUID
    let orderIndex: Int
    let cityName: String
    let countryCode: String
    let countryName: String
    let cityIdentifier: String?
    let latitude: Double?
    let longitude: Double?
    let mapCity: TripCardMapInput.City

    init(_ city: TripDayCity) {
        id = city.id
        tripDayID = city.tripDayID
        orderIndex = city.orderIndex
        cityName = city.cityName
        countryCode = city.countryCode
        countryName = city.countryName
        cityIdentifier = city.cityIdentifier
        latitude = city.latitude
        longitude = city.longitude
        mapCity = TripCardMapInput.City(city)
    }
}

struct TripShareItemSnapshot: Sendable {
    let id: UUID
    let tripDayID: UUID
    let orderIndex: Int
    let kindRaw: String
    let placeName: String?
    let cityName: String?
    let countryCode: String?
    let countryName: String?
    let address: String?
    let notes: String
    let latitude: Double?
    let longitude: Double?
    let startTime: Date?
    let endTime: Date?
    let transportTypeRaw: String?
    let transportNotes: String
    let startLocationName: String?
    let endLocationName: String?
    let activityTypeValue: String?
    let sourceFootprintID: UUID?
    let sourceTransportRecordID: UUID?
    let actualPhotoAssetIDs: [String]
    let mapItem: TripCardMapInput.Item

    init(_ item: TripItem) {
        id = item.id
        tripDayID = item.tripDayID
        orderIndex = item.orderIndex
        kindRaw = item.kindRaw
        placeName = item.placeName
        cityName = item.cityName
        countryCode = item.countryCode
        countryName = item.countryName
        address = item.address
        notes = item.notes
        latitude = item.latitude
        longitude = item.longitude
        startTime = item.startTime
        endTime = item.endTime
        transportTypeRaw = item.transportTypeRaw
        transportNotes = item.transportNotes
        startLocationName = item.startLocationName
        endLocationName = item.endLocationName
        activityTypeValue = item.activityTypeValue
        sourceFootprintID = item.sourceFootprintID
        sourceTransportRecordID = item.sourceTransportRecordID
        actualPhotoAssetIDs = item.actualPhotoAssetIDs
        mapItem = TripCardMapInput.Item(item)
    }
}

/// Trip order and first-visit cities, read from the trip store only, in a
/// background context.
private func tripShareHistory(
    for tripID: UUID,
    cities: [TripShareCitySnapshot],
    homeCity: TripHomeCitySnapshot?,
    container: ModelContainer
) async -> TripShareHistory {
    await Task.detached(priority: .userInitiated) {
        let context = ModelContext(container)
        let trips = (try? context.fetch(FetchDescriptor<Trip>())) ?? []
        let ordered = trips.sorted {
            $0.plannedStartDay == $1.plannedStartDay ? $0.createdAt < $1.createdAt : $0.plannedStartDay < $1.plannedStartDay
        }
        let ordinal = (ordered.firstIndex { $0.id == tripID } ?? max(0, ordered.count - 1)) + 1
        let earlierTripIDs = Set(ordered.prefix(ordinal - 1).map(\.id))
        let earlierDayIDs = Set(((try? context.fetch(FetchDescriptor<TripDay>())) ?? [])
            .filter { earlierTripIDs.contains($0.tripID) }
            .map(\.id))
        func key(identifier: String?, countryCode: String, cityName: String) -> String {
            identifier ?? "\(countryCode.uppercased())|\(cityName.lowercased())"
        }
        let visitedKeys = Set(((try? context.fetch(FetchDescriptor<TripDayCity>())) ?? [])
            .filter { earlierDayIDs.contains($0.tripDayID) }
            .map { key(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) })
        let newKeys = Set(cities
            .filter { !tripCityMatchesHome(cityName: $0.cityName, countryCode: $0.countryCode, homeCity: homeCity) }
            .map { key(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) })
            .subtracting(visitedKeys)
        return TripShareHistory(ordinal: ordinal, newCityCount: newKeys.count)
    }.value
}

/// Nonisolated: the grouping, route distances and per-hour barcode run off the
/// main thread; only the map renderer and photo loading hop to the main actor.
/// Placeholder names from unresolved geocoding are not worth sharing.
private func tripShareResolvedName(_ value: String?) -> String? {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let unresolvedValues: Set<String> = ["", "未知位置", "未知地点", "地点记录", "正在解析位置...", "此处"]
    return unresolvedValues.contains(trimmed) ? nil : trimmed
}

/// The leg into one planned stop as the trip detail shows it: where it
/// starts and, once loaded, the planned route.
struct TripPlanShareLegInput: Sendable {
    let originName: String?
    let originLatitude: Double?
    let originLongitude: Double?
    let routeDistance: CLLocationDistance?
    let routeDuration: TimeInterval?
}

/// One leg of the plan to draw on the share maps.
private struct TripPlanShareLegRoute {
    let stopID: UUID
    let dayIndex: Int
    let from: CLLocationCoordinate2D
    let to: CLLocationCoordinate2D
    let transportTypeRaw: String?
}

/// A stop whose map place type is looked up, to tell lodging apart.
private struct TripPlanSharePlaceLookup {
    let stopID: UUID
    let title: String
    let coordinate: CLLocationCoordinate2D
}

private struct TripPlanSharePreparation {
    var plan: DFKTripPlanShare
    /// Lodging told by name; the map place type adds more in the background.
    var keywordLodgingStopIDs: Set<UUID>
    var placeLookups: [TripPlanSharePlaceLookup]
    var legRoutes: [TripPlanShareLegRoute]
    var routeMapInput: TripCardMapInput
    var routeCameraCoordinates: [CLLocationCoordinate2D]
    var dayMapInputs: [TripCardMapInput]
    var dayCameraCoordinates: [[CLLocationCoordinate2D]]
    var dayStopSignatures: [String]
}

/// The plan share content: each day's stops in order with the leg into each,
/// and where each night is spent. Pure value work, run off the main thread.
private func prepareTripPlanShare(
    trip: TripShareTripSnapshot,
    days sortedDays: [TripShareDaySnapshot],
    cities: [TripShareCitySnapshot],
    items sortedItems: [TripShareItemSnapshot],
    homeCity: TripHomeCitySnapshot?,
    legInputs: [UUID: TripPlanShareLegInput],
    lodgingKeywords: [String],
    now: Date
) -> TripPlanSharePreparation {
    let keywords = lodgingKeywords
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .filter { !$0.isEmpty }
    var keywordLodgingStopIDs = Set<UUID>()
    let calendar = Calendar.current
    let isDated = trip.datesUserEdited || trip.state == .active
    let stopKind = TripItemKind.stop.rawValue
    let citiesByDayID = Dictionary(grouping: cities, by: \.tripDayID)
        .mapValues { $0.sorted { $0.orderIndex < $1.orderIndex } }
    func isHome(cityName: String?, countryCode: String?) -> Bool {
        tripCityMatchesHome(cityName: cityName, countryCode: countryCode, homeCity: homeCity)
    }
    func coordinate(latitude: Double?, longitude: Double?) -> CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return coordinate.isRenderableMapCoordinate ? coordinate : nil
    }
    func leg(into item: TripShareItemSnapshot) -> DFKTripPlanShare.Leg? {
        let type = item.transportTypeRaw.flatMap(TransportType.init(rawValue:))
        let notes = item.transportNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard type != nil || !notes.isEmpty else { return nil }
        let input = legInputs[item.id]
        var distance = input?.routeDistance
        if distance == nil,
           let origin = coordinate(latitude: input?.originLatitude, longitude: input?.originLongitude),
           let destination = coordinate(latitude: item.latitude, longitude: item.longitude) {
            distance = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
                .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
        }
        return DFKTripPlanShare.Leg(
            type: type,
            distanceMeters: distance,
            duration: input?.routeDuration,
            isEstimate: input?.routeDistance == nil,
            originName: input?.originName,
            notes: notes
        )
    }

    var days: [DFKTripPlanShare.Day] = []
    var legRoutes: [TripPlanShareLegRoute] = []
    var placeLookups: [TripPlanSharePlaceLookup] = []
    // The first stop's leg comes from home, which the maps keep out of frame.
    let firstStopID = sortedItems.first { $0.kindRaw == stopKind }?.id
    var dayMapInputs: [TripCardMapInput] = []
    var dayCameraCoordinates: [[CLLocationCoordinate2D]] = []
    var dayStopSignatures: [String] = []
    var tripCityNames: [String] = []
    var allCityNames: [String] = []
    for (dayIndex, day) in sortedDays.enumerated() {
        let dayItems = sortedItems.filter { $0.tripDayID == day.id && $0.kindRaw == stopKind }
        let stops = dayItems.enumerated().map { index, item -> DFKTripPlanShare.Stop in
            let name = tripShareResolvedName(item.placeName)
                ?? tripShareResolvedName(item.address)
                ?? tripShareResolvedName(item.cityName)
                ?? "地点"
            let address = item.address?.nilIfEmpty
                .map { compactTripAddress($0, countryName: item.countryName, cityName: item.cityName) }
                .flatMap { $0.nilIfEmpty }
                .flatMap { $0 == name ? nil : $0 }
            return DFKTripPlanShare.Stop(
                id: item.id,
                number: index + 1,
                name: name,
                address: address,
                cityName: item.cityName,
                arrival: item.startTime,
                departure: item.endTime,
                notes: item.notes.trimmingCharacters(in: .whitespacesAndNewlines),
                inbound: leg(into: item),
                // Filled in from the map place type in the background.
                isLodging: false
            )
        }
        for (item, stop) in zip(dayItems, stops) {
            let lowercasedName = stop.name.lowercased()
            if keywords.contains(where: { lowercasedName.contains($0) }) {
                keywordLodgingStopIDs.insert(stop.id)
            }
            guard let coordinate = coordinate(latitude: item.latitude, longitude: item.longitude) else { continue }
            placeLookups.append(TripPlanSharePlaceLookup(stopID: stop.id, title: stop.name, coordinate: coordinate))
        }

        let dayCities = citiesByDayID[day.id] ?? []
        let awayCities = dayCities.filter { !isHome(cityName: $0.cityName, countryCode: $0.countryCode) }
        var cityNames: [String] = []
        for city in (awayCities.isEmpty ? dayCities : awayCities) where cityNames.last != city.cityName {
            cityNames.append(city.cityName)
        }
        for city in awayCities where !tripCityNames.contains(city.cityName) {
            tripCityNames.append(city.cityName)
        }
        for city in dayCities where !allCityNames.contains(city.cityName) {
            allCityNames.append(city.cityName)
        }

        days.append(DFKTripPlanShare.Day(
            index: dayIndex,
            date: isDated ? day.day : nil,
            cityNames: cityNames,
            stops: stops,
            lodging: nil,
            hasMap: dayItems.contains { coordinate(latitude: $0.latitude, longitude: $0.longitude) != nil },
            mapImage: nil
        ))
        for item in dayItems where item.id != firstStopID {
            guard let input = legInputs[item.id],
                  let from = coordinate(latitude: input.originLatitude, longitude: input.originLongitude),
                  let to = coordinate(latitude: item.latitude, longitude: item.longitude) else { continue }
            legRoutes.append(TripPlanShareLegRoute(
                stopID: item.id,
                dayIndex: dayIndex,
                from: from,
                to: to,
                transportTypeRaw: item.transportTypeRaw
            ))
        }
        dayMapInputs.append(TripCardMapInput(
            items: dayItems.map(\.mapItem),
            cities: dayCities.map(\.mapCity),
            homeCity: homeCity,
            usesPlannedStopMarkers: true,
            actualSnapshots: nil
        ))
        dayCameraCoordinates.append(dayItems.compactMap { coordinate(latitude: $0.latitude, longitude: $0.longitude) })
        dayStopSignatures.append(dayItems.map { "\($0.id)|\($0.latitude ?? 0),\($0.longitude ?? 0)" }.joined(separator: ";"))
    }

    let stopItems = sortedItems.filter { $0.kindRaw == stopKind }
    let awayStopCoordinates = stopItems
        .filter { !isHome(cityName: $0.cityName, countryCode: $0.countryCode) }
        .compactMap { coordinate(latitude: $0.latitude, longitude: $0.longitude) }
    let startDay = sortedDays.first.map { calendar.startOfDay(for: $0.day) }
    var daysUntilStart: Int?
    if isDated, trip.state == .planned, let startDay {
        let remaining = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: startDay).day ?? 0
        daysUntilStart = remaining >= 0 ? remaining : nil
    }
    let currentDayIndex = trip.state == .active
        ? sortedDays.firstIndex { calendar.isDate($0.day, inSameDayAs: now) }
        : nil

    var plan = DFKTripPlanShare(
        startDate: isDated ? sortedDays.first?.day : nil,
        endDate: isDated ? sortedDays.last?.day : nil,
        dayCount: max(1, sortedDays.count),
        homeCityName: homeCity?.cityName.nilIfEmpty,
        cityNames: tripCityNames.isEmpty ? allCityNames : tripCityNames,
        stopCount: stopItems.count,
        days: days,
        daysUntilStart: daysUntilStart,
        currentDayIndex: currentDayIndex
    )
    plan.assignLodging(stopIDs: keywordLodgingStopIDs)
    return TripPlanSharePreparation(
        plan: plan,
        keywordLodgingStopIDs: keywordLodgingStopIDs,
        placeLookups: placeLookups,
        legRoutes: legRoutes,
        routeMapInput: TripCardMapInput(
            items: stopItems.map(\.mapItem),
            cities: cities.map(\.mapCity),
            homeCity: homeCity,
            usesPlannedStopMarkers: true,
            actualSnapshots: nil
        ),
        routeCameraCoordinates: awayStopCoordinates,
        dayMapInputs: dayMapInputs,
        dayCameraCoordinates: dayCameraCoordinates,
        dayStopSignatures: dayStopSignatures
    )
}

/// Draws the plan cards' maps in the background: each day's map, numbered
/// like that day's list, then the whole route, light and dark. `onUpdate`
/// receives the plan after every finished map so the cards fill in while the
/// preview is already showing.
@MainActor
private func loadTripPlanShareMaps(
    _ preparation: TripPlanSharePreparation,
    tripID: UUID,
    onUpdate: @MainActor (DFKTripPlanShare) -> Bool
) async {
    var plan = preparation.plan
    // Lodging by name is already in; each place's map type, as the place
    // detail shows it, adds the rest.
    let lodgingCategories = Set(AppConfig.shared.tripLodgingPOICategories)
    var lodgingStopIDs = preparation.keywordLodgingStopIDs
    for lookup in preparation.placeLookups where !lodgingStopIDs.contains(lookup.stopID) {
        let info = await TripPublicPlaceInfoService.load(title: lookup.title, coordinate: lookup.coordinate)
        if let category = info?.categoryRawValue, lodgingCategories.contains(category) {
            lodgingStopIDs.insert(lookup.stopID)
        }
    }
    if lodgingStopIDs != preparation.keywordLodgingStopIDs {
        plan.assignLodging(stopIDs: lodgingStopIDs)
        guard onUpdate(plan) else { return }
    }
    // Render sizes are 1.5× the artboard frame; with the snapshot's 2× scale
    // that is the card's full pixel size, as for the record templates.
    let overviewSize = CGSize(width: 468, height: 468 * DFKTripPlanShareLayout.overviewMapHeight / DFKTripPlanShareLayout.contentWidth)
    let announceSize = CGSize(width: 468, height: 468 * DFKTripPlanShareLayout.announceMapHeight / DFKTripPlanShareLayout.contentWidth)
    let daySize = CGSize(width: 468, height: 468 * DFKTripPlanShareLayout.dayMapHeight / DFKTripPlanShareLayout.contentWidth)
    func segmentsSignature(_ segments: [TripMapRouteSegment]) -> String {
        segments.map { "\($0.id):\($0.coordinates.count):\($0.isDashed)" }.joined(separator: ",")
    }
    // Each leg's route as the itinerary map draws it: the stored route and the
    // chosen option, else a dashed straight line (flights, ferries, unset).
    func segments(forDay dayIndex: Int) async -> [TripMapRouteSegment] {
        var result: [TripMapRouteSegment] = []
        for leg in preparation.legRoutes where leg.dayIndex == dayIndex {
            var coordinates: [CLLocationCoordinate2D] = []
            let routes = await TencentTripDirections.routes(
                from: leg.from,
                to: leg.to,
                transportTypeRaw: leg.transportTypeRaw,
                prefersStoredRoutes: true
            )
            if !routes.isEmpty {
                let selected = TripRouteOptionSelectionStore.selectedIndex(for: leg.stopID, optionCount: routes.count)
                coordinates = routes[selected].coordinates
            }
            let isDashed = coordinates.count < 2
            result.append(TripMapRouteSegment(
                id: "trip-plan-share-\(leg.stopID)",
                coordinates: isDashed ? [leg.from, leg.to] : coordinates,
                isDashed: isDashed
            ))
        }
        return result
    }

    var allLegSegments: [TripMapRouteSegment] = []
    for index in plan.days.indices where index < preparation.dayMapInputs.count {
        let daySegments = await segments(forDay: index)
        allLegSegments += daySegments
        guard plan.days[index].hasMap else { continue }
        let content = await loadTripCardMapContent(input: preparation.dayMapInputs[index])
        let camera = preparation.dayCameraCoordinates[index].isEmpty
            ? content.stopCoordinates
            : preparation.dayCameraCoordinates[index]
        plan.days[index].mapImage = await TripListCardMapRenderer.image(
            signature: "trip-plan-share-day|\(tripID)|\(preparation.dayStopSignatures[index])|\(segmentsSignature(daySegments))",
            stopCoordinates: camera,
            stopMarkers: content.stopMarkers,
            routeSegments: content.routeSegments + daySegments,
            transportMarkers: content.transportMarkers,
            renderSize: daySize,
            colorScheme: .light,
            focusesContentLeft: false,
            stopMarkerScale: 1.2,
            routeLineScale: DFKTripPlanShareLayout.routeLineScale
        )
        guard onUpdate(plan) else { return }
    }

    let routeContent = await loadTripCardMapContent(input: preparation.routeMapInput)
    let routeCamera = preparation.routeCameraCoordinates.isEmpty
        ? routeContent.stopCoordinates
        : preparation.routeCameraCoordinates
    let routeSignature = "trip-plan-share|\(tripID)|\(preparation.dayStopSignatures.joined(separator: "#"))|\(segmentsSignature(allLegSegments))"
    plan.routeMapImage = await TripListCardMapRenderer.image(
        signature: routeSignature,
        stopCoordinates: routeCamera,
        stopMarkers: routeContent.stopMarkers,
        routeSegments: routeContent.routeSegments + allLegSegments,
        transportMarkers: routeContent.transportMarkers,
        renderSize: overviewSize,
        colorScheme: .light,
        focusesContentLeft: false,
        stopMarkerScale: 1.2,
        routeLineScale: DFKTripPlanShareLayout.routeLineScale
    )
    guard onUpdate(plan) else { return }
    plan.routeMapDarkImage = await TripListCardMapRenderer.image(
        signature: routeSignature,
        stopCoordinates: routeCamera,
        stopMarkers: routeContent.stopMarkers,
        routeSegments: routeContent.routeSegments + allLegSegments,
        transportMarkers: routeContent.transportMarkers,
        renderSize: announceSize,
        colorScheme: .dark,
        focusesContentLeft: false,
        stopMarkerScale: 1.2,
        routeLineScale: DFKTripPlanShareLayout.routeLineScale
    )
    _ = onUpdate(plan)
}

private func buildTripShareSummary(
    trip: TripShareTripSnapshot,
    days sortedDays: [TripShareDaySnapshot],
    cities: [TripShareCitySnapshot],
    items sortedItems: [TripShareItemSnapshot],
    homeCity: TripHomeCitySnapshot?,
    history: TripShareHistory
) async -> DFKTripShareSummary {
    func isTransport(_ item: TripShareItemSnapshot) -> Bool { item.kindRaw == TripItemKind.transport.rawValue }
    func resolvedName(_ value: String?) -> String? { tripShareResolvedName(value) }
    func name(_ item: TripShareItemSnapshot) -> String {
        resolvedName(item.placeName) ?? resolvedName(item.cityName) ?? "行程地点"
    }
    func coordinate(_ item: TripShareItemSnapshot) -> CLLocationCoordinate2D? {
        guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return coordinate.isRenderableMapCoordinate ? coordinate : nil
    }
    func isHome(_ item: TripShareItemSnapshot) -> Bool {
        tripCityMatchesHome(cityName: item.cityName, countryCode: item.countryCode, homeCity: homeCity)
    }
    func dayCalendar(_ day: TripShareDaySnapshot) -> Calendar {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: day.timeZoneIdentifier) ?? .current
        return calendar
    }

    var summary = DFKTripShareSummary(
        startDate: sortedDays.first?.day ?? trip.plannedStartDay,
        endDate: sortedDays.last?.day ?? trip.plannedEndDay,
        dayCount: max(1, sortedDays.count),
        homeCityName: homeCity?.cityName
    )
    summary.tripOrdinal = history.ordinal
    summary.newCityCount = history.newCityCount

    // Cities in visiting order, with the number of days each appears.
    let citiesByDayID = Dictionary(grouping: cities, by: \.tripDayID)
    var cityIndexByKey: [String: Int] = [:]
    for day in sortedDays {
        for city in (citiesByDayID[day.id] ?? []).sorted(by: { $0.orderIndex < $1.orderIndex }) {
            // Same city may carry different identifiers across days; group
            // by what the card shows so a city is never listed twice.
            let key = "\(city.countryCode.uppercased())|\(city.cityName.lowercased())"
            if let index = cityIndexByKey[key] {
                summary.cities[index].dayCount += 1
            } else {
                cityIndexByKey[key] = summary.cities.count
                summary.cities.append(DFKTripShareSummary.City(
                    name: city.cityName,
                    latinName: DFKTripShareSummary.latinName(for: city.cityName),
                    countryCode: city.countryCode,
                    countryName: city.countryName,
                    firstDay: day.day,
                    dayCount: 1,
                    isHome: tripCityMatchesHome(cityName: city.cityName, countryCode: city.countryCode, homeCity: homeCity)
                ))
            }
        }
    }

    // Transport legs: distance comes from the recorded route geometry.
    let transportItems = sortedItems.filter(isTransport)
    let routeDictionary = await TripScanManager.shared.transportRoutes(
        for: Set(transportItems.compactMap(\.sourceTransportRecordID)), completesMissingRoutes: false
    )
    var legByItemID: [UUID: DFKTripShareSummary.Leg] = [:]
    for item in transportItems {
        let type = item.transportTypeRaw.flatMap(TransportType.init(rawValue:))
        let segments = item.sourceTransportRecordID
            .flatMap { sourceID in routeDictionary[sourceID].map { TripMapRouteSegment.make(sourceID: sourceID, points: $0) } } ?? []
        var distance: Double = 0
        for segment in segments {
            let renderable = segment.coordinates.filter(\.isRenderableMapCoordinate)
            for index in renderable.indices.dropFirst() {
                distance += CLLocation(latitude: renderable[index - 1].latitude, longitude: renderable[index - 1].longitude)
                    .distance(from: CLLocation(latitude: renderable[index].latitude, longitude: renderable[index].longitude))
            }
        }
        let duration: TimeInterval? = {
            guard let start = item.startTime, let end = item.endTime, end > start else { return nil }
            return end.timeIntervalSince(start)
        }()
        let leg = DFKTripShareSummary.Leg(
            type: type,
            distanceMeters: distance,
            duration: duration,
            startName: resolvedName(item.startLocationName),
            endName: resolvedName(item.endLocationName),
            startTime: item.startTime
        )
        legByItemID[item.id] = leg
        summary.legs.append(leg)
        summary.totalDistanceMeters += distance
        if type?.category == 1 { summary.walkingDistanceMeters += distance }
    }

    // Stops, camera and photos.
    let placeItems = sortedItems.filter { !isTransport($0) }
    summary.stopCount = placeItems.count
    summary.firstPlaceName = placeItems.first.map(name)
    summary.lastPlaceName = placeItems.last.map(name)
    let stopCoordinates = placeItems.compactMap(coordinate)
    let awayStopCoordinates = placeItems.filter { !isHome($0) }.compactMap(coordinate)
    let awayCityCoordinates = cities.compactMap { city -> CLLocationCoordinate2D? in
        guard let latitude = city.latitude, let longitude = city.longitude,
              !tripCityMatchesHome(cityName: city.cityName, countryCode: city.countryCode, homeCity: homeCity) else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return coordinate.isRenderableMapCoordinate ? coordinate : nil
    }
    let cameraCoordinates = !awayStopCoordinates.isEmpty
        ? awayStopCoordinates
        : (awayCityCoordinates.isEmpty ? stopCoordinates : awayCityCoordinates)

    // Route map: the trip page's card map, framed away from the home city.
    let actualDayRequests = trip.kind == .historical
        ? sortedDays.map { TripActualDayRequest(id: $0.id, day: $0.day, timeZoneIdentifier: $0.timeZoneIdentifier) }
        : []
    let actualSnapshots = actualDayRequests.isEmpty
        ? nil
        : await TripScanManager.shared.actualItems(
            for: actualDayRequests,
            includingHomeCity: trip.originRaw == TripOrigin.manual.rawValue
        )
    let mapContent = await loadTripCardMapContent(input: TripCardMapInput(
        items: sortedItems.map(\.mapItem),
        cities: cities.map(\.mapCity),
        homeCity: homeCity,
        usesPlannedStopMarkers: trip.kind == .planned,
        actualSnapshots: actualSnapshots
    ))
    summary.routeMapImage = await TripListCardMapRenderer.image(
        signature: "trip-share|\(trip.id)|\(sortedItems.map(\.id.uuidString).joined(separator: ","))|\(cities.map(\.id.uuidString).joined(separator: ","))",
        stopCoordinates: cameraCoordinates.isEmpty ? mapContent.stopCoordinates : cameraCoordinates,
        stopMarkers: mapContent.stopMarkers,
        routeSegments: mapContent.routeSegments,
        transportMarkers: mapContent.transportMarkers,
        // Markers are drawn at a fixed point size. Render at half the card's
        // 936×1140 map area; the snapshot's 2× scale restores full pixels, so
        // pins and labels keep the same proportion as on the trip list card.
        renderSize: CGSize(width: 468, height: 570),
        colorScheme: .dark,
        focusesContentLeft: false,
        // Footprints are what the share map is about; draw them larger
        // than the transport icons.
        stopMarkerScale: 1.4
    )

    var assetIDsByItemID: [UUID: [String]] = [:]
    var seenAssetIDs = Set<String>()
    for item in placeItems {
        var assetIDs = item.actualPhotoAssetIDs
        if assetIDs.isEmpty, let footprintID = item.sourceFootprintID {
            assetIDs = await TripScanManager.shared.tripCardPhotoAssetIDs(
                for: [footprintID],
                perFootprintLimit: .max,
                totalLimit: .max
            )
        }
        assetIDs = await PhotoService.shared.displayableAssetIDsAsync(assetIDs)
        assetIDsByItemID[item.id] = assetIDs
        seenAssetIDs.formUnion(assetIDs)
    }
    summary.photoCount = seenAssetIDs.count
    let dayIndexByID = Dictionary(uniqueKeysWithValues: sortedDays.enumerated().map { ($0.element.id, $0.offset) })
    summary.placePhotos = placeItems.compactMap { item in
        guard let assetIDs = assetIDsByItemID[item.id], !assetIDs.isEmpty,
              let dayIndex = dayIndexByID[item.tripDayID] else { return nil }
        return DFKTripShareSummary.PlacePhotos(
            caption: name(item),
            assetIDs: assetIDs,
            dayIndex: dayIndex,
            isPinCandidate: coordinate(item) != nil && !isHome(item)
        )
    }
    summary.defaultCoverAssetID = trip.coverPhotoIdentifier.flatMap { seenAssetIDs.contains($0) ? $0 : nil }
        ?? placeItems
            .filter { !(assetIDsByItemID[$0.id] ?? []).isEmpty }
            .max { lhs, rhs in
                let left = (lhs.endTime ?? .distantPast).timeIntervalSince(lhs.startTime ?? .distantPast)
                let right = (rhs.endTime ?? .distantPast).timeIntervalSince(rhs.startTime ?? .distantPast)
                return left < right
            }
            .flatMap { assetIDsByItemID[$0.id]?.first }

    // Per-day film frames and hourly movement for the ticket barcode.
    let timedLegs = sortedItems.compactMap { item -> (leg: DFKTripShareSummary.Leg, start: Date, end: Date)? in
        guard let leg = legByItemID[item.id], let start = item.startTime, let end = item.endTime, end > start else { return nil }
        return (leg, start, end)
    }
    for day in sortedDays {
        let dayStart = dayCalendar(day).startOfDay(for: day.day)
        let dayItems = sortedItems.filter { $0.tripDayID == day.id }
        let dayPlaces = dayItems.filter { !isTransport($0) }

        let longestDayLeg = dayItems.compactMap { legByItemID[$0.id] }.max { $0.distanceMeters < $1.distanceMeters }
        let transportSummary = longestDayLeg.flatMap { leg -> String? in
            guard let type = leg.type else { return nil }
            return leg.distanceMeters > 0
                ? "\(type.localizedName) \(DFKTripShareSummary.distanceText(leg.distanceMeters))"
                : type.localizedName
        }
        // The home city is where the trip starts and ends, not a day's destination.
        let dayCities = (citiesByDayID[day.id] ?? []).sorted(by: { $0.orderIndex < $1.orderIndex })
        let awayDayCities = dayCities.filter {
            !tripCityMatchesHome(cityName: $0.cityName, countryCode: $0.countryCode, homeCity: homeCity)
        }
        var dayCityNames: [String] = []
        for city in (awayDayCities.isEmpty ? dayCities : awayDayCities)
        where dayCityNames.last != city.cityName {
            dayCityNames.append(city.cityName)
        }
        let arrivalTime = dayPlaces.first { $0.cityName == dayCityNames.last }?.startTime
            ?? dayPlaces.first?.startTime
        summary.days.append(DFKTripShareSummary.Day(
            date: day.day,
            cityNames: dayCityNames,
            placeNames: dayPlaces.map(name),
            transportSummary: transportSummary,
            arrivalTime: arrivalTime,
            photos: [],
            photoCaptions: []
        ))

        for hour in 0..<24 {
            let hourStart = dayStart.addingTimeInterval(TimeInterval(hour) * 3_600)
            let hourEnd = hourStart.addingTimeInterval(3_600)
            let movedMeters = timedLegs.reduce(0.0) { total, timed in
                let overlap = min(hourEnd, timed.end).timeIntervalSince(max(hourStart, timed.start))
                guard overlap > 0 else { return total }
                return total + timed.leg.distanceMeters * overlap / timed.end.timeIntervalSince(timed.start)
            }
            summary.hourlyDistances.append(movedMeters)
        }
    }
    return await loadTripSharePhotos(summary, shuffled: false)
}

/// Fills every photo slot of the share cards from `placePhotos`. The first
/// load follows the itinerary; `shuffled` draws a fresh random set.
@MainActor
private func loadTripSharePhotos(_ input: DFKTripShareSummary, shuffled: Bool) async -> DFKTripShareSummary {
    var summary = input
    let tileSize = CGSize(width: 480, height: 480)
    func pick(_ assetIDs: [String]) -> String? { shuffled ? assetIDs.randomElement() : assetIDs.first }
    // Indices to use, kept in itinerary order: random or evenly spread.
    func chosenIndices(_ count: Int, from total: Int) -> [Int] {
        guard total > 0 else { return [] }
        if shuffled { return Array(Array(0..<total).shuffled().prefix(count)).sorted() }
        let step = max(1, Int(ceil(Double(total) / Double(count))))
        return Array(stride(from: 0, to: total, by: step).prefix(count))
    }
    func load(_ assetID: String, size: CGSize) async -> UIImage? {
        await TripListPhotoLoader.image(for: assetID, targetSize: size, allowsDegraded: false)
    }

    var seen = Set<String>()
    let allAssetIDs = summary.placePhotos.flatMap(\.assetIDs).filter { seen.insert($0).inserted }

    let coverAssetID = shuffled ? allAssetIDs.randomElement() : summary.defaultCoverAssetID
    summary.coverImage = nil
    if let coverAssetID {
        summary.coverImage = await load(coverAssetID, size: CGSize(width: 1080, height: 1920))
    }

    summary.photoPins = []
    let pinCandidates = summary.placePhotos.filter(\.isPinCandidate)
    for index in chosenIndices(4, from: pinCandidates.count) {
        let place = pinCandidates[index]
        guard let assetID = pick(place.assetIDs), let image = await load(assetID, size: tileSize) else { continue }
        summary.photoPins.append(DFKTripShareSummary.PhotoPin(image: image, caption: place.caption))
    }

    summary.galleryImages = []
    let galleryCandidates = allAssetIDs.filter { $0 != coverAssetID }
    for index in chosenIndices(6, from: galleryCandidates.count) {
        if let image = await load(galleryCandidates[index], size: tileSize) {
            summary.galleryImages.append(image)
        }
    }

    for dayIndex in summary.days.indices {
        let places = summary.placePhotos.filter { $0.dayIndex == dayIndex }
        let orderedPlaces = shuffled ? places.shuffled() : places
        // One photo per place first, then the rest, so frames vary.
        let primary = orderedPlaces.compactMap { place in pick(place.assetIDs).map { ($0, place.caption) } }
        let primaryIDs = Set(primary.map(\.0))
        let rest = orderedPlaces.flatMap { place in
            place.assetIDs.filter { !primaryIDs.contains($0) }.map { ($0, place.caption) }
        }
        var photos: [UIImage] = []
        var captions: [String] = []
        for (assetID, caption) in primary + (shuffled ? rest.shuffled() : rest) {
            guard photos.count < 3 else { break }
            if let image = await load(assetID, size: tileSize) {
                photos.append(image)
                captions.append(caption)
            }
        }
        summary.days[dayIndex].photos = photos
        summary.days[dayIndex].photoCaptions = captions
    }
    return summary
}

private struct TripSharePreparation {
    let sortedDays: [TripShareDaySnapshot]
    let sortedItems: [TripShareItemSnapshot]
    let coordinates: [CLLocationCoordinate2D]
    let entries: [DFKShareEntry]
    let locationText: String?
}

private func prepareTripShareContent(
    days: [TripShareDaySnapshot],
    cities: [TripShareCitySnapshot],
    items: [TripShareItemSnapshot],
    activityStyles: [TripActivityStyle]
) -> TripSharePreparation {
    let sortedDays = days.sorted {
        $0.day == $1.day ? $0.orderIndex < $1.orderIndex : $0.day < $1.day
    }
    let dayByID = Dictionary(sortedDays.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let dayIndexByID = Dictionary(sortedDays.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    let sortedItems = items.sorted {
        let leftDay = dayIndexByID[$0.tripDayID] ?? .max
        let rightDay = dayIndexByID[$1.tripDayID] ?? .max
        if leftDay != rightDay { return leftDay < rightDay }
        let leftTime = $0.startTime ?? .distantPast
        let rightTime = $1.startTime ?? .distantPast
        return leftTime == rightTime ? $0.orderIndex < $1.orderIndex : leftTime < rightTime
    }
    let itemCoordinates = sortedItems.compactMap { item -> CLLocationCoordinate2D? in
        guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return latitude.isFinite && longitude.isFinite && CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }
    let cityCoordinates = cities.compactMap { city -> CLLocationCoordinate2D? in
        guard let latitude = city.latitude, let longitude = city.longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return latitude.isFinite && longitude.isFinite && CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }
    let coordinates = itemCoordinates.isEmpty ? cityCoordinates : itemCoordinates

    // First match wins, as with a linear search over the ordered styles.
    var styleByValue: [String: TripActivityStyle] = [:]
    for style in activityStyles.reversed() {
        styleByValue[style.name] = style
        styleByValue[style.id] = style
    }
    let placeItems = sortedItems.filter { $0.kindRaw != TripItemKind.transport.rawValue }
    var seenPlaceDayIDs = Set<UUID>()
    // Entries feed the AI share title with the trip's places, in the same
    // shape as footprint share entries.
    let placeEntries = placeItems.map { item -> DFKShareEntry in
        let activityStyle = item.activityTypeValue.flatMap { styleByValue[$0] }
        let dayDividerText: String? = seenPlaceDayIDs.insert(item.tripDayID).inserted
            ? dayByID[item.tripDayID].map { DFKShareCardFactory.formattedDayDivider(for: $0.day) }
            : nil
        return DFKShareEntry(
            time: item.startTime?.formatted(date: .omitted, time: .shortened) ?? "",
            title: item.placeName?.nilIfEmpty ?? item.cityName?.nilIfEmpty ?? "行程地点",
            detail: item.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? item.address?.nilIfEmpty,
            tag: activityStyle?.name,
            activityIcon: activityStyle?.icon,
            activityColor: activityStyle.flatMap { Color(hex: $0.colorHex) },
            dayDividerText: dayDividerText
        )
    }
    let citiesByDayID = Dictionary(grouping: cities, by: \.tripDayID)
    let cityEntries = sortedDays.flatMap { day -> [DFKShareEntry] in
        (citiesByDayID[day.id] ?? []).sorted { $0.orderIndex < $1.orderIndex }.enumerated().map { index, city in
            DFKShareEntry(
                time: "",
                title: city.cityName,
                detail: city.countryName.nilIfEmpty,
                dayDividerText: index == 0 ? DFKShareCardFactory.formattedDayDivider(for: day.day) : nil
            )
        }
    }
    let locationNames = (sortedItems.compactMap { $0.cityName } + cities.map(\.cityName))
        .compactMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
    var seenLocations = Set<String>()
    let locationText = locationNames.filter { seenLocations.insert($0.lowercased()).inserted }.joined(separator: " · ").nilIfEmpty
    return TripSharePreparation(
        sortedDays: sortedDays,
        sortedItems: sortedItems,
        coordinates: coordinates,
        entries: placeEntries.isEmpty ? cityEntries : placeEntries,
        locationText: locationText
    )
}

@MainActor
private func presentTripShare(
    trip: Trip,
    days: [TripDay],
    cities: [TripDayCity],
    items: [TripItem],
    homeCity: HomeCity?,
    activityStyles: [TripActivityStyle],
    container: ModelContainer,
    payload: Binding<DFKShareCardPayload?>,
    planLegInputs: [UUID: TripPlanShareLegInput]? = nil
) {
    // Value copies taken once on the main thread; sorting, entries, history
    // and the summary are built off it.
    let tripSnapshot = TripShareTripSnapshot(trip)
    let daySnapshots = days.map(TripShareDaySnapshot.init)
    let citySnapshots = cities.map(TripShareCitySnapshot.init)
    let itemSnapshots = items.map(TripShareItemSnapshot.init)
    let homeSnapshot = homeCity.map(TripHomeCitySnapshot.init)
    let rangeText = DFKShareCardFactory.rangeText(from: trip.plannedStartDay, to: trip.plannedEndDay)
    Task { @MainActor in
        let prepared = await Task.detached(priority: .userInitiated) {
            prepareTripShareContent(days: daySnapshots, cities: citySnapshots, items: itemSnapshots, activityStyles: activityStyles)
        }.value
        let loadingPayload = DFKShareCardFactory.loadingPayload(
            kind: .timeline,
            rangeText: rangeText,
            coordinates: prepared.coordinates
        )
        payload.wrappedValue = loadingPayload
        var sharePayload = DFKShareCardPayload(
            id: loadingPayload.id,
            kind: .timeline,
            title: tripSnapshot.title,
            subtitle: "我的行程",
            rangeText: rangeText,
            locationText: prepared.locationText,
            coordinates: prepared.coordinates,
            isTripShare: true,
            entries: prepared.entries
        )
        if let planLegInputs {
            // A trip still ahead is shared as its plan: no photos, history
            // or travelled distance to gather.
            let lodgingKeywords = AppConfig.shared.tripLodgingNameKeywords
            let preparation = await Task.detached(priority: .userInitiated) {
                prepareTripPlanShare(
                    trip: tripSnapshot,
                    days: prepared.sortedDays,
                    cities: citySnapshots,
                    items: prepared.sortedItems,
                    homeCity: homeSnapshot,
                    legInputs: planLegInputs,
                    lodgingKeywords: lodgingKeywords,
                    now: Date()
                )
            }.value
            guard payload.wrappedValue?.id == loadingPayload.id else { return }
            let plan = preparation.plan
            sharePayload.subtitle = "我的行程计划"
            sharePayload.tripPlan = plan
            sharePayload.tripPlanDayIndex = plan.currentDayIndex ?? 0
            // Underway, today's page is what gets sent to the group.
            sharePayload.tripPlanTemplate = plan.currentDayIndex == nil ? .itinerary : .day
            sharePayload.version = UUID()
            payload.wrappedValue = sharePayload
            // The cards show right away; routes and maps fill in as they
            // arrive, without replacing the preview or the user's edits.
            await loadTripPlanShareMaps(preparation, tripID: tripSnapshot.id) { mappedPlan in
                guard var current = payload.wrappedValue, current.id == loadingPayload.id else { return false }
                current.tripPlan = mappedPlan
                current.tripPlanMapRevision += 1
                payload.wrappedValue = current
                return true
            }
            return
        }
        let history = await tripShareHistory(
            for: tripSnapshot.id,
            cities: citySnapshots,
            homeCity: homeSnapshot,
            container: container
        )
        let summary = await buildTripShareSummary(
            trip: tripSnapshot,
            days: prepared.sortedDays,
            cities: citySnapshots,
            items: prepared.sortedItems,
            homeCity: homeSnapshot,
            history: history
        )
        guard payload.wrappedValue?.id == loadingPayload.id else { return }
        sharePayload.tripSummary = summary
        sharePayload.tripPhotoShuffler = { await loadTripSharePhotos($0, shuffled: true) }
        sharePayload.version = UUID()
        payload.wrappedValue = sharePayload
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private struct CreateTripView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let activityStyles: [TripActivityStyle]
    var forcesHistorical = false
    let onCreated: (Trip) -> Void
    @State private var title = ""
    @State private var notes = ""
    @State private var startDay = Calendar.current.startOfDay(for: Date())
    @State private var endDay = Calendar.current.startOfDay(for: Date())
    @State private var citiesByDay: [Date: [TripCitySelection]] = [:]
    @State private var citySearchDay: Date?
    @State private var importExistingFootprints = true
    @State private var detectedDays: [TripImportedDay] = []
    @State private var isDetectingFootprints = false
    @State private var titleWasUserEdited = false
    @State private var automaticTitleRevision = 0
    @State private var isSaving = false
    @State private var activityTypeValue: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                DFKIMETextField(placeholder: "标题", text: Binding(
                    get: { title },
                    set: {
                        title = $0
                        titleWasUserEdited = true
                    }
                ))
                DFKIMEMultilineTextField(placeholder: "备注", text: $notes)
                TripActivityTypePicker(styles: activityStyles, selection: $activityTypeValue)
                DatePicker("开始日期", selection: $startDay, displayedComponents: .date)
                    .onChange(of: startDay) { oldValue, newValue in
                        let calendar = Calendar.current
                        let oldStart = calendar.startOfDay(for: oldValue)
                        let oldEnd = max(oldStart, calendar.startOfDay(for: endDay))
                        let duration = calendar.dateComponents([.day], from: oldStart, to: oldEnd).day ?? 0
                        let newStart = calendar.startOfDay(for: newValue)
                        endDay = calendar.date(byAdding: .day, value: duration, to: newStart) ?? newStart
                    }
                DatePicker("结束日期", selection: $endDay, in: startDay..., displayedComponents: .date)
                Toggle("加入这段时间的足迹", isOn: $importExistingFootprints)
                if importExistingFootprints {
                    if isDetectingFootprints {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在识别这段时间的足迹…")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        Text(detectedDays.contains(where: { !$0.cities.isEmpty })
                             ? "已按日期识别足迹城市，交通和照片也会显示在行程中。"
                             : "这段时间没有识别到可加入的足迹。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(tripDays, id: \.self) { day in
                    TripDayCitySection(
                        day: day,
                        cities: citiesByDay[day] ?? [],
                        detectedCities: detectedCities(on: day),
                        onAdd: { citySearchDay = day },
                        onRemove: { remove($0, from: day) }
                    )
                }
            }
            .navigationTitle("创建行程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建", action: save).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { citySearchDay != nil },
            set: { if !$0 { citySearchDay = nil } }
        )) {
            if let selectedDay = citySearchDay {
                TripCitySearchView { city in
                var cities = citiesByDay[selectedDay] ?? []
                if !cities.contains(where: { $0.key == city.key }) { cities.append(city) }
                citiesByDay[selectedDay] = cities
                refreshAutomaticTitle()
                citySearchDay = nil
                }
            }
        }
        .task(id: detectionRequestID) {
            await detectExistingFootprints()
        }
    }

    private var tripDays: [Date] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDay)
        let end = max(start, calendar.startOfDay(for: endDay))
        var days: [Date] = []; var cursor = start
        while cursor <= end {
            days.append(cursor)
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? end.addingTimeInterval(1)
        }
        return days
    }

    private func remove(_ city: TripCitySelection, from day: Date) {
        citiesByDay[day]?.removeAll { $0.key == city.key }
        if citiesByDay[day]?.isEmpty == true { citiesByDay[day] = nil }
        refreshAutomaticTitle()
    }

    private var detectionRequestID: String {
        let calendar = Calendar.autoupdatingCurrent
        let start = calendar.startOfDay(for: startDay).timeIntervalSinceReferenceDate
        let end = calendar.startOfDay(for: endDay).timeIntervalSinceReferenceDate
        return "\(start)|\(end)|\(importExistingFootprints)"
    }

    private func detectedCities(on day: Date) -> [TripImportedCity] {
        detectedDays.first {
            Calendar.autoupdatingCurrent.isDate($0.day, inSameDayAs: day)
        }?.cities ?? []
    }

    @MainActor
    private func refreshAutomaticTitle() {
        guard !titleWasUserEdited else { return }
        let detectedSnapshot = detectedDays
        let selectedSnapshot = citiesByDay
        let startSnapshot = startDay
        let endSnapshot = endDay
        automaticTitleRevision &+= 1
        let revision = automaticTitleRevision
        Task { @MainActor in
            let generated = await Task.detached(priority: .utility) {
                let names = detectedSnapshot.flatMap(\.cities).map(\.cityName)
                    + selectedSnapshot.keys.sorted().flatMap { selectedSnapshot[$0] ?? [] }.map(\.cityName)
                let dayCount = tripDates(from: startSnapshot, through: endSnapshot).count
                return names.isEmpty ? "" : tripAutomaticTitle(cityNames: names, dayCount: dayCount)
            }.value
            guard revision == automaticTitleRevision, !titleWasUserEdited else { return }
            title = generated
        }
    }

    @MainActor
    private func detectExistingFootprints() async {
        guard importExistingFootprints else {
            detectedDays = []
            isDetectingFootprints = false
            refreshAutomaticTitle()
            return
        }
        let calendar = Calendar.autoupdatingCurrent
        let start = calendar.startOfDay(for: startDay)
        let end = max(start, calendar.startOfDay(for: endDay))
        isDetectingFootprints = true
        let imported = await TripScanManager.shared.importCities(from: start, through: end)
        guard !Task.isCancelled else { return }
        detectedDays = imported
        isDetectingFootprints = false
        refreshAutomaticTitle()
    }

    private func save() {
        let start = Calendar.current.startOfDay(for: startDay)
        let end = max(start, Calendar.current.startOfDay(for: endDay))
        isSaving = true
        Task {
            let imported = importExistingFootprints
                ? await TripScanManager.shared.importCities(from: start, through: end)
                : []
            var importedCityIdentifiers: [String: String] = [:]
            for importedDay in imported {
                for city in importedDay.cities {
                    guard let latitude = city.latitude, let longitude = city.longitude,
                          let identifier = await TripCityIdentityResolver.shared.identifier(
                            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                            cityName: city.cityName,
                            countryCode: city.countryCode
                          ) else { continue }
                    importedCityIdentifiers[tripCityIdentityKey(identifier: nil, countryCode: city.countryCode, cityName: city.cityName)] = identifier
                }
            }
            let today = Calendar.current.startOfDay(for: Date())
            let state: TripState = forcesHistorical ? .historical : (end < today ? .historical : (start <= today ? .active : .planned))
            let kind: TripKind = state == .planned ? .planned : .historical
            let trip = Trip(title: title.trimmingCharacters(in: .whitespacesAndNewlines), notes: notes, kind: kind, state: state, plannedStartDay: start, plannedEndDay: end)
            trip.titleUserEdited = titleWasUserEdited
            trip.datesUserEdited = true
            trip.citiesUserEdited = !citiesByDay.isEmpty
            trip.activityTypeValue = activityTypeValue
            if state == .active { trip.actualStartedAt = start }
            context.insert(trip)
            var importedDays = Set<Date>()
            for importedDay in imported where !importedDay.cities.isEmpty {
                let day = TripDay(tripID: trip.id, day: importedDay.day)
                context.insert(day); importedDays.insert(importedDay.day)
                for (index, city) in importedDay.cities.enumerated() {
                    let legacyKey = tripCityIdentityKey(identifier: nil, countryCode: city.countryCode, cityName: city.cityName)
                    context.insert(TripDayCity(tripDayID: day.id, countryCode: city.countryCode, countryName: city.countryName, cityName: city.cityName, cityIdentifier: importedCityIdentifiers[legacyKey], latitude: city.latitude, longitude: city.longitude, orderIndex: index, isUserEdited: false))
                }
            }
            let createdTripID = trip.id
            // Only this trip's days are fetched, not the whole table.
            let existingTripDays = (try? context.fetch(FetchDescriptor<TripDay>(predicate: #Predicate { $0.tripID == createdTripID }))) ?? []
            for dayDate in tripDays {
                let selectedCities = citiesByDay[dayDate] ?? []
                let existingDay = existingTripDays.first { Calendar.current.isDate($0.day, inSameDayAs: dayDate) }
                let day = existingDay ?? TripDay(tripID: trip.id, day: dayDate)
                if existingDay == nil { context.insert(day) }
                let importedCities = imported.first(where: { Calendar.current.isDate($0.day, inSameDayAs: dayDate) })?.cities ?? []
                for (index, city) in selectedCities.enumerated() where !importedCities.contains(where: {
                    tripCitiesMatch(
                        firstIdentifier: importedCityIdentifiers[
                            tripCityIdentityKey(identifier: nil, countryCode: $0.countryCode, cityName: $0.cityName)
                        ],
                        firstCountryCode: $0.countryCode,
                        firstCityName: $0.cityName,
                        secondIdentifier: city.cityIdentifier,
                        secondCountryCode: city.countryCode,
                        secondCityName: city.cityName
                    )
                }) {
                    context.insert(TripDayCity(tripDayID: day.id, countryCode: city.countryCode, countryName: city.countryName, cityName: city.cityName, cityIdentifier: city.cityIdentifier, latitude: city.latitude, longitude: city.longitude, timeZoneIdentifier: city.timeZoneIdentifier, orderIndex: index, isUserEdited: true))
                }
            }
            try? context.save()
            onCreated(trip)
            dismiss()
        }
    }
}

private struct TripActivityTypePicker: View {
    let styles: [TripActivityStyle]
    @Binding var selection: String?
    var prompt = "选择行程类型"
    var accessibilityName = "行程类型"
    @State private var presentation: ActivityPickerPresentation?

    private var selected: TripActivityStyle? {
        guard let selection else { return nil }
        return styles.first { $0.id == selection || $0.name == selection }
    }

    var body: some View {
        Button {
            let items = styles.compactMap { style -> StableActivityPickerItem? in
                guard let id = UUID(uuidString: style.id) else { return nil }
                return StableActivityPickerItem(id: id, name: style.name, icon: style.icon)
            }
            presentation = ActivityPickerPresentation(selectedValue: selection, suggestedItems: [], allItems: items)
        } label: {
            HStack(spacing: 12) {
                Text(selected?.name ?? prompt)
                    .foregroundStyle(selected == nil ? .secondary : .primary)
                Spacer(minLength: 12)
                Image(systemName: selected?.icon ?? FootprintIconDefaults.card)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(selected.flatMap { Color(hex: $0.colorHex) } ?? .secondary)
                    .frame(width: 24, height: 24)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(selected?.name ?? "未设置")
        .popover(item: $presentation) { value in
            StableActivityPickerPopover(
                selectedValue: value.selectedValue,
                suggestedItems: value.suggestedItems,
                allItems: value.allItems,
                onSelect: { id in
                    selection = id?.uuidString
                }
            )
        }
    }
}

private struct TripDayCitySection: View {
    let day: Date
    /// Overrides the date heading, e.g. "第2天" for a plan without dates.
    var title: String? = nil
    var footer: String? = nil
    let cities: [TripCitySelection]
    let detectedCities: [TripImportedCity]
    /// Offered on an empty day after a day with cities.
    var onCopyPrevious: (() -> Void)? = nil
    let onAdd: () -> Void
    let onRemove: (TripCitySelection) -> Void

    var body: some View {
        Section {
            ForEach(Array(detectedCities.enumerated()), id: \.offset) { _, city in
                HStack {
                    Label(city.countryName.isEmpty ? city.cityName : "\(city.cityName)，\(city.countryName)", systemImage: "location.fill")
                    Spacer()
                    Text("已识别")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(cities, id: \.key) { city in
                HStack {
                    Label(city.displayName, systemImage: "building.2")
                    Spacer()
                    Button(role: .destructive) { onRemove(city) } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
            }
            Button(action: onAdd) { Label("添加城市", systemImage: "plus.circle") }
            if cities.isEmpty, detectedCities.isEmpty, let onCopyPrevious {
                Button(action: onCopyPrevious) {
                    Label("沿用前一天的城市", systemImage: "arrow.turn.right.down")
                }
            }
        } header: {
            Text(title ?? day.formatted(date: .complete, time: .omitted))
        } footer: {
            if let footer {
                Text(footer)
            }
        }
    }
}

private struct TripIntroductionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var homeCities: [HomeCity]
    @State private var selectedCity: TripCitySelection?
    @State private var showingCitySearch = false
    @State private var enableScanning = true
    let onFinished: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TripIntroductionHeroView()
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

                Section("设置常居地") {
                    Button { showingCitySearch = true } label: {
                        HStack {
                            Image(systemName: "magnifyingglass")
                            Text(selectedCity?.displayName ?? "选择城市")
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                    }
                }
                Section("自动整理") {
                    Toggle("自动生成行程", isOn: $enableScanning)
                    Text("离开常居地后自动开始，回来后结束；随时可以在设置中关闭。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置出行")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        finishIntroduction()
                    } label: {
                        Text("完成设置")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedCity == nil)

                    Button("跳过") {
                        skipIntroduction()
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 36)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled()
        .onAppear {
            guard let home = homeCities.first else { return }
            selectedCity = TripCitySelection(home)
        }
        .sheet(isPresented: $showingCitySearch) {
            TripCitySearchView(showsCurrentLocation: true) { selectedCity = $0; showingCitySearch = false }
        }
    }

    private func finishIntroduction() {
        guard let city = selectedCity else { return }
        if let home = homeCities.first {
            city.apply(to: home)
            home.updatedAt = Date()
        } else {
            context.insert(city.makeHomeCity())
        }
        try? context.save()
        UserDefaults.standard.set(enableScanning, forKey: "tripAutomaticRecognitionEnabled")
        UserDefaults.standard.set(true, forKey: "tripIntroductionCompleted")
        dismiss()
        onFinished()
    }

    private func skipIntroduction() {
        UserDefaults.standard.set(true, forKey: "tripIntroductionCompleted")
        dismiss()
    }
}

private struct TripIntroductionHeroView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.regularMaterial)

            ZStack {
                TripIntroductionBackgroundIcon(
                    "airplane",
                    color: .blue,
                    size: 38,
                    rotation: -18
                )
                .offset(x: 118, y: -54)

                TripIntroductionBackgroundIcon(
                    "car.side.fill",
                    color: .orange,
                    size: 28,
                    rotation: 8
                )
                .offset(x: -132, y: 54)

                TripIntroductionBackgroundIcon(
                    "tram.fill",
                    color: .purple,
                    size: 24,
                    rotation: -7
                )
                .offset(x: 142, y: 57)

                TripIntroductionBackgroundIcon(
                    "bicycle",
                    color: .green,
                    size: 32,
                    rotation: 13
                )
                .offset(x: -124, y: -55)

                TripIntroductionBackgroundIcon(
                    "ferry.fill",
                    color: .cyan,
                    size: 20,
                    rotation: -12
                )
                .offset(x: 72, y: -72)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)

            VStack(spacing: 12) {
                Image(systemName: "map.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Color.dfkAccent)

                Text("过去的旅程，未来的计划")
                    .font(.title2.bold())

                Text("自动识别历史行程，也能辅助规划下一次出行。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 18) {
                    Label("自动整理", systemImage: "clock.arrow.circlepath")
                    Label("轻松规划", systemImage: "calendar.badge.plus")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.dfkAccent)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
        }
        .frame(maxWidth: .infinity, minHeight: 190)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }
}

private struct TripIntroductionBackgroundIcon: View {
    let systemName: String
    let color: Color
    let size: CGFloat
    let rotation: Double

    init(_ systemName: String, color: Color, size: CGFloat, rotation: Double) {
        self.systemName = systemName
        self.color = color
        self.size = size
        self.rotation = rotation
    }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(color.opacity(0.2))
            .rotationEffect(.degrees(rotation))
    }
}

private struct TripCitySelection: Hashable, Sendable {
    let cityName: String
    let cityIdentifier: String?
    let countryCode: String
    let countryName: String
    let administrativeArea: String?
    let latitude: Double
    let longitude: Double
    let timeZoneIdentifier: String?

    init(_ home: HomeCity) {
        cityName = home.cityName; countryCode = home.countryCode; countryName = home.countryName
        cityIdentifier = home.cityIdentifier
        administrativeArea = nil
        latitude = home.latitude ?? 0; longitude = home.longitude ?? 0; timeZoneIdentifier = home.timeZoneIdentifier
    }

    init(_ city: ConfiguredTripCity) {
        cityName = city.cityName; countryCode = city.countryCode; countryName = city.countryName
        cityIdentifier = nil
        administrativeArea = city.group
        latitude = city.latitude; longitude = city.longitude; timeZoneIdentifier = city.timeZoneIdentifier
    }

    var displayName: String { countryName.isEmpty ? cityName : "\(cityName)，\(countryName)" }
    var key: String { tripCityIdentityKey(identifier: cityIdentifier, countryCode: countryCode, cityName: cityName) }

    func makeHomeCity() -> HomeCity {
        let home = HomeCity(cityName: cityName, countryCode: countryCode, countryName: countryName, cityIdentifier: cityIdentifier)
        apply(to: home)
        return home
    }

    func apply(to home: HomeCity) {
        home.cityName = cityName; home.countryCode = countryCode; home.countryName = countryName
        home.cityIdentifier = cityIdentifier
        home.latitude = latitude; home.longitude = longitude; home.timeZoneIdentifier = timeZoneIdentifier
    }
}

private struct TripCityInitialGroup {
    let name: String
    let cities: [TripCitySelection]
}

private struct TripCityCatalogEntry {
    let item: ConfiguredTripCity
    let searchKey: String
}

private struct TripCitySearchView: View {
    private enum MajorCityScope: String, CaseIterable, Identifiable {
        case domestic
        case international

        var id: Self { self }
        var title: String { self == .domestic ? "国内" : "国外" }
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = PlacePickerViewModel()
    @State private var query = ""
    @State private var cityResults: [TripCitySelection] = []
    @State private var isNormalizingResults = false
    @State private var currentCity: TripCitySelection?
    @State private var isResolvingCurrentCity = false
    @State private var majorCityScope: MajorCityScope = .domestic
    @State private var normalizationRequestID = UUID()
    @State private var draggedCityInitial: String?
    @State private var resolvingCityKey: String?
    /// Major-city sections and search keys, built once off the main thread
    /// because every entry needs ICU transliteration.
    @State private var majorCityGroupsByScope: [String: [TripCityInitialGroup]] = [:]
    @State private var catalogSearchEntries: [TripCityCatalogEntry] = []
    var showsCurrentLocation = false
    let onSelect: (TripCitySelection) -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    cityListContent
                }
                .overlay(alignment: .trailing) {
                    if trimmedQuery.isEmpty {
                        cityIndexOverlay(proxy)
                    }
                }
            }
            .onChange(of: query) { _, value in
                normalizationRequestID = UUID()
                cityResults = localCatalogMatches(value)
                isNormalizingResults = false
                search.search(query: value, userCoord: nil)
            }
            .onChange(of: search.searchResults) { _, results in
                let requestID = UUID()
                normalizationRequestID = requestID
                Task { await normalizeCityResults(results, query: query, requestID: requestID) }
            }
            .navigationTitle("选择城市")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索城市"
            )
            .task { await resolveCurrentCityIfNeeded() }
            .task { await loadCityCatalog() }
        }
    }

    @MainActor
    private func loadCityCatalog() async {
        guard catalogSearchEntries.isEmpty else { return }
        let configured = AppConfig.shared.tripMajorCities
        let catalog = await Task.detached(priority: .userInitiated) {
            Self.buildCityCatalog(configured)
        }.value
        majorCityGroupsByScope = catalog.groups
        catalogSearchEntries = catalog.entries
    }

    nonisolated private static func buildCityCatalog(
        _ configured: [ConfiguredTripCity]
    ) -> (groups: [String: [TripCityInitialGroup]], entries: [TripCityCatalogEntry]) {
        let entries = configured.map { item in
            let searchText = ([item.cityName, item.countryName, item.countryCode] + (item.searchAliases ?? []))
                .joined(separator: " ")
            return TripCityCatalogEntry(item: item, searchKey: normalizedPlaceSearchKey(searchText))
        }
        var groupsByScope: [String: [TripCityInitialGroup]] = [:]
        for scope in MajorCityScope.allCases.map(\.rawValue) {
            var groups: [String: [(selection: TripCitySelection, sortKey: String)]] = [:]
            for item in configured where item.scope == scope {
                groups[cityInitial(item), default: []].append((TripCitySelection(item), normalizedPlaceSearchKey(item.cityName)))
            }
            groupsByScope[scope] = groups.keys.sorted().map { initial in
                let cities = (groups[initial] ?? []).sorted { $0.sortKey < $1.sortKey }.map(\.selection)
                return TripCityInitialGroup(name: initial, cities: cities)
            }
        }
        return (groupsByScope, entries)
    }

    @ViewBuilder
    private var cityListContent: some View {
        if showsCurrentLocation {
            currentLocationSection
        }
        if trimmedQuery.isEmpty {
            majorCitySections
        } else {
            searchResultSection
        }
    }

    @ViewBuilder
    private var currentLocationSection: some View {
        Section("当前位置") {
            if let currentCity {
                Button { onSelect(currentCity) } label: {
                    Label(currentCity.displayName, systemImage: "location.fill")
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if isResolvingCurrentCity {
                HStack {
                    ProgressView()
                    Text("正在获取当前城市…").foregroundStyle(.secondary)
                }
            } else {
                Label("暂时无法获取当前城市", systemImage: "location.slash")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var majorCitySections: some View {
        Picker("城市范围", selection: $majorCityScope) {
            Text("国内").tag(MajorCityScope.domestic)
            Text("国外").tag(MajorCityScope.international)
        }
        .pickerStyle(.segmented)
        .listRowInsets(EdgeInsets(top: 8, leading: 24, bottom: 8, trailing: 24))
        .listRowBackground(Color.clear)
        ForEach(groupedMajorCities, id: \.name) { group in
            Section(group.name) {
                ForEach(group.cities, id: \.key) { city in cityButton(city) }
            }
            .id(majorCitySectionID(group.name))
        }
    }

    @ViewBuilder
    private var searchResultSection: some View {
        Section("搜索结果") {
            if cityResults.isEmpty {
                if isNormalizingResults || search.isSearching {
                    HStack {
                        ProgressView()
                        Text(isNormalizingResults ? "正在识别城市…" : "正在搜索…")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("未找到匹配的城市")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(cityResults, id: \.key) { city in cityButton(city) }
            }
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var groupedMajorCities: [TripCityInitialGroup] {
        majorCityGroupsByScope[majorCityScope.rawValue] ?? []
    }

    nonisolated private static func cityInitial(_ city: ConfiguredTripCity) -> String {
        let transliterated = city.cityName.applyingTransform(.toLatin, reverse: false) ?? city.cityName
        let latin = transliterated.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard let scalar = latin.uppercased().unicodeScalars.first(where: {
            (65...90).contains(Int($0.value))
        }) else { return "#" }
        return String(scalar)
    }

    private func majorCitySectionID(_ initial: String) -> String {
        "trip-city-section-\(majorCityScope.rawValue)-\(initial)"
    }

    private func cityIndexOverlay(_ proxy: ScrollViewProxy) -> some View {
        ZStack(alignment: .trailing) {
            if let draggedCityInitial {
                Text(draggedCityInitial)
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.trailing, 44)
            }

            GeometryReader { _ in
                let initials = groupedMajorCities.map(\.name)
                VStack(spacing: 0) {
                    ForEach(initials, id: \.self) { initial in
                        Text(initial)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(draggedCityInitial == initial ? Color.primary : Color.accentColor)
                            .frame(width: 28, height: 14)
                    }
                }
                .frame(width: 28)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            selectCityInitial(
                                at: value.location.y,
                                height: CGFloat(initials.count) * 14,
                                initials: initials,
                                proxy: proxy
                            )
                        }
                        .onEnded { _ in draggedCityInitial = nil }
                )
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(width: 28)
        }
        .padding(.vertical, 6)
        .padding(.trailing, 1)
    }

    private func selectCityInitial(
        at y: CGFloat,
        height: CGFloat,
        initials: [String],
        proxy: ScrollViewProxy
    ) {
        guard height > 0, !initials.isEmpty else { return }
        let maximumY = max(height - 0.001, 0)
        let boundedY = min(max(y, 0), maximumY)
        let index = min(Int(boundedY / height * CGFloat(initials.count)), initials.count - 1)
        let initial = initials[index]
        guard draggedCityInitial != initial else { return }
        draggedCityInitial = initial
        proxy.scrollTo(majorCitySectionID(initial), anchor: .top)
    }

    private func localCatalogMatches(_ value: String) -> [TripCitySelection] {
        let queryKey = normalizedPlaceSearchKey(value.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !queryKey.isEmpty else { return [] }
        // Catalog keys are precomputed; matching is a plain substring test.
        if !catalogSearchEntries.isEmpty {
            return catalogSearchEntries.compactMap { entry in
                entry.searchKey.contains(queryKey) ? TripCitySelection(entry.item) : nil
            }
        }
        return AppConfig.shared.tripMajorCities.compactMap { item in
            let searchText = ([item.cityName, item.countryName, item.countryCode] + (item.searchAliases ?? []))
                .joined(separator: " ")
            return normalizedPlaceSearchKey(searchText).contains(queryKey)
                ? TripCitySelection(item)
                : nil
        }
    }

    @ViewBuilder
    private func cityButton(_ city: TripCitySelection) -> some View {
        Button {
            Task { await selectResolvedCity(city) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(city.cityName).foregroundStyle(.primary)
                    let subtitle = city.countryCode.uppercased() == "CN"
                        ? city.administrativeArea
                        : city.countryName
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if resolvingCityKey == city.key { ProgressView() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(resolvingCityKey != nil)
    }

    @MainActor
    private func selectResolvedCity(_ city: TripCitySelection) async {
        guard resolvingCityKey == nil else { return }
        resolvingCityKey = city.key
        let identifier: String?
        if let cityIdentifier = city.cityIdentifier {
            identifier = cityIdentifier
        } else {
            identifier = await TripCityIdentityResolver.shared.identifier(
                coordinate: CLLocationCoordinate2D(latitude: city.latitude, longitude: city.longitude),
                cityName: city.cityName,
                countryCode: city.countryCode
            )
        }
        resolvingCityKey = nil
        onSelect(city.withIdentifier(identifier))
    }

    @MainActor
    private func resolveCurrentCityIfNeeded() async {
        guard showsCurrentLocation, currentCity == nil,
              let location = LocationManager.shared.lastLocation else { return }
        isResolvingCurrentCity = true
        let resolved = await citySelection(
            coordinate: location.coordinate,
            fallbackName: nil
        )
        currentCity = resolved
        if let resolved {
            cityResults.removeAll { $0.key == resolved.key }
        }
        isResolvingCurrentCity = false
    }

    @MainActor
    private func normalizeCityResults(_ results: [PlaceSearchResult], query: String, requestID: UUID) async {
        let expectedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expectedQuery.isEmpty else { cityResults = []; return }
        isNormalizingResults = true
        var normalized = localCatalogMatches(expectedQuery)
        var seen = Set(normalized.map(\.key))
        let foldedQuery = normalizedPlaceSearchKey(expectedQuery)
        for result in results.prefix(12) {
            guard requestID == normalizationRequestID, expectedQuery == trimmedQuery else { return }
            guard let city = await citySelection(
                coordinate: result.coordinate,
                fallbackName: supportedAdministrativeName(result.name, matching: expectedQuery),
                matchingQuery: expectedQuery
            ),
                  city.key != currentCity?.key else { continue }
            let searchableText = normalizedPlaceSearchKey("\(city.cityName) \(city.countryName) \(city.countryCode)")
            let resultAlias = normalizedPlaceSearchKey("\(result.name) \(result.address)")
            let matchesLocalizedCity = searchableText.contains(foldedQuery)
            let matchesForeignAlias = city.countryCode.uppercased() != "CN" && resultAlias.contains(foldedQuery)
            guard (matchesLocalizedCity || matchesForeignAlias), seen.insert(city.key).inserted else { continue }
            normalized.append(city)
        }
        guard requestID == normalizationRequestID, expectedQuery == trimmedQuery else { return }
        cityResults = normalized
        isNormalizingResults = false
    }

    private func citySelection(
        coordinate: CLLocationCoordinate2D,
        fallbackName: String?,
        matchingQuery: String? = nil
    ) async -> TripCitySelection? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let initialPlacemark = try? await CLGeocoder().reverseGeocodeLocation(location).first
        let initialCountryCode = initialPlacemark?.isoCountryCode ?? ""
        let usesChineseNames = initialCountryCode.uppercased() == "CN"
        let hierarchyLanguage = usesChineseNames ? "zh" : "en"
        let fallback = await OpenStreetMapGeocoder.shared.lookupInternationalHierarchy(
            coordinate: coordinate,
            language: hierarchyLanguage
        )
        let countryCode = initialCountryCode.isEmpty ? (fallback?.countryCode ?? "") : initialCountryCode
        let locale = countryCode.uppercased() == "CN"
            ? Locale(identifier: "zh-Hans-CN")
            : Locale(identifier: "en-US")
        let localizedPlacemark = try? await CLGeocoder()
            .reverseGeocodeLocation(location, preferredLocale: locale)
            .first
        let localizedCityCandidates = [
            localizedPlacemark?.locality,
            localizedPlacemark?.subAdministrativeArea,
            localizedPlacemark?.subLocality,
            localizedPlacemark?.administrativeArea
        ].compactMap { $0 }.filter { !$0.hasSuffix("街道") }
        let initialCityCandidates = [
            initialPlacemark?.locality,
            initialPlacemark?.subAdministrativeArea,
            initialPlacemark?.subLocality,
            initialPlacemark?.administrativeArea
        ].compactMap { $0 }.filter { !$0.hasSuffix("街道") }
        let localizedCity = localizedCityCandidates.first
        let initialCity = initialCityCandidates.first
        let city: String?
        let countryName: String
        if countryCode.uppercased() == "CN" {
            let candidates = localizedCityCandidates
                + [fallback?.cityName].compactMap { $0 }
                + initialCityCandidates
                + [fallbackName].compactMap { $0 }
            let queryKey = normalizedPlaceSearchKey(matchingQuery ?? "")
            city = candidates.first {
                let candidateKey = normalizedPlaceSearchKey($0)
                return !queryKey.isEmpty && (candidateKey.contains(queryKey) || queryKey.contains(candidateKey))
            } ?? candidates.first ?? fallbackName
            countryName = localizedPlacemark?.country ?? fallback?.countryName ?? initialPlacemark?.country ?? ""
        } else {
            let englishCity = [localizedCity, fallback?.cityName, initialCity]
                .compactMap { $0 }
                .first(where: containsLatinLetter)
            let englishCountry = [localizedPlacemark?.country, fallback?.countryName, initialPlacemark?.country]
                .compactMap { $0 }
                .first(where: containsLatinLetter)
            city = englishCity ?? localizedCity ?? fallback?.cityName ?? initialCity ?? fallbackName
            countryName = englishCountry ?? ""
        }
        guard let city, !city.isEmpty else { return nil }
        let resolvedCountryCode = localizedPlacemark?.isoCountryCode ?? fallback?.countryCode ?? initialPlacemark?.isoCountryCode ?? ""
        let cityIdentifier = await TripCityIdentityResolver.shared.identifier(
            coordinate: coordinate,
            cityName: city,
            countryCode: resolvedCountryCode
        )
        return TripCitySelection(
            cityName: city,
            cityIdentifier: cityIdentifier,
            countryCode: resolvedCountryCode,
            countryName: countryName,
            administrativeArea: localizedPlacemark?.administrativeArea ?? initialPlacemark?.administrativeArea,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            timeZoneIdentifier: localizedPlacemark?.timeZone?.identifier ?? initialPlacemark?.timeZone?.identifier
        )
    }

    private func supportedAdministrativeName(_ value: String, matching query: String) -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let supportedSuffixes = ["自治县", "自治旗", "民族乡", "民族苏木", "林区", "特区", "市", "县", "旗", "镇", "乡", "苏木"]
        guard let suffix = supportedSuffixes.first(where: name.hasSuffix) else { return nil }
        let nameKey = normalizedPlaceSearchKey(name)
        let baseNameKey = normalizedPlaceSearchKey(String(name.dropLast(suffix.count)))
        let queryKey = normalizedPlaceSearchKey(query)
        guard !queryKey.isEmpty, nameKey == queryKey || baseNameKey == queryKey else { return nil }
        return name
    }

    private func containsLatinLetter(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            (65...90).contains(Int(scalar.value)) || (97...122).contains(Int(scalar.value))
        }
    }
}

private extension TripCitySelection {
    init(cityName: String, cityIdentifier: String?, countryCode: String, countryName: String, administrativeArea: String?, latitude: Double, longitude: Double, timeZoneIdentifier: String?) {
        self.cityName = cityName; self.countryCode = countryCode; self.countryName = countryName
        self.cityIdentifier = cityIdentifier
        self.administrativeArea = administrativeArea
        self.latitude = latitude; self.longitude = longitude; self.timeZoneIdentifier = timeZoneIdentifier
    }

    func withIdentifier(_ identifier: String?) -> TripCitySelection {
        TripCitySelection(
            cityName: cityName,
            cityIdentifier: identifier,
            countryCode: countryCode,
            countryName: countryName,
            administrativeArea: administrativeArea,
            latitude: latitude,
            longitude: longitude,
            timeZoneIdentifier: timeZoneIdentifier
        )
    }
}

private struct TripOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var homeCities: [HomeCity]
    @AppStorage("tripAutomaticRecognitionEnabled") private var automaticRecognition = true
    @AppStorage("tripNotificationsEnabled") private var notificationsEnabled = true
    @State private var scanManager = TripScanManager.shared
    @State private var selectedCity: TripCitySelection?
    @State private var showingCitySearch = false
    @State private var confirmingRescan = false

    var body: some View {
        NavigationStack {
            Form {
                Section("常居地") {
                    Button { showingCitySearch = true } label: {
                        HStack {
                            Image(systemName: "magnifyingglass")
                            Text(selectedCity?.displayName ?? "选择城市")
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                    }
                    Text("离开这里时开始一段行程，回来后自动结束。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("自动整理") {
                    Toggle("自动生成行程", isOn: $automaticRecognition)
                    Toggle("行程动态提醒", isOn: $notificationsEnabled)
                }
                Section {
                    Button("重新整理历史行程", role: .destructive) { confirmingRescan = true }
                        .disabled(scanManager.isScanning || !automaticRecognition || selectedCity == nil)
                } footer: {
                    Text("根据现有足迹重新生成自动行程。你创建或修改过的行程不会改变。")
                }
            }
            .navigationTitle("出行设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                selectedCity = homeCities.first.map(TripCitySelection.init)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
        }
        .sheet(isPresented: $showingCitySearch) {
            TripCitySearchView(showsCurrentLocation: true) { selectedCity = $0; showingCitySearch = false }
        }
        .alert("重新整理历史行程？", isPresented: $confirmingRescan) {
            Button("取消", role: .cancel) {}
            Button("重新整理", role: .destructive) {
                save(dismissAfter: false)
                scanManager.rebuildHistoryFromSettings()
            }
        } message: {
            Text("将根据现有足迹重新生成自动行程。你创建或修改过的行程不会改变。")
        }
    }

    private func save(dismissAfter: Bool = true) {
        if let existing = homeCities.first {
            if let selectedCity { selectedCity.apply(to: existing); existing.updatedAt = Date() }
            else { context.delete(existing) }
        } else if let selectedCity {
            context.insert(selectedCity.makeHomeCity())
        }
        for duplicate in homeCities.dropFirst() { context.delete(duplicate) }
        try? context.save()
        if dismissAfter { dismiss() }
    }
}

private struct PlannedTripPlanModelKey: Equatable {
    let dayCount: Int
    let cityCount: Int
    let itemCount: Int
    let homeCount: Int
    let saveRevision: Int
}

/// ID-based plan of one trip: day order, item order, per-day stops and cities,
/// sequence numbers, route origins and map coordinates. Built in a background
/// context so the detail view never filters or sorts the whole store.
private struct PlannedTripPlanModel: Sendable {
    var dayIDs: [UUID] = []
    /// Every item of the trip in day order, then item order.
    var orderedItemIDs: [UUID] = []
    /// Stops of each day sorted by order index.
    var stopIDsByDay: [UUID: [UUID]] = [:]
    /// Cities of each day sorted by order index.
    var cityIDsByDay: [UUID: [UUID]] = [:]
    var sequenceNumberByItemID: [UUID: Int] = [:]
    var originByItemID: [UUID: TripPlanOrigin] = [:]
    var coordinateByItemID: [UUID: CLLocationCoordinate2D] = [:]
    /// First stop still planned, regardless of trip state.
    var nextStopID: UUID?
    var mapStopIDs: [UUID] = []
    var mapCoordinates: [CLLocationCoordinate2D] = []
    var coordinateKey = 0
    var routeKey = 0
    var cityNames: [String] = []
    var stopCount = 0
    var arrangedDayCount = 0
    var hasLegacyTransports = false

    static func build(container: ModelContainer, tripID: UUID) -> PlannedTripPlanModel {
        let context = ModelContext(container)
        let days = ((try? context.fetch(FetchDescriptor<TripDay>(predicate: #Predicate { $0.tripID == tripID }))) ?? [])
            .sorted { $0.day == $1.day ? $0.orderIndex < $1.orderIndex : $0.day < $1.day }
        let dayIDList = days.map(\.id)
        let items = (try? context.fetch(FetchDescriptor<TripItem>(predicate: #Predicate { dayIDList.contains($0.tripDayID) }))) ?? []
        let cities = (try? context.fetch(FetchDescriptor<TripDayCity>(predicate: #Predicate { dayIDList.contains($0.tripDayID) }))) ?? []
        let home = ((try? context.fetch(FetchDescriptor<HomeCity>())) ?? []).first

        var model = PlannedTripPlanModel()
        model.dayIDs = dayIDList
        let dayOrder = Dictionary(days.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let ordered = items.sorted {
            let leftDay = dayOrder[$0.tripDayID] ?? .max
            let rightDay = dayOrder[$1.tripDayID] ?? .max
            return leftDay == rightDay ? $0.orderIndex < $1.orderIndex : leftDay < rightDay
        }
        let stopKind = TripItemKind.stop.rawValue
        model.orderedItemIDs = ordered.map(\.id)
        let stopsByDay = Dictionary(grouping: items.filter { $0.kindRaw == stopKind }, by: \.tripDayID)
        model.stopIDsByDay = stopsByDay.mapValues { $0.sorted { $0.orderIndex < $1.orderIndex }.map(\.id) }
        let citiesByDay = Dictionary(grouping: cities, by: \.tripDayID)
            .mapValues { $0.sorted { $0.orderIndex < $1.orderIndex } }
        model.cityIDsByDay = citiesByDay.mapValues { $0.map(\.id) }

        let homeOrigin: TripPlanOrigin? = home.flatMap { home in
            guard let latitude = home.latitude, let longitude = home.longitude else { return nil }
            return TripPlanOrigin(
                name: home.cityName.isEmpty ? "常居地" : home.cityName,
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            )
        }
        for (index, item) in ordered.enumerated() where model.sequenceNumberByItemID[item.id] == nil {
            model.sequenceNumberByItemID[item.id] = index + 1
            if let latitude = item.latitude, let longitude = item.longitude {
                model.coordinateByItemID[item.id] = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            }
            if index > 0,
               let latitude = ordered[index - 1].latitude,
               let longitude = ordered[index - 1].longitude {
                let previous = ordered[index - 1]
                model.originByItemID[item.id] = TripPlanOrigin(
                    name: previous.placeName ?? previous.address ?? previous.cityName ?? "上一站",
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                )
            } else if let homeOrigin {
                model.originByItemID[item.id] = homeOrigin
            }
        }
        model.nextStopID = ordered.first { $0.kindRaw == stopKind && $0.planStatusRaw == "planned" }?.id
        model.hasLegacyTransports = ordered.contains { $0.kindRaw == TripItemKind.transport.rawValue }

        let mapStops = ordered.filter { item in
            guard let latitude = item.latitude, let longitude = item.longitude else { return false }
            return CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
        }
        model.mapStopIDs = mapStops.map(\.id)
        let orderedCities = days.flatMap { citiesByDay[$0.id] ?? [] }
        let stopCoordinates = mapStops.compactMap { item -> CLLocationCoordinate2D? in
            guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        model.mapCoordinates = !stopCoordinates.isEmpty ? stopCoordinates : orderedCities.compactMap { city in
            guard let latitude = city.latitude, let longitude = city.longitude else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
        }
        var coordinateHasher = Hasher()
        for coordinate in model.mapCoordinates {
            coordinateHasher.combine(String(format: "%.6f,%.6f", coordinate.latitude, coordinate.longitude))
        }
        model.coordinateKey = coordinateHasher.finalize()
        var routeHasher = Hasher()
        for stop in mapStops {
            routeHasher.combine("\(stop.id)|\(stop.latitude ?? 0),\(stop.longitude ?? 0)|\(stop.transportTypeRaw ?? "")")
        }
        model.routeKey = routeHasher.finalize()

        var seenCityNames = Set<String>()
        model.cityNames = orderedCities.compactMap {
            seenCityNames.insert($0.cityName.lowercased()).inserted ? $0.cityName : nil
        }
        model.stopCount = ordered.filter { $0.kindRaw == stopKind }.count
        model.arrangedDayCount = days.filter { !(model.stopIDsByDay[$0.id] ?? []).isEmpty }.count
        return model
    }
}

/// Camera framing shared by the trip maps: filters coordinates, computes the
/// map rect and a stable key. Pure value work, safe off the main thread.
private func tripCameraFraming(
    coordinates: [CLLocationCoordinate2D],
    viewport: CGSize,
    visibleRect: CGRect,
    keySuffix: String
) -> (rect: MKMapRect, key: String)? {
    let valid = coordinates.filter { CLLocationCoordinate2DIsValid($0) }
    guard !valid.isEmpty,
          let rect = FootprintCameraFraming.mapRect(
              coordinates: valid,
              viewport: viewport,
              visibleRect: visibleRect
          ) else { return nil }
    let key = valid
        .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
        .sorted()
        .joined(separator: "|")
        + keySuffix
    return (rect, key)
}

private struct PlannedTripDetailView: View {
    @Environment(\.modelContext) private var context
    @State private var scanManager = TripScanManager.shared
    let trip: Trip
    let onClose: () -> Void
    @Query private var allTrips: [Trip]
    @Query private var allDays: [TripDay]
    @Query private var allCities: [TripDayCity]
    @Query private var allItems: [TripItem]
    @Query private var homeCities: [HomeCity]
    @State private var editorMode: PlannedTripEditorMode?
    @State private var showingStartOptions = false
    @State private var showingStartDatePicker = false
    @State private var chosenStartDay = Date()
    @State private var showingEndConfirmation = false
    @State private var showingCancelActiveConfirmation = false
    @State private var postponedStartDay = Date()
    @State private var activeTripConflict: Trip?
    @State private var routeSelection: TripPlanRouteSelection?
    @State private var placeSelection: TripPlaceDetailSelection?
    @State private var pendingPlanStatusItem: TripItem?
    @State private var requestedArrivalConfirmationItem: TripItem?
    @State private var mapPosition: MapCameraPosition = .automatic
    @State private var showingPlanSheet = false
    @State private var planDetent: PresentationDetent = .medium
    @State private var plannedRoutes: [UUID: TripPlannedRoute] = [:]
    @State private var routePreferenceVersion = 0
    @State private var activityStyles: [TripActivityStyle] = []
    @State private var activityPickerPresentation: ActivityPickerPresentation?
    @State private var mapViewportSize: CGSize = .zero
    @State private var visiblePlanItemIDs = Set<UUID>()
    @State private var visibleCompactPlanItemIDs = Set<UUID>()
    @State private var compactPlanViewportWidth: CGFloat = 0
    @State private var renderedPlanCameraCoordinateKey = ""
    @State private var visiblePlanMapUpdateTask: Task<Void, Never>?
    @State private var latestVisiblePlanItemIDs = Set<UUID>()
    @State private var followsVisiblePlanTimelineContent = false
    @State private var sharePayload: DFKShareCardPayload?
    /// Ordering, sequence numbers, origins and map coordinates, rebuilt off the
    /// main thread whenever the trip store changes. The dictionaries resolve
    /// the model's IDs to the live query objects.
    @State private var planModel = PlannedTripPlanModel()
    @State private var planDayObjects: [UUID: TripDay] = [:]
    @State private var planItemObjects: [UUID: TripItem] = [:]
    @State private var planCityObjects: [UUID: TripDayCity] = [:]
    @State private var isPlanModelLoaded = false
    @State private var planSaveRevision = 0
    @State private var didMigrateLegacyPlannedTransports = false
    @State private var planFitGeneration = 0

    private var plannedTimelineDetentHeight: CGFloat { collapsedTimelineDetentHeight + 82 }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var mapDivision: DisplayFoldDivision?

    private var usesSidebarLayout: Bool {
        mapDivision != nil || horizontalSizeClass == .regular
    }

    private var planSheetPresentation: Binding<Bool> {
        Binding(
            get: { showingPlanSheet && !usesSidebarLayout },
            set: { showingPlanSheet = $0 }
        )
    }

    private var days: [TripDay] {
        planModel.dayIDs.compactMap { livePlanObject(planDayObjects[$0]) }
    }

    private var cityNames: [String] { planModel.cityNames }

    private var arrangedDayCount: Int { planModel.arrangedDayCount }

    private func livePlanObject<Model: PersistentModel>(_ object: Model?) -> Model? {
        // A row deleted since the last rebuild is skipped until the index catches up.
        guard let object, object.modelContext != nil else { return nil }
        return object
    }

    private var planModelKey: PlannedTripPlanModelKey {
        PlannedTripPlanModelKey(
            dayCount: allDays.count,
            cityCount: allCities.count,
            itemCount: allItems.count,
            homeCount: homeCities.count,
            saveRevision: planSaveRevision
        )
    }

    /// Saves to the trip store from any context rebuild the plan model.
    private var tripStoreDidSave: Publishers.ReceiveOn<Publishers.Filter<NotificationCenter.Publisher>, RunLoop> {
        let container = context.container
        return NotificationCenter.default.publisher(for: ModelContext.didSave)
            .filter { ($0.object as? ModelContext)?.container === container }
            .receive(on: RunLoop.main)
    }

    @MainActor
    private func rebuildPlanModel() async {
        let container = context.container
        let tripID = trip.id
        let model = await Task.detached(priority: .userInitiated) {
            PlannedTripPlanModel.build(container: container, tripID: tripID)
        }.value
        guard !Task.isCancelled else { return }
        // One pass over the live query results per change.
        let dayIDs = Set(model.dayIDs)
        planDayObjects = Dictionary(
            allDays.filter { dayIDs.contains($0.id) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        planItemObjects = Dictionary(
            allItems.filter { dayIDs.contains($0.tripDayID) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        planCityObjects = Dictionary(
            allCities.filter { dayIDs.contains($0.tripDayID) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        planModel = model
        let isFirstLoad = !isPlanModelLoaded
        isPlanModelLoaded = true
        if !didMigrateLegacyPlannedTransports {
            didMigrateLegacyPlannedTransports = true
            if model.hasLegacyTransports { migrateLegacyPlannedTransports() }
        }
        if isFirstLoad { presentRequestedArrivalConfirmationIfNeeded() }
    }

    var body: some View {
        let layout = DisplayFoldDivision.layout(for: mapDivision)
        return layout {
            if usesSidebarLayout {
                plannedTripSheet
                    .frame(minWidth: mapDivision == nil ? 300 : nil, idealWidth: mapDivision == nil ? 340 : nil, maxWidth: mapDivision == nil ? 380 : .infinity)
                    .frame(width: mapDivision?.stacksVertically == false ? mapDivision?.leadingExtent : nil,
                           height: mapDivision?.stacksVertically == true ? mapDivision?.leadingExtent : nil)
                Divider()
            }

            GeometryReader { detailViewport in
                ZStack(alignment: .bottom) {
                Map(position: $mapPosition) {
                    UserAnnotation()
                    if plannedMapStops.isEmpty {
                        ForEach(days.flatMap { cities(for: $0) }) { city in
                            if let latitude = city.latitude, let longitude = city.longitude {
                                Marker(city.cityName, coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
                                    .tint(Color.dfkAccent)
                            }
                        }
                    }
                    ForEach(plannedMapStops) { item in
                        if let latitude = item.latitude, let longitude = item.longitude {
                            Annotation(item.placeName ?? item.cityName ?? "地点", coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) {
                                Button { placeSelection = TripPlaceDetailSelection(item: item) } label: {
                                    TripPlanSequenceMarker(
                                        number: planSequenceNumber(for: item),
                                        size: ContinuousTimelineLayout.markerSize,
                                        isEmphasized: true,
                                        tint: item.id == nextDestinationID ? .blue : .dfkAccent
                                    )
                                    .scaleEffect(item.id == nextDestinationID ? 1.22 : 1)
                                    .padding(7)
                                    .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    ForEach(plannedMapStops) { destination in
                        if let route = plannedRoutes[destination.id] {
                            MapPolyline(route.polyline)
                                .browseStroke(
                                    destination.id == nextDestinationID ? Color.blue : Color.dfkAccent, opacity: destination.id == nextDestinationID ? 1 : 0.78,
                                    style: StrokeStyle(lineWidth: destination.id == nextDestinationID ? 7 : 6)
                                )
                        } else if let pair = plannedRoutePair(endingAt: destination) {
                            MapPolyline(coordinates: [pair.0, pair.1])
                                .browseStroke(
                                    destination.id == nextDestinationID ? Color.blue : Color.dfkAccent, opacity: destination.id == nextDestinationID ? 0.8 : 0.5,
                                    style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [5, 5])
                                )
                        }
                    }
                }
                .browseMapStyle(elevation: .realistic)
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                    MapScaleView()
                }
                .safeAreaPadding(.top, currentTopSafeAreaInset)
                .ignoresSafeArea()
                .overlay {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear {
                                mapViewportSize = proxy.size
                                fitPlannedMap()
                            }
                            .onChange(of: proxy.size) { _, size in
                                mapViewportSize = size
                                fitPlannedMap()
                            }
                    }
                    .allowsHitTesting(false)
                }

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .tripCloseButtonStyle()
                    .padding(.leading, 16)
                    .padding(
                        .top,
                        max(detailViewport.safeAreaInsets.top, currentTopSafeAreaInset) + 8
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .zIndex(20)
                }
                .onChange(of: plannedMapCoordinateKey) { _, _ in fitPlannedMap() }
            }
            .ignoresSafeArea()
        }
        .onGeometryChange(for: DisplayFoldDivision?.self) { DisplayFoldDivision($0) } action: { mapDivision = $0 }
        .background {
            DFKEdgeDismissGesture(onDismiss: onClose)
        }
        .sheet(isPresented: planSheetPresentation) {
            plannedTripSheet
                .presentationDetents(
                    [.height(plannedTimelineDetentHeight), .medium, .large],
                    selection: $planDetent
                )
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .presentationBackgroundInteraction(.enabled)
                .interactiveDismissDisabled()
        }
        .task {
            activityStyles = await TripScanManager.shared.activityStyles()
            showingPlanSheet = true
        }
        .task(id: planModelKey) { await rebuildPlanModel() }
        .onReceive(tripStoreDidSave) { _ in planSaveRevision &+= 1 }
        .task(id: plannedRouteKey) { await loadPlannedRoutes() }
        .onChange(of: planDetent) { _, _ in
            visiblePlanMapUpdateTask?.cancel()
            if isPlanSheetCollapsed {
                renderedPlanCameraCoordinateKey = ""
                if followsVisiblePlanTimelineContent, !visibleCompactPlanItemIDs.isEmpty {
                    fitPlannedMap(to: visibleCompactPlanItemIDs)
                } else {
                    fitPlannedMap()
                }
            } else if isPlanSheetMedium {
                renderedPlanCameraCoordinateKey = ""
                if followsVisiblePlanTimelineContent, !visiblePlanItemIDs.isEmpty {
                    fitPlannedMap(to: visiblePlanItemIDs)
                } else {
                    fitPlannedMap()
                }
            }
        }
        .onChange(of: visiblePlanItemIDs) { _, itemIDs in
            guard followsVisiblePlanTimelineContent, !itemIDs.isEmpty, isPlanSheetMedium else { return }
            visiblePlanMapUpdateTask?.cancel()
            let targetItemIDs = itemIDs
            visiblePlanMapUpdateTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled,
                      isPlanSheetMedium,
                      targetItemIDs == latestVisiblePlanItemIDs else { return }
                fitPlannedMap(to: targetItemIDs)
            }
        }
        .onChange(of: visibleCompactPlanItemIDs) { _, itemIDs in
            guard followsVisiblePlanTimelineContent, !itemIDs.isEmpty, isPlanSheetCollapsed else { return }
            visiblePlanMapUpdateTask?.cancel()
            let targetItemIDs = itemIDs
            visiblePlanMapUpdateTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard !Task.isCancelled, targetItemIDs == visibleCompactPlanItemIDs else { return }
                fitPlannedMap(to: targetItemIDs)
            }
        }
        .onDisappear {
            visiblePlanMapUpdateTask?.cancel()
        }
        .onChange(of: scanManager.requestedTripArrivalStopID) { _, _ in
            presentRequestedArrivalConfirmationIfNeeded()
        }
    }

    private var currentTopSafeAreaInset: CGFloat {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow.safeAreaInsets.top
            }
        }
        return 0
    }

    private var isPlanSheetCollapsed: Bool {
        planDetent == .height(plannedTimelineDetentHeight)
    }

    private var isPlanSheetMedium: Bool {
        planDetent == .medium
    }

    private var plannedSheetSubtitle: String {
        if trip.datesUserEdited {
            let year = Calendar.autoupdatingCurrent.component(.year, from: trip.plannedStartDay)
            return "\(year)年 · 共\(max(1, days.count))天"
        }
        if !cityNames.isEmpty { return cityNames.joined(separator: " · ") }
        return "\(planModel.stopCount)个地点"
    }

    private var showsPlannedLifecycleActions: Bool {
        (trip.state == .planned && (planModel.stopCount == 0 || !trip.datesUserEdited)) || trip.state == .active
    }

    @ViewBuilder
    private var plannedLifecycleActionBar: some View {
        if trip.state == .planned && planModel.stopCount == 0 {
            Button { editorMode = .itinerary } label: {
                Text("安排行程")
                    .font(.headline)
                    .padding(.horizontal, 28)
            }
            .dfkPrimaryActionButtonStyle()
            .buttonBorderShape(.capsule)
            .tint(Color.dfkAccent)
            .disabled(!isPlanModelLoaded)
        } else if trip.state == .planned && !trip.datesUserEdited {
            Button { prepareToStart() } label: {
                Text("开始行程")
                    .font(.headline)
                    .padding(.horizontal, 28)
            }
            .dfkPrimaryActionButtonStyle()
            .buttonBorderShape(.capsule)
            .tint(Color.dfkAccent)
            // Anchored to the button so it pops where the user tapped.
            .confirmationDialog("开始行程", isPresented: $showingStartOptions, titleVisibility: .visible) {
                Button("今天出发") { startTrip(shiftingToToday: true) }
                Button("选择出发日期…") {
                    chosenStartDay = Calendar.autoupdatingCurrent.startOfDay(for: Date())
                    showingStartDatePicker = true
                }
                Button("取消", role: .cancel) { }
            }
        } else if trip.state == .active {
            HStack {
                Button("推迟行程") {
                    let calendar = Calendar.autoupdatingCurrent
                    postponedStartDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
                    showingCancelActiveConfirmation = true
                }
                .tripFloatingActionButtonStyle()
                .tint(.orange)

                Spacer(minLength: 24)

                Button("结束行程", role: .destructive) {
                    showingEndConfirmation = true
                }
                .tripFloatingActionButtonStyle()
                .tint(.red)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var plannedTripSheet: some View {
        NavigationStack {
            Group {
                if isPlanSheetCollapsed {
                    compactPlanTimeline
                } else {
                    ScrollViewReader { proxy in
                        GeometryReader { viewport in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: Self.planRowSpacing, pinnedViews: [.sectionHeaders]) {
                                    if !trip.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text(trip.notes)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                    }

                                    ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                                        plannedDaySection(day, index: index)
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                            .contentMargins(
                                .bottom,
                                showsPlannedLifecycleActions ? 88 : 16,
                                for: .scrollContent
                            )
                            .tripTimelineHiddenScrollEdges()
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 8)
                                    .onChanged { value in
                                        guard abs(value.translation.height) > abs(value.translation.width) else { return }
                                        followsVisiblePlanTimelineContent = true
                                    }
                            )
                            .background(Color.clear)
                            .coordinateSpace(name: "plannedTripList")
                            .onPreferenceChange(TripTimelineItemFramePreferenceKey.self) { frames in
                                let visibleIDs = significantVisiblePlanItemIDs(
                                    in: frames,
                                    viewportHeight: viewport.size.height
                                )
                                latestVisiblePlanItemIDs = visibleIDs
                                if visibleIDs != visiblePlanItemIDs {
                                    visiblePlanItemIDs = visibleIDs
                                }
                            }
                            // Keep timeline rows below the native title band,
                            // matching the footprint timeline sheet.
                            .clipped()
                        }
                        .task(id: nextDestinationID) {
                            guard trip.state == .active, let nextDestinationID else { return }
                            await Task.yield()
                            withAnimation(.snappy) {
                                proxy.scrollTo(nextDestinationID, anchor: .center)
                            }
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if showsPlannedLifecycleActions && !isPlanSheetCollapsed {
                    plannedLifecycleActionBar
                        .padding(.horizontal, 16)
                        .padding(.bottom, 2)
                        .offset(y: 6)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        editorMode = .itinerary
                    } label: {
                        Image(systemName: tripItinerarySymbolName)
                    }
                    .accessibilityLabel("编辑行程安排")

                    Button {
                        editorMode = .basic
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("编辑基本信息")
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(trip.title).font(.headline).lineLimit(1)
                        Text(plannedSheetSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: prepareTripShare) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("分享行程")
                }
            }
        }
        .toolbar(removing: .sidebarToggle)
        .onAppear {
            DispatchQueue.main.async {
                presentRequestedArrivalConfirmationIfNeeded()
            }
        }
        .sheet(item: $editorMode) { mode in
            IsolatedTripEditorHost(container: context.container, tripID: trip.id, mode: mode)
                .presentationDetents(
                    mode == .itinerary
                        ? [.large]
                        : [.fraction(0.72)]
                )
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $sharePayload) { _ in
            DFKShareCardSheet(payload: $sharePayload)
        }
        .popover(item: $activityPickerPresentation) { value in
            StableActivityPickerPopover(
                selectedValue: value.selectedValue,
                suggestedItems: value.suggestedItems,
                allItems: value.allItems,
                onSelect: updatePlannedTripActivityType
            )
        }
        .sheet(item: $routeSelection) { selection in
            TripPlanRouteSheet(
                selection: selection,
                onTransportTypeChange: { rawValue in
                    guard let destination = allItems.first(where: { $0.id == selection.id }) else { return }
                    setPlannedTransportType(rawValue.flatMap(TransportType.init(rawValue:)), for: destination)
                },
                onRouteOptionChange: { routePreferenceVersion += 1 },
                onTransportNotesChange: { notes in
                    guard let destination = allItems.first(where: { $0.id == selection.id }) else { return }
                    destination.transportNotes = notes
                    trip.updatedAt = Date()
                    try? context.save()
                }
            )
        }
        .sheet(item: $placeSelection) { selection in
            TripPlaceDetailSheet(selection: selection) { notes in
                setPlannedNotes(notes, forItemID: selection.id)
            }
        }
        .sheet(isPresented: $showingStartDatePicker) {
            startDateSheet
        }
        .confirmationDialog("结束行程？", isPresented: $showingEndConfirmation, titleVisibility: .visible) {
            Button("结束行程", role: .destructive) { endTrip() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("结束后会移到历史行程，计划内容和已有足迹都会保留。")
        }
        .sheet(isPresented: $showingCancelActiveConfirmation) {
            postponeSheet
        }
        .confirmationDialog(
            "确认已到达？",
            isPresented: Binding(
                get: { requestedArrivalConfirmationItem != nil },
                set: { isPresented in
                    if !isPresented { clearRequestedArrivalConfirmation() }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("确认已到达") {
                if let item = requestedArrivalConfirmationItem {
                    setPlanCompletion(item, completed: true)
                }
                clearRequestedArrivalConfirmation()
            }
            Button("取消", role: .cancel) {
                clearRequestedArrivalConfirmation()
            }
        } message: {
            if let item = requestedArrivalConfirmationItem {
                Text("确认已经到达“\(plannedItemTitle(item))”？")
            }
        }
        .alert(
            "已有进行中的行程",
            isPresented: Binding(
                get: { activeTripConflict != nil },
                set: { if !$0 { activeTripConflict = nil } }
            ),
            presenting: activeTripConflict
        ) { _ in
            Button("知道了", role: .cancel) { activeTripConflict = nil }
        } message: { active in
            Text("请先结束“\(active.title)”，再开始这段行程。")
        }
    }

    private var plannedTripActivityStyle: TripActivityStyle? {
        guard let value = trip.activityTypeValue else { return nil }
        return activityStyles.first { $0.id == value || $0.name == value }
    }

    private func showPlannedTripActivityTypePicker() {
        let items = activityStyles.compactMap { style -> StableActivityPickerItem? in
            guard let id = UUID(uuidString: style.id) else { return nil }
            return StableActivityPickerItem(id: id, name: style.name, icon: style.icon)
        }
        activityPickerPresentation = ActivityPickerPresentation(selectedValue: trip.activityTypeValue, suggestedItems: [], allItems: items)
    }

    private func updatePlannedTripActivityType(_ id: UUID?) {
        trip.activityTypeValue = id?.uuidString
        trip.updatedAt = Date()
        try? context.save()
    }

    private func prepareTripShare() {
        // Each leg as the plan shows it: its origin and any loaded route.
        let legInputs = Dictionary(orderedPlanItems.map { item -> (UUID, TripPlanShareLegInput) in
            let origin = planModel.originByItemID[item.id]
            let route = plannedRoutes[item.id]
            return (item.id, TripPlanShareLegInput(
                originName: origin?.name,
                originLatitude: origin?.coordinate.latitude,
                originLongitude: origin?.coordinate.longitude,
                routeDistance: route?.distance,
                routeDuration: route?.expectedTravelTime
            ))
        }, uniquingKeysWith: { first, _ in first })
        presentTripShare(
            trip: trip,
            days: days,
            cities: days.flatMap { cities(for: $0) },
            items: orderedPlanItems,
            homeCity: homeCities.first,
            activityStyles: activityStyles,
            container: context.container,
            payload: $sharePayload,
            planLegInputs: legInputs
        )
    }

    @ViewBuilder
    private func plannedDaySection(_ day: TripDay, index: Int) -> some View {
        let dayItems = items(for: day)
        Section {
            if dayItems.isEmpty {
                Text("还没有安排")
                    .foregroundStyle(.secondary)
                    .listRowInsets(EdgeInsets(top: 14, leading: 24, bottom: 14, trailing: 24))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(Array(dayItems.enumerated()), id: \.element.id) { offset, item in
                    let origin = plannedRouteOrigin(before: item)
                    if let origin {
                        plannedTransportRow(to: item, from: origin, connectsAbove: offset > 0)
                            .padding(.leading, planMarkerCenterX - Self.planTransportMarkerWidth / 2)
                            .padding(.trailing, 12)
                    }
                    plannedItemRow(
                        item,
                        day: day,
                        connectsAbove: origin != nil || offset > 0,
                        connectsBelow: offset < dayItems.count - 1
                    )
                        .id(item.id)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: TripTimelineItemFramePreferenceKey.self,
                                    value: [item.id: geometry.frame(in: .named("plannedTripList"))]
                                )
                            }
                        }
                }
            }

        } header: {
            TripDayTitleBadge(
                dayNumber: index + 1,
                dateText: trip.datesUserEdited
                    ? day.day.formatted(.dateTime.month().day().weekday(.abbreviated))
                    : nil
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .textCase(nil)
            .padding(.horizontal, 4)
        }
    }

    /// Space between rows of the expanded plan list; timeline lines bridge it.
    private static let planRowSpacing: CGFloat = 18
    private static let planRowHorizontalPadding: CGFloat = 16
    private static let planTransportMarkerWidth: CGFloat = 30

    /// Width of a stop's leading marker: the arrival toggle of an active trip,
    /// otherwise the sequence circle.
    private var planMarkerWidth: CGFloat { trip.state == .active ? 44 : Self.planSequenceCircleSize }
    private static let planSequenceCircleSize: CGFloat = 30

    /// Horizontal center of the timeline line, shared by stop and transport rows.
    private var planMarkerCenterX: CGFloat { Self.planRowHorizontalPadding + planMarkerWidth / 2 }

    /// Line segments from the stop's marker, wherever it sits in the row, out
    /// through the row spacing to the transport rows above and below.
    private func planStopConnector(markerBounds: Anchor<CGRect>?, above: Bool, below: Bool) -> some View {
        GeometryReader { proxy in
            if let markerBounds {
                let marker = proxy[markerBounds]
                Path { path in
                    if above {
                        path.move(to: CGPoint(x: marker.midX, y: -Self.planRowSpacing))
                        path.addLine(to: CGPoint(x: marker.midX, y: marker.minY))
                    }
                    if below {
                        path.move(to: CGPoint(x: marker.midX, y: marker.maxY))
                        path.addLine(to: CGPoint(x: marker.midX, y: proxy.size.height + Self.planRowSpacing))
                    }
                }
                .stroke(ContinuousTimelineLayout.lineColor, lineWidth: 2)
            }
        }
        .accessibilityHidden(true)
    }

    private func plannedItemRow(_ item: TripItem, day: TripDay, connectsAbove: Bool, connectsBelow: Bool) -> some View {
        let isCompleted = item.planStatusRaw == "completed"
        let isNext = item.id == nextDestinationID
        let tint = isNext ? Color.blue : Color.dfkAccent
        // The marker lines up with the place name, not the middle of the row.
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            if trip.state == .active {
                Button {
                    pendingPlanStatusItem = item
                } label: {
                    Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(isCompleted ? Color.green : (isNext ? Color.blue : Color.secondary))
                        .anchorPreference(key: TripPlanMarkerBoundsKey.self, value: .bounds) { $0 }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Center the toggle on the name's capital letters.
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    dimensions[VerticalAlignment.center] + UIFont.preferredFont(forTextStyle: .body).capHeight / 2
                }
                .accessibilityLabel(isCompleted ? "标记为未到达" : "标记为已到达")
            } else {
                // Aligned by the number's baseline; the number keeps its size.
                Text("\(planSequenceNumber(for: item))")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(isNext ? Color.white : tint)
                    .frame(width: Self.planSequenceCircleSize, height: Self.planSequenceCircleSize)
                    .background(Circle().fill(tint.opacity(isNext ? 1 : 0.14)))
                    .anchorPreference(key: TripPlanMarkerBoundsKey.self, value: .bounds) { $0 }
            }

            Button {
                placeSelection = TripPlaceDetailSelection(item: item)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(plannedItemTitle(item))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(isCompleted ? .secondary : .primary)
                            .strikethrough(isCompleted)
                        if let location = plannedItemAddress(item) {
                            Text(location)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let time = item.startTime,
                           time != Calendar.current.startOfDay(for: day.day) {
                            Text("到达 \(time.formatted(.dateTime.hour().minute()))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(item.notes)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Self.planRowHorizontalPadding)
        .padding(.vertical, 14)
        .backgroundPreferenceValue(TripPlanMarkerBoundsKey.self) { markerBounds in
            planStopConnector(markerBounds: markerBounds, above: connectsAbove, below: connectsBelow)
        }
        .background {
            // Rows sit directly on the sheet; only the next destination of an
            // active trip is highlighted.
            if isNext {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.blue.opacity(0.12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.blue.opacity(0.7), lineWidth: 1.25)
                    }
            }
        }
        .confirmationDialog(
            isCompleted ? "取消已到达状态？" : "确认已到达？",
            isPresented: Binding(
                get: { pendingPlanStatusItem?.id == item.id },
                set: { isPresented in
                    if !isPresented, pendingPlanStatusItem?.id == item.id {
                        pendingPlanStatusItem = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button(isCompleted ? "取消已到达" : "确认已到达") {
                setPlanCompletion(item, completed: !isCompleted)
                pendingPlanStatusItem = nil
            }
            Button("取消", role: .cancel) {
                pendingPlanStatusItem = nil
            }
        } message: {
            Text(isCompleted
                 ? "将把“\(plannedItemTitle(item))”恢复为未到达。"
                 : "确认已经到达“\(plannedItemTitle(item))”？")
        }
    }

    private func setPlanCompletion(_ item: TripItem, completed: Bool) {
        item.planStatusRaw = completed ? "completed" : "planned"
        trip.updatedAt = Date()
        try? context.save()
        TripScanManager.shared.refreshActiveTripProgress()
    }

    private func presentRequestedArrivalConfirmationIfNeeded() {
        // Wait for the first plan model so the trip's days are known.
        guard isPlanModelLoaded, let stopID = scanManager.requestedTripArrivalStopID else { return }
        let tripDayIDs = Set(planModel.dayIDs)
        guard let item = allItems.first(where: {
            $0.id == stopID && tripDayIDs.contains($0.tripDayID) && $0.planStatusRaw != "completed"
        }) else {
            scanManager.consumeRequestedTripArrivalStopID()
            return
        }
        requestedArrivalConfirmationItem = item
    }

    private func clearRequestedArrivalConfirmation() {
        requestedArrivalConfirmationItem = nil
        scanManager.consumeRequestedTripArrivalStopID()
    }

    private func plannedTransportRow(to destination: TripItem, from origin: TripPlanOrigin, connectsAbove: Bool) -> some View {
        let hasTransport = destination.transportTypeRaw?.isEmpty == false
        let icon = TransportType(rawValue: destination.transportTypeRaw ?? "")?.icon ?? "arrow.triangle.swap"
        return Button {
            routeSelection = makeRouteSelection(for: destination)
        } label: {
            // The marker lines up with the leg's first line, like the stop
            // markers with the place names.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TimelineTransportMarker(icon: hasTransport ? icon : "plus")
                    .frame(width: Self.planTransportMarkerWidth, height: 26)
                    .padding(.top, 8)
                    // The column fills the row so the line spans it whole; the
                    // stop rows around it continue it through the row spacing.
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background {
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(ContinuousTimelineLayout.lineColor)
                                .frame(width: 2, height: 8)
                                .opacity(connectsAbove ? 1 : 0)
                            Color.clear.frame(width: 2, height: 26)
                            Rectangle()
                                .fill(ContinuousTimelineLayout.lineColor)
                                .frame(width: 2)
                        }
                    }
                    .alignmentGuide(.firstTextBaseline) { _ in
                        8 + 13 + UIFont.preferredFont(forTextStyle: .subheadline).capHeight / 2
                    }
                tripTransportRowLabel(
                    summary: hasTransport ? plannedRouteSummary(to: destination, from: origin) : nil,
                    placeholder: "选择交通方式",
                    notes: destination.transportNotes
                )
                .padding(.vertical, 8)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: 42)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func plannedRouteSummary(to destination: TripItem, from origin: TripPlanOrigin) -> String {
        guard let route = plannedRoutes[destination.id] else {
            return tripPlanTransportSummary(destination: destination, origin: origin)
        }
        let type = TransportType(rawValue: destination.transportTypeRaw ?? "")?.localizedName ?? "交通"
        let distance = route.distance < 1_000
            ? "\(max(1, Int(route.distance.rounded())))米"
            : String(format: "%.1f公里", route.distance / 1_000)
        let minutes = max(1, Int((route.expectedTravelTime / 60).rounded()))
        return "\(type) · \(distance) · 约\(minutes)分钟"
    }

    private func setPlannedNotes(_ notes: String, forItemID itemID: UUID) {
        guard let item = allItems.first(where: { $0.id == itemID }), item.notes != notes else { return }
        item.notes = notes
        trip.updatedAt = Date()
        try? context.save()
        // The trip's Live Activity shows the next stop's notes.
        scanManager.refreshActiveTripProgress()
    }

    private func setPlannedTransportType(_ type: TransportType?, for destination: TripItem) {
        destination.transportTypeRaw = type?.rawValue
        trip.updatedAt = Date()
        plannedRoutes[destination.id] = nil
        try? context.save()
        scanManager.refreshActiveTripProgress()
    }

    private func cities(for day: TripDay) -> [TripDayCity] {
        (planModel.cityIDsByDay[day.id] ?? []).compactMap { livePlanObject(planCityObjects[$0]) }
    }

    private var compactPlanTimeline: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        // Nothing arranged yet: the trip's cities are its destinations.
                        if orderedPlanItems.isEmpty {
                            ForEach(Array(cityNames.enumerated()), id: \.offset) { index, name in
                                compactDestinationCityCard(name, index: index)
                            }
                        }
                        ForEach(Array(orderedPlanItems.enumerated()), id: \.element.id) { index, item in
                            if let origin = plannedRouteOrigin(before: item) {
                                Button {
                                    routeSelection = makeRouteSelection(for: item)
                                } label: {
                                    TimelineTransportMarker(
                                        icon: item.transportTypeRaw.flatMap(TransportType.init(rawValue:))?.icon ?? "plus"
                                    )
                                        .frame(width: 34, height: 54)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(tripPlanTransportSummary(destination: item, origin: origin))
                            }
                            compactPlannedItemCard(item, index: index)
                                .id(item.id)
                                .background {
                                    GeometryReader { geometry in
                                        Color.clear.preference(
                                            key: TripPlanCompactItemFramePreferenceKey.self,
                                            value: [item.id: geometry.frame(in: .named("compactPlanTimeline"))]
                                        )
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            followsVisiblePlanTimelineContent = true
                        }
                )
                .coordinateSpace(name: "compactPlanTimeline")
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .onAppear { compactPlanViewportWidth = geometry.size.width }
                            .onChange(of: geometry.size.width) { _, width in
                                compactPlanViewportWidth = width
                            }
                    }
                }
                .onPreferenceChange(TripPlanCompactItemFramePreferenceKey.self) { frames in
                    let visibleIDs = significantVisibleCompactPlanItemIDs(
                        in: frames,
                        viewportWidth: compactPlanViewportWidth
                    )
                    if visibleIDs != visibleCompactPlanItemIDs {
                        visibleCompactPlanItemIDs = visibleIDs
                    }
                }
            }
            .task(id: nextDestinationID) {
                guard trip.state == .active, let nextDestinationID else { return }
                await Task.yield()
                withAnimation(.snappy) {
                    proxy.scrollTo(nextDestinationID, anchor: .center)
                }
            }
        }
    }

    /// A city of a plan with no arrangements, in the same card as a stop.
    /// Tapping opens the full plan, where arrangements are added.
    private func compactDestinationCityCard(_ name: String, index: Int) -> some View {
        Button {
            withAnimation(.snappy) { planDetent = .medium }
        } label: {
            HStack(spacing: 8) {
                TripPlanSequenceMarker(
                    number: index + 1,
                    size: ContinuousTimelineLayout.markerSize,
                    isEmphasized: true,
                    tint: .dfkAccent
                )
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .frame(width: 220, height: 62, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.regularMaterial)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func compactPlannedItemCard(_ item: TripItem, index: Int) -> some View {
        let isCompleted = item.planStatusRaw == "completed"
        let isNext = item.id == nextDestinationID
        return HStack(spacing: 8) {
            if trip.state == .active {
                Button {
                    pendingPlanStatusItem = item
                } label: {
                    Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(isCompleted ? Color.green : (isNext ? Color.blue : Color.secondary))
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCompleted ? "标记为未到达" : "标记为已到达")
            } else {
                TripPlanSequenceMarker(
                    number: index + 1,
                    size: ContinuousTimelineLayout.markerSize,
                    isEmphasized: true,
                    tint: isNext ? .blue : .dfkAccent
                )
            }

            Button {
                placeSelection = TripPlaceDetailSelection(item: item)
            } label: {
                Text(plannedItemTitle(item))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isCompleted ? .secondary : .primary)
                    .strikethrough(isCompleted)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(width: 220, height: 62, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    if isNext {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.blue.opacity(0.12))
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.blue.opacity(0.7), lineWidth: 1.25)
                            }
                    }
                }
                .shadow(color: .black.opacity(isNext ? 0.12 : 0), radius: 8, y: 3)
        }
        .confirmationDialog(
            isCompleted ? "取消已到达状态？" : "确认已到达？",
            isPresented: Binding(
                get: { pendingPlanStatusItem?.id == item.id },
                set: { isPresented in
                    if !isPresented, pendingPlanStatusItem?.id == item.id {
                        pendingPlanStatusItem = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button(isCompleted ? "取消已到达" : "确认已到达") {
                setPlanCompletion(item, completed: !isCompleted)
                pendingPlanStatusItem = nil
            }
            Button("取消", role: .cancel) {
                pendingPlanStatusItem = nil
            }
        }
    }

    private func migrateLegacyPlannedTransports() {
        let ordered = orderedPlanItems
        let legacy = ordered.filter { $0.kindRaw == TripItemKind.transport.rawValue }
        for transport in legacy {
            if let index = ordered.firstIndex(where: { $0.id == transport.id }),
               let destination = ordered.dropFirst(index + 1).first(where: { $0.kindRaw == TripItemKind.stop.rawValue }) {
                destination.transportTypeRaw = transport.transportTypeRaw
                destination.lineName = transport.lineName
            }
            context.delete(transport)
        }
        guard !legacy.isEmpty else { return }
        for day in days {
            items(for: day).enumerated().forEach { $0.element.orderIndex = $0.offset }
        }
        try? context.save()
    }

    private func items(for day: TripDay) -> [TripItem] {
        (planModel.stopIDsByDay[day.id] ?? []).compactMap { livePlanObject(planItemObjects[$0]) }
    }

    private var orderedPlanItems: [TripItem] {
        planModel.orderedItemIDs.compactMap { livePlanObject(planItemObjects[$0]) }
    }

    private var plannedMapStops: [TripItem] {
        planModel.mapStopIDs.compactMap { livePlanObject(planItemObjects[$0]) }
    }

    private func plannedRoutePair(endingAt destination: TripItem) -> (CLLocationCoordinate2D, CLLocationCoordinate2D)? {
        guard let origin = plannedRouteOrigin(before: destination),
              let destinationLatitude = destination.latitude,
              let destinationLongitude = destination.longitude else { return nil }
        return (
            origin.coordinate,
            CLLocationCoordinate2D(latitude: destinationLatitude, longitude: destinationLongitude)
        )
    }

    private var plannedMapCoordinateKey: Int { planModel.coordinateKey }

    private var plannedRouteKey: String {
        "\(planModel.routeKey)|\(routePreferenceVersion)"
    }

    private var plannedMapCoordinates: [CLLocationCoordinate2D] { planModel.mapCoordinates }

    private var plannedCameraRoutes: [TripPlannedRoute] {
        guard let firstStopID = planModel.mapStopIDs.first else { return [] }
        return plannedRoutes.compactMap { stopID, route in
            stopID == firstStopID ? nil : route
        }
    }

    private func fitPlannedMap(to itemIDs: Set<UUID> = []) {
        guard usesSidebarLayout || isPlanSheetCollapsed || isPlanSheetMedium else { return }
        let stopCoordinates: [CLLocationCoordinate2D]
        let routes: [TripPlannedRoute]
        if itemIDs.isEmpty {
            stopCoordinates = plannedMapCoordinates
            routes = plannedCameraRoutes
        } else {
            stopCoordinates = planModel.orderedItemIDs.filter { itemIDs.contains($0) }.compactMap { id in
                planModel.coordinateByItemID[id]
            }
            let firstStopID = planModel.mapStopIDs.first
            routes = itemIDs.compactMap { stopID in
                stopID == firstStopID ? nil : plannedRoutes[stopID]
            }
        }
        guard mapViewportSize.width > 1, mapViewportSize.height > 1 else { return }
        let viewport = mapViewportSize

        let visibleRect: CGRect
        if usesSidebarLayout {
            visibleRect = CGRect(
                x: viewport.width * 0.08,
                y: viewport.height * 0.10,
                width: viewport.width * 0.84,
                height: viewport.height * 0.80
            )
        } else {
            let visibleHeight = isPlanSheetCollapsed
                ? max(1, viewport.height - plannedTimelineDetentHeight)
                : max(1, viewport.height * 0.5)
            let topChromeHeight = currentTopSafeAreaInset + 60
            let unobscuredTop = min(topChromeHeight, visibleHeight * 0.15)
            let unobscuredHeight = max(1, visibleHeight - unobscuredTop)
            visibleRect = CGRect(
                x: viewport.width * 0.08,
                y: unobscuredTop,
                width: viewport.width * 0.84,
                height: unobscuredHeight * 0.72
            )
        }
        let layoutSuffix = (usesSidebarLayout ? "#sidebar" : isPlanSheetCollapsed ? "#collapsed" : "#medium")
            + String(format: "#%.0fx%.0f", viewport.width, viewport.height)
        planFitGeneration &+= 1
        let generation = planFitGeneration
        Task { @MainActor in
            // Route flattening, framing and the coordinate key run off the main thread.
            let framing = await Task.detached(priority: .userInitiated) {
                tripCameraFraming(
                    coordinates: stopCoordinates + routes.flatMap(\.coordinates),
                    viewport: viewport,
                    visibleRect: visibleRect,
                    keySuffix: layoutSuffix
                )
            }.value
            guard generation == planFitGeneration, let framing else { return }
            guard framing.key != renderedPlanCameraCoordinateKey else { return }
            renderedPlanCameraCoordinateKey = framing.key
            withAnimation(.easeInOut(duration: 0.6)) {
                mapPosition = .rect(framing.rect)
            }
        }
    }

    private func significantVisiblePlanItemIDs(
        in frames: [UUID: CGRect],
        viewportHeight: CGFloat
    ) -> Set<UUID> {
        guard viewportHeight > 0 else { return [] }
        let bandTop: CGFloat = 8
        let bandBottom = max(bandTop, viewportHeight - 8)
        return Set(frames.compactMap { id, frame in
            let visibleHeight = max(0, min(frame.maxY, bandBottom) - max(frame.minY, bandTop))
            let minimumVisibleHeight = min(44, max(16, frame.height * 0.3))
            return visibleHeight >= minimumVisibleHeight ? id : nil
        })
    }

    private func significantVisibleCompactPlanItemIDs(
        in frames: [UUID: CGRect],
        viewportWidth: CGFloat
    ) -> Set<UUID> {
        guard viewportWidth > 0 else { return [] }
        let bandLeft: CGFloat = 8
        let bandRight = max(bandLeft, viewportWidth - 8)
        return Set(frames.compactMap { id, frame in
            let visibleWidth = max(0, min(frame.maxX, bandRight) - max(frame.minX, bandLeft))
            let minimumVisibleWidth = min(60, max(24, frame.width * 0.3))
            return visibleWidth >= minimumVisibleWidth ? id : nil
        })
    }

    @MainActor
    private func loadPlannedRoutes() async {
        var loaded: [UUID: TripPlannedRoute] = [:]
        for destination in plannedMapStops {
            guard !Task.isCancelled,
                  destination.transportTypeRaw?.isEmpty == false,
                  let pair = plannedRoutePair(endingAt: destination) else { continue }
            if let route = await requestPlannedRoute(
                from: pair.0,
                to: pair.1,
                transportTypeRaw: destination.transportTypeRaw,
                stopID: destination.id
            ) {
                loaded[destination.id] = route
            }
        }
        guard !Task.isCancelled else { return }
        plannedRoutes = loaded
        if followsVisiblePlanTimelineContent, isPlanSheetCollapsed, !visibleCompactPlanItemIDs.isEmpty {
            fitPlannedMap(to: visibleCompactPlanItemIDs)
        } else if followsVisiblePlanTimelineContent, isPlanSheetMedium, !visiblePlanItemIDs.isEmpty {
            fitPlannedMap(to: visiblePlanItemIDs)
        } else {
            fitPlannedMap()
        }
    }

    private func requestPlannedRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        transportTypeRaw: String?,
        stopID: UUID
    ) async -> TripPlannedRoute? {
        let routes = await TencentTripDirections.routes(
            from: origin,
            to: destination,
            transportTypeRaw: transportTypeRaw
        )
        guard !routes.isEmpty else { return nil }
        let selectedIndex = TripRouteOptionSelectionStore.selectedIndex(
            for: stopID,
            optionCount: routes.count
        )
        return routes[selectedIndex]
    }

    private var nextDestinationID: UUID? {
        guard trip.state == .active else { return nil }
        return planModel.nextStopID
    }

    private func makeRouteSelection(for item: TripItem) -> TripPlanRouteSelection {
        return TripPlanRouteSelection(
            item: item,
            origin: plannedRouteOrigin(before: item),
            destination: item,
            transportTypeRaw: plannedRouteOrigin(before: item) == nil ? nil : item.transportTypeRaw,
            route: plannedRoutes[item.id]
        )
    }

    private func plannedRouteOrigin(before item: TripItem) -> TripPlanOrigin? {
        planModel.originByItemID[item.id]
    }

    private func plannedItemTitle(_ item: TripItem) -> String {
        return item.placeName ?? item.address ?? item.cityName ?? "地点"
    }

    private func plannedItemAddress(_ item: TripItem) -> String? {
        let title = plannedItemTitle(item)
        if let address = item.address?.nilIfEmpty, address != title {
            return compactTripAddress(
                address,
                countryName: item.countryName,
                cityName: item.cityName
            )
        }
        if let city = item.cityName?.nilIfEmpty, city != title { return city }
        return nil
    }

    private func planSequenceNumber(for item: TripItem) -> Int {
        planModel.sequenceNumberByItemID[item.id] ?? 1
    }

    private var countdownText: String {
        if trip.state == .active { return "进行中" }
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let start = calendar.startOfDay(for: trip.plannedStartDay)
        let days = calendar.dateComponents([.day], from: today, to: start).day ?? 0
        if days > 0 { return "还有\(days)天" }
        if days == 0 { return "今天出发" }
        return "尚未开始"
    }

    private func prepareToStart() {
        if let active = allTrips.first(where: { $0.state == .active && $0.id != trip.id }) {
            activeTripConflict = active
            return
        }
        showingStartOptions = true
    }

    /// Starts today, or schedules the plan on a later day; a scheduled plan
    /// starts by itself on that day like any dated plan.
    private func startOnChosenDay() {
        showingStartDatePicker = false
        if Calendar.autoupdatingCurrent.isDateInToday(chosenStartDay) {
            startTrip(shiftingToToday: true)
            return
        }
        shiftPlanDates(to: chosenStartDay)
        trip.updatedAt = Date()
        try? context.save()
    }

    /// Moves the whole plan so it starts on `newStart`, keeping every day's
    /// cities and items in place relative to the start.
    private func shiftPlanDates(to newStart: Date) {
        let calendar = Calendar.autoupdatingCurrent
        let target = calendar.startOfDay(for: newStart)
        let originalStart = calendar.startOfDay(for: trip.plannedStartDay)
        let offset = calendar.dateComponents([.day], from: originalStart, to: target).day ?? 0
        trip.plannedStartDay = calendar.date(byAdding: .day, value: offset, to: trip.plannedStartDay) ?? target
        trip.plannedEndDay = calendar.date(byAdding: .day, value: offset, to: trip.plannedEndDay) ?? target
        for day in days {
            day.day = calendar.date(byAdding: .day, value: offset, to: day.day) ?? day.day
            for item in items(for: day) {
                item.startTime = item.startTime.flatMap { calendar.date(byAdding: .day, value: offset, to: $0) }
                item.endTime = item.endTime.flatMap { calendar.date(byAdding: .day, value: offset, to: $0) }
            }
        }
        trip.datesUserEdited = true
    }

    private func startTrip(shiftingToToday: Bool) {
        if shiftingToToday {
            shiftPlanDates(to: Date())
        }
        trip.state = .active
        trip.actualStartedAt = Date()
        trip.actualEndedAt = nil
        trip.endReasonRaw = nil
        trip.updatedAt = Date()
        try? context.save()
        TripScanManager.shared.refreshActiveTripProgress()
    }

    private func endTrip() {
        trip.state = .historical
        trip.kind = .historical
        trip.actualEndedAt = Date()
        trip.endReasonRaw = TripEndReason.manual.rawValue
        trip.updatedAt = Date()
        try? context.save()
        TripScanManager.shared.endTripProgressActivity(for: trip.id)
    }

    private var startDateSheet: some View {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let startsToday = calendar.isDateInToday(chosenStartDay)
        return NavigationStack {
            Form {
                Section {
                    DatePicker("出发日期", selection: $chosenStartDay, in: today..., displayedComponents: .date)
                        .datePickerStyle(.graphical)
                } footer: {
                    Text("整个行程会从这天开始排，每天的安排保持不变。")
                }
                Section {
                    Button(startsToday ? "今天出发" : "\(chosenStartDay.formatted(.dateTime.month().day()))出发") {
                        startOnChosenDay()
                    }
                } footer: {
                    if !startsToday {
                        Text("到出发当天会自动开始行程。")
                    }
                }
            }
            .navigationTitle("选择出发日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingStartDatePicker = false } label: {
                        Image(systemName: "xmark").dfkToolbarDismissIcon()
                    }
                }
            }
        }
    }

    private var postponeSheet: some View {
        let tomorrow = Calendar.autoupdatingCurrent.date(
            byAdding: .day, value: 1, to: Calendar.autoupdatingCurrent.startOfDay(for: Date())
        ) ?? Date()
        return NavigationStack {
            Form {
                Section {
                    DatePicker("推迟至", selection: $postponedStartDay, in: tomorrow..., displayedComponents: .date)
                        .datePickerStyle(.graphical)
                } footer: {
                    Text("整个行程会平移到新的开始日期，每天的安排保持不变。")
                }
                Section {
                    Button("推迟至\(postponedStartDay.formatted(.dateTime.month().day()))") {
                        postponeActiveTrip(to: postponedStartDay)
                    }
                    Button("暂不设置日期") {
                        postponeActiveTrip(to: nil)
                    }
                } footer: {
                    Text("暂不设置日期时，行程安排保留，之后可以重新安排日期或直接开始。")
                }
            }
            .navigationTitle("推迟行程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingCancelActiveConfirmation = false } label: {
                        Image(systemName: "xmark").dfkToolbarDismissIcon()
                    }
                }
            }
        }
    }

    /// Back to a plan: moved to `newStart`, or undated when `nil` (the same
    /// state as a plan created without "设置日期").
    private func postponeActiveTrip(to newStart: Date?) {
        if let newStart {
            shiftPlanDates(to: newStart)
        } else {
            trip.datesUserEdited = false
        }
        showingCancelActiveConfirmation = false
        cancelActiveTrip()
    }

    private func cancelActiveTrip() {
        trip.state = .planned
        trip.kind = .planned
        trip.actualStartedAt = nil
        trip.actualEndedAt = Date()
        trip.endReasonRaw = TripEndReason.corrected.rawValue
        trip.updatedAt = Date()
        try? context.save()
        TripScanManager.shared.endTripProgressActivity(for: trip.id)
    }
}

private struct TripPlanCompactItemFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct TripDayTitleBadge: View {
    let dayNumber: Int
    var dateText: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text("第\(dayNumber)天")
                .font(.headline)
            if let dateText, !dateText.isEmpty {
                Text(dateText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .dfkDetailMaterial(in: Capsule())
            .padding(.vertical, 2)
    }
}

/// Bounds of a planned stop's marker, so the timeline line can end exactly
/// at the marker wherever it sits in the row.
private struct TripPlanMarkerBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct TripPlanSequenceMarker: View {
    let number: Int
    var size: CGFloat = ContinuousTimelineLayout.markerSize
    var isEmphasized = false
    var tint: Color = .dfkAccent

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(0.15), radius: 2, x: 0, y: 2)
            Circle()
                .fill(isEmphasized ? tint : tint.opacity(0.14))
                .padding(2.5)
            Text("\(number)")
                .font(.system(size: max(10, size * 0.42), weight: .bold, design: .rounded))
                .foregroundStyle(isEmphasized ? Color.white : tint)
                .minimumScaleFactor(0.65)
                .lineLimit(1)
                .padding(4)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("第\(number)站")
    }
}

private struct TripPlanOrigin {
    let name: String
    let coordinate: CLLocationCoordinate2D
}

struct TripPlannedRoute {
    let polyline: MKPolyline
    let distance: CLLocationDistance
    let expectedTravelTime: TimeInterval
    let instructions: [TripRouteInstruction]

    var coordinates: [CLLocationCoordinate2D] {
        var result = Array(
            repeating: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            count: polyline.pointCount
        )
        polyline.getCoordinates(&result, range: NSRange(location: 0, length: polyline.pointCount))
        return result
    }

    init(
        coordinates: [CLLocationCoordinate2D],
        distance: CLLocationDistance,
        expectedTravelTime: TimeInterval,
        instructions: [TripRouteInstruction]
    ) {
        polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
        self.distance = distance
        self.expectedTravelTime = expectedTravelTime
        self.instructions = instructions
    }
}

struct TripRouteCoordinate: Codable, Hashable {
    let latitude: Double
    let longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        latitude = coordinate.latitude
        longitude = coordinate.longitude
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct TripRouteInstruction: Codable {
    let title: String
    let detail: String?
    let systemImage: String
    let startName: String?
    let endName: String?
    let latitude: Double?
    let longitude: Double?
    let segmentCoordinates: [TripRouteCoordinate]?

    init(
        title: String,
        detail: String?,
        systemImage: String,
        startName: String? = nil,
        endName: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        segmentCoordinates: [TripRouteCoordinate]? = nil
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.startName = startName
        self.endName = endName
        self.latitude = latitude
        self.longitude = longitude
        self.segmentCoordinates = segmentCoordinates
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

private struct CachedTripRoute: Codable {
    struct Coordinate: Codable {
        let latitude: Double
        let longitude: Double
    }

    let coordinates: [Coordinate]
    let distance: Double
    let expectedTravelTime: Double
    let instructions: [TripRouteInstruction]
}

private func tripRouteMetricText(distance: Double?, durationMinutes: Double?) -> String? {
    var parts: [String] = []
    if let distance, distance > 0 {
        parts.append(distance < 1_000
            ? "\(max(1, Int(distance.rounded())))米"
            : String(format: "%.1f公里", distance / 1_000))
    }
    if let durationMinutes, durationMinutes > 0 {
        parts.append("约\(max(1, Int(durationMinutes.rounded())))分钟")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private func tripRouteGuidanceText(_ route: TripPlannedRoute) -> String? {
    guard !route.instructions.isEmpty else { return nil }
    return route.instructions.map { instruction in
        guard instruction.title != "步行", let detail = instruction.detail else {
            return instruction.title
        }
        let stations = detail.split(separator: "·")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasSuffix("上车") || $0.hasSuffix("下车") }
        return stations.isEmpty
            ? instruction.title
            : "\(instruction.title)：\(stations.joined(separator: " → "))"
    }.joined(separator: " → ")
}

private func tripRouteSummaryText(_ route: TripPlannedRoute, transportTypeRaw: String?) -> String {
    let type = TransportType(rawValue: transportTypeRaw ?? "")?.localizedName ?? "交通"
    let distance = route.distance < 1_000
        ? "\(max(1, Int(route.distance.rounded())))米"
        : String(format: "%.1f公里", route.distance / 1_000)
    let minutes = max(1, Int((route.expectedTravelTime / 60).rounded()))
    return "\(type) · \(distance) · 约\(minutes)分钟"
}

/// Resolves a display city's stable administrative identity. Tencent's adcode
/// is authoritative where available; BigDataCloud's GeoNames/Wikidata identity
/// provides the same behavior for cities outside Tencent's administrative set.
actor TripCityIdentityResolver {
    static let shared = TripCityIdentityResolver()

    private var cache: [String: String?] = [:]

    func identifier(
        coordinate: CLLocationCoordinate2D,
        cityName: String,
        countryCode: String
    ) async -> String? {
        let cacheKey = String(format: "%.4f,%.4f", coordinate.latitude, coordinate.longitude)
        if let cached = cache[cacheKey] { return cached }

        let tencent = await tencentIdentifier(at: coordinate)
        let resolved: String?
        if let tencent {
            resolved = tencent
        } else {
            resolved = await globalIdentifier(at: coordinate, cityName: cityName, countryCode: countryCode)
        }
        cache[cacheKey] = resolved
        return resolved
    }

    private func tencentIdentifier(at coordinate: CLLocationCoordinate2D) async -> String? {
        let key = AppConfig.shared.tencentMapKey
        let secret = AppConfig.shared.tencentMapSecret
        guard !key.isEmpty, !secret.isEmpty else { return nil }
        let path = "/geocoder/v1/"
        let parameters = [
            "get_poi": "0",
            "key": key,
            "location": String(format: "%.6f,%.6f", coordinate.latitude, coordinate.longitude),
            "output": "json"
        ]
        let sorted = parameters.sorted { $0.key < $1.key }
        let query = sorted.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let source = "/ws\(path)?\(query)\(secret)"
        let signature = Insecure.MD5.hash(data: Data(source.utf8))
            .map { String(format: "%02x", $0) }.joined()
        var components = URLComponents(string: "https://apis.map.qq.com/ws\(path)")
        components?.queryItems = sorted.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "sig", value: signature)]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (payload["status"] as? NSNumber)?.intValue == 0,
              let result = payload["result"] as? [String: Any],
              let adInfo = result["ad_info"] as? [String: Any] else { return nil }
        let nationCode = stringValue(adInfo["nation_code"])
        let cityCode = stringValue(adInfo["city_code"])
        let adcode = normalizedTencentCityCode(
            adcode: stringValue(adInfo["adcode"]),
            cityCode: cityCode,
            nationCode: nationCode
        )
        guard !adcode.isEmpty else { return nil }
        return "tencent:\(nationCode.lowercased()):\(adcode.lowercased())"
    }

    private func globalIdentifier(
        at coordinate: CLLocationCoordinate2D,
        cityName: String,
        countryCode: String
    ) async -> String? {
        var components = URLComponents(string: "https://api.bigdatacloud.net/data/reverse-geocode-client")
        components?.queryItems = [
            URLQueryItem(name: "latitude", value: String(coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(coordinate.longitude)),
            URLQueryItem(name: "localityLanguage", value: "en")
        ]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let targetNames = [cityName, payload["city"] as? String, payload["locality"] as? String]
            .compactMap { $0 }
            .map { normalizedCityIdentityName($0) }
            .filter { !$0.isEmpty }
        let localityInfo = payload["localityInfo"] as? [String: Any]
        let areas = ((localityInfo?["administrative"] as? [[String: Any]]) ?? [])
            + ((localityInfo?["informative"] as? [[String: Any]]) ?? [])
        let matchingArea = areas.first { area in
            guard let name = area["name"] as? String else { return false }
            let normalized = normalizedCityIdentityName(name)
            return targetNames.contains(normalized)
        }
        guard let area = matchingArea else { return nil }
        if let geonameID = area["geonameId"] as? NSNumber {
            return "geonames:\(geonameID.int64Value)"
        }
        if let geonameID = area["geonameId"] as? String, !geonameID.isEmpty {
            return "geonames:\(geonameID.lowercased())"
        }
        if let wikidataID = area["wikidataId"] as? String, !wikidataID.isEmpty {
            return "wikidata:\(wikidataID.lowercased())"
        }
        if let isoCode = area["isoCode"] as? String, !isoCode.isEmpty {
            return "iso:\(countryCode.lowercased()):\(isoCode.lowercased())"
        }
        return nil
    }

    private func normalizedCityIdentityName(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "市", with: "")
            .replacingOccurrences(of: "特别行政区", with: "")
    }

    private func stringValue(_ value: Any?) -> String {
        switch value {
        case let string as String:
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        case let number as NSNumber:
            return number.stringValue
        default:
            return ""
        }
    }

    private func normalizedTencentCityCode(adcode: String, cityCode: String, nationCode: String) -> String {
        if !cityCode.isEmpty { return cityCode }
        guard nationCode == "156", adcode.count == 6 else { return adcode }
        let municipalityPrefixes = ["11", "12", "31", "50"]
        let prefix = municipalityPrefixes.contains(String(adcode.prefix(2)))
            ? String(adcode.prefix(2)) + "0000"
            : String(adcode.prefix(4)) + "00"
        return prefix
    }
}

enum TencentTripDirections {
    private static let baseURL = "https://apis.map.qq.com/ws"
    @MainActor private static var routeCache: [String: [TripPlannedRoute]] = [:]

    @MainActor
    static func route(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        transportTypeRaw: String?
    ) async -> TripPlannedRoute? {
        await routes(from: origin, to: destination, transportTypeRaw: transportTypeRaw).first
    }

    @MainActor
    static func routes(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        transportTypeRaw: String?,
        prefersStoredRoutes: Bool = false,
        refreshesCachedRoutes: Bool = false
    ) async -> [TripPlannedRoute] {
        let transportType = TransportType(rawValue: transportTypeRaw ?? "")
        let mode: String
        switch transportType {
        case .slow, .running:
            mode = "walking"
        case .bicycle:
            mode = "bicycling"
        case .ebike:
            mode = "ebicycling"
        case .bus, .subway, .train:
            mode = "transit"
        case .car, .motorcycle:
            mode = "driving"
        case .airplane, .ship, .none:
            return []
        }

        let cacheKey = [
            "v6",
            mode,
            transportType?.rawValue ?? "none",
            String(format: "%.6f,%.6f", origin.latitude, origin.longitude),
            String(format: "%.6f,%.6f", destination.latitude, destination.longitude)
        ].joined(separator: "|")
        if !refreshesCachedRoutes, let cached = routeCache[cacheKey] { return cached }
        // Disk cache reads and JSON decoding run off the main thread.
        let storedRoutes = await Task.detached(priority: .utility) {
            Self.storedRoutes(for: cacheKey)
        }.value
        if !refreshesCachedRoutes, prefersStoredRoutes, !storedRoutes.isEmpty { return storedRoutes }

        let key = AppConfig.shared.tencentMapKey
        let secret = AppConfig.shared.tencentMapSecret
        guard !key.isEmpty, !secret.isEmpty else { return storedRoutes }

        // Signing and request assembly share the background preparation path
        // with decoding; the main actor only owns the in-memory route cache.
        let requestURL = await Task.detached(priority: .utility) {
            let path = "/direction/v1/\(mode)/"
            var parameters = [
                "from": String(format: "%.6f,%.6f", origin.latitude, origin.longitude),
                "key": key,
                "output": "json",
                "to": String(format: "%.6f,%.6f", destination.latitude, destination.longitude)
            ]
            if mode == "transit" {
                parameters["policy"] = transportType == .bus
                    ? "LEAST_TIME,NO_SUBWAY"
                    : "LEAST_TIME"
            } else if mode == "driving" {
                parameters["get_mp"] = "1"
            }
            let sortedParameters = parameters.sorted { $0.key < $1.key }
            let signatureQuery = sortedParameters.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
            let signatureSource = "/ws\(path)?\(signatureQuery)\(secret)"
            let signature = Insecure.MD5.hash(data: Data(signatureSource.utf8))
                .map { String(format: "%02x", $0) }
                .joined()

            var components = URLComponents(string: "\(baseURL)\(path)")
            components?.queryItems = sortedParameters.map { URLQueryItem(name: $0.key, value: $0.value) }
                + [URLQueryItem(name: "sig", value: signature)]
            return components?.url
        }.value
        guard let url = requestURL else { return storedRoutes }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return storedRoutes }
            // Response parsing, polyline decoding and the disk cache writes run off the main thread.
            let plannedRoutes = await Task.detached(priority: .utility) {
                Self.plannedRoutes(from: data, mode: mode, cacheKey: cacheKey)
            }.value
            guard let plannedRoutes, !plannedRoutes.isEmpty else { return storedRoutes }
            routeCache[cacheKey] = plannedRoutes
            return plannedRoutes
        } catch {
            print("Tencent route request failed: \(error.localizedDescription), mode=\(mode)")
            return storedRoutes
        }
    }

    /// Parses a direction response and refreshes the persistent cache. Returns
    /// nil when the response carries no usable route.
    private static func plannedRoutes(from data: Data, mode: String, cacheKey: String) -> [TripPlannedRoute]? {
        do {
            guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            guard (payload["status"] as? NSNumber)?.intValue == 0 else {
                let status = (payload["status"] as? NSNumber)?.intValue ?? -1
                let message = payload["message"] as? String ?? "Unknown"
                print("Tencent route request failed: status=\(status), message=\(message), mode=\(mode)")
                return nil
            }
            guard
                  let result = payload["result"] as? [String: Any],
                  let responseRoutes = result["routes"] as? [[String: Any]] else { return nil }

            let plannedRoutes = responseRoutes.compactMap { responseRoute -> TripPlannedRoute? in
                let coordinates = routeCoordinates(from: responseRoute)
                guard coordinates.count >= 2 else { return nil }
                let distance = (responseRoute["distance"] as? NSNumber)?.doubleValue
                    ?? measuredDistance(of: coordinates)
                let durationMinutes = (responseRoute["duration"] as? NSNumber)?.doubleValue ?? 0
                return TripPlannedRoute(
                    coordinates: coordinates,
                    distance: distance,
                    expectedTravelTime: durationMinutes * 60,
                    instructions: routeInstructions(from: responseRoute)
                )
            }
            guard !plannedRoutes.isEmpty else { return nil }
            for (index, route) in plannedRoutes.enumerated() {
                store(route, coordinates: route.coordinates, for: "\(cacheKey)|option:\(index)")
            }
            for index in min(plannedRoutes.count, 5)..<5 {
                try? FileManager.default.removeItem(
                    at: persistentCacheURL(for: "\(cacheKey)|option:\(index)")
                )
            }
            return plannedRoutes
        } catch {
            print("Tencent route request failed: \(error.localizedDescription), mode=\(mode)")
            return nil
        }
    }

    private static func storedRoutes(for cacheKey: String) -> [TripPlannedRoute] {
        let routes = (0..<5).compactMap { storedRoute(for: "\(cacheKey)|option:\($0)") }
        if !routes.isEmpty { return routes }
        return storedRoute(for: cacheKey).map { [$0] } ?? []
    }

    private static func storedRoute(for cacheKey: String) -> TripPlannedRoute? {
        guard let data = try? Data(contentsOf: persistentCacheURL(for: cacheKey)),
              let cached = try? JSONDecoder().decode(CachedTripRoute.self, from: data) else {
            return nil
        }
        let coordinates = cached.coordinates.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        guard coordinates.count >= 2 else { return nil }
        return TripPlannedRoute(
            coordinates: coordinates,
            distance: cached.distance,
            expectedTravelTime: cached.expectedTravelTime,
            instructions: cached.instructions
        )
    }

    private static func store(
        _ route: TripPlannedRoute,
        coordinates: [CLLocationCoordinate2D],
        for cacheKey: String
    ) {
        let cached = CachedTripRoute(
            coordinates: coordinates.map { .init(latitude: $0.latitude, longitude: $0.longitude) },
            distance: route.distance,
            expectedTravelTime: route.expectedTravelTime,
            instructions: route.instructions
        )
        guard let data = try? JSONEncoder().encode(cached) else { return }
        let url = persistentCacheURL(for: cacheKey)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var directory = url.deletingLastPathComponent()
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? directory.setResourceValues(resourceValues)
        try? data.write(to: url, options: .atomic)
    }

    private static func persistentCacheURL(for cacheKey: String) -> URL {
        let digest = Insecure.MD5.hash(data: Data(cacheKey.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TripRoutes", isDirectory: true)
        return directory.appendingPathComponent("\(digest).json")
    }

    private static func routeCoordinates(from route: [String: Any]) -> [CLLocationCoordinate2D] {
        if let polyline = route["polyline"] as? [NSNumber] {
            return decodePolyline(polyline)
        }
        guard let steps = route["steps"] as? [[String: Any]] else { return [] }
        return steps.flatMap(coordinates(in:)).reduce(into: []) { result, coordinate in
            if let last = result.last,
               abs(last.latitude - coordinate.latitude) < 0.000001,
               abs(last.longitude - coordinate.longitude) < 0.000001 {
                return
            }
            result.append(coordinate)
        }
    }

    private static func routeInstructions(from route: [String: Any]) -> [TripRouteInstruction] {
        guard let steps = route["steps"] as? [[String: Any]] else { return [] }
        let routeGeometry = (route["polyline"] as? [NSNumber]).map(decodePolyline) ?? []
        func geometry(for object: [String: Any]) -> [CLLocationCoordinate2D] {
            let own = coordinates(in: object)
            if !own.isEmpty { return own }
            // Tencent indexes the flattened latitude/longitude array, not points.
            guard let indices = object["polyline_idx"] as? [NSNumber], indices.count == 2 else { return [] }
            let start = indices[0].intValue / 2
            let end = indices[1].intValue / 2
            guard indices[0].intValue >= 0, end >= start, end < routeGeometry.count else { return [] }
            return Array(routeGeometry[start...end])
        }
        return steps.flatMap { step -> [TripRouteInstruction] in
            let mode = (step["mode"] as? String)?.uppercased()
            if mode == "TRANSIT",
               let line = (step["lines"] as? [[String: Any]])?.first {
                    let ownCoordinates = geometry(for: line)
                    let lineCoordinates = ownCoordinates.isEmpty ? geometry(for: step) : ownCoordinates
                    let coordinate = lineCoordinates.first
                    let vehicle = (line["vehicle"] as? String)?.uppercased()
                    let icon: String
                    switch vehicle {
                    case "SUBWAY", "METRO", "LIGHT_RAIL", "TRAM":
                        icon = TransportType.subway.icon
                    case "TRAIN", "RAIL", "HIGH_SPEED_RAIL":
                        icon = TransportType.train.icon
                    default:
                        icon = TransportType.bus.icon
                    }
                    var details: [String] = []
                    let startName = ((line["geton"] as? [String: Any])?["title"] as? String)?.nilIfEmpty
                    let endName = ((line["getoff"] as? [String: Any])?["title"] as? String)?.nilIfEmpty
                    if let startName {
                        details.append("\(startName)上车")
                    }
                    if let endName {
                        details.append("\(endName)下车")
                    }
                    if let count = (line["station_count"] as? NSNumber)?.intValue, count > 0 {
                        details.append("\(count)站")
                    }
                    if let metric = tripRouteMetricText(
                        distance: (line["distance"] as? NSNumber)?.doubleValue,
                        durationMinutes: (line["duration"] as? NSNumber)?.doubleValue
                    ) {
                        details.append(metric)
                    }
                    return [TripRouteInstruction(
                        title: (line["title"] as? String)?.nilIfEmpty ?? "公共交通",
                        detail: details.isEmpty ? nil : details.joined(separator: " · "),
                        systemImage: icon,
                        startName: startName,
                        endName: endName,
                        latitude: coordinate?.latitude,
                        longitude: coordinate?.longitude,
                        segmentCoordinates: lineCoordinates.map(TripRouteCoordinate.init)
                    )]
            }

            if mode == "WALKING" {
                let stepCoordinates = coordinates(in: step)
                let coordinate = stepCoordinates.first
                return [TripRouteInstruction(
                    title: "步行",
                    detail: tripRouteMetricText(
                        distance: (step["distance"] as? NSNumber)?.doubleValue,
                        durationMinutes: (step["duration"] as? NSNumber)?.doubleValue
                    ),
                    systemImage: "figure.walk",
                    latitude: coordinate?.latitude,
                    longitude: coordinate?.longitude,
                    segmentCoordinates: stepCoordinates.map(TripRouteCoordinate.init)
                )]
            }

            if let instruction = (step["instruction"] as? String)?.nilIfEmpty {
                let stepCoordinates = coordinates(in: step)
                let coordinate = stepCoordinates.first
                return [TripRouteInstruction(
                    title: instruction,
                    detail: tripRouteMetricText(
                        distance: (step["distance"] as? NSNumber)?.doubleValue,
                        durationMinutes: (step["duration"] as? NSNumber)?.doubleValue
                    ),
                    systemImage: "arrow.triangle.turn.up.right.diamond.fill",
                    latitude: coordinate?.latitude,
                    longitude: coordinate?.longitude,
                    segmentCoordinates: stepCoordinates.map(TripRouteCoordinate.init)
                )]
            }
            return []
        }
    }

    private static func coordinates(in object: [String: Any]) -> [CLLocationCoordinate2D] {
        if let polyline = object["polyline"] as? [NSNumber] {
            return decodePolyline(polyline)
        }
        var result: [CLLocationCoordinate2D] = []
        for key in ["steps", "walking", "routes"] {
            if let children = object[key] as? [[String: Any]] {
                let coordinates = children.flatMap(coordinates(in:))
                appendUnique(coordinates, to: &result)
            } else if let child = object[key] as? [String: Any] {
                let coordinates = coordinates(in: child)
                appendUnique(coordinates, to: &result)
            }
        }
        if let firstLine = (object["lines"] as? [[String: Any]])?.first {
            appendUnique(coordinates(in: firstLine), to: &result)
        } else if let line = object["lines"] as? [String: Any] {
            appendUnique(coordinates(in: line), to: &result)
        }
        return result
    }

    private static func appendUnique(
        _ coordinates: [CLLocationCoordinate2D],
        to result: inout [CLLocationCoordinate2D]
    ) {
        for coordinate in coordinates {
            if let last = result.last,
               abs(last.latitude - coordinate.latitude) < 0.000001,
               abs(last.longitude - coordinate.longitude) < 0.000001 {
                continue
            }
            result.append(coordinate)
        }
    }

    private static func decodePolyline(_ values: [NSNumber]) -> [CLLocationCoordinate2D] {
        guard values.count >= 2 else { return [] }
        var coordinates = values.map(\.doubleValue)
        if coordinates.count > 2 {
            for index in 2..<coordinates.count {
                coordinates[index] = coordinates[index - 2] + coordinates[index] / 1_000_000
            }
        }
        return stride(from: 0, to: coordinates.count - 1, by: 2).compactMap { index in
            let coordinate = CLLocationCoordinate2D(
                latitude: coordinates[index],
                longitude: coordinates[index + 1]
            )
            return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
        }
    }

    private static func measuredDistance(of coordinates: [CLLocationCoordinate2D]) -> CLLocationDistance {
        zip(coordinates, coordinates.dropFirst()).reduce(0) { distance, pair in
            distance + CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
                .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
        }
    }
}

private struct TripPlaceDetailSelection: Identifiable {
    let id: UUID
    let title: String
    let address: String?
    let notes: String?
    let arrivalTime: Date?
    let coordinate: CLLocationCoordinate2D?

    init(item: TripItem) {
        id = item.id
        title = item.placeName ?? item.address ?? item.cityName ?? "地点"
        address = item.address?.nilIfEmpty.map {
            compactTripAddress($0, countryName: item.countryName, cityName: item.cityName)
        }
        notes = item.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        arrivalTime = item.startTime
        coordinate = item.latitude.flatMap { latitude in
            item.longitude.map { CLLocationCoordinate2D(latitude: latitude, longitude: $0) }
        }
    }
}

private struct TripPlaceDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selection: TripPlaceDetailSelection
    /// Saves edited notes; nil shows them read-only.
    var onSaveNotes: ((String) -> Void)? = nil
    /// Edited in place and saved when the sheet closes, like footprint notes.
    @State private var notes: String
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var publicInfo: TripPublicPlaceInfo?
    @State private var lookAroundScene: MKLookAroundScene?
    @State private var isLoadingPublicInfo = false

    init(selection: TripPlaceDetailSelection, onSaveNotes: ((String) -> Void)? = nil) {
        self.selection = selection
        self.onSaveNotes = onSaveNotes
        _notes = State(initialValue: selection.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
            VStack(spacing: 0) {
                Map(position: $cameraPosition) {
                    if let coordinate = selection.coordinate {
                        Marker(selection.title, coordinate: coordinate)
                            .tint(Color.dfkAccent)
                    }
                }
                .browseMapStyle(elevation: .realistic)
                .frame(maxWidth: .infinity)
                .frame(height: geometry.size.height * 0.4)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(selection.title)
                            .font(.title2.bold())
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let coordinate = selection.coordinate {
                            TripNavigationButton(
                                coordinate: coordinate,
                                title: selection.title,
                                transportType: nil
                            )
                        }

                        VStack(alignment: .leading, spacing: 14) {
                            Text("地点信息")
                                .font(.headline)
                            if let address = selection.address, address != selection.title {
                                Label(address, systemImage: "mappin.and.ellipse")
                                    .foregroundStyle(.secondary)
                            }
                            if let arrivalTime = selection.arrivalTime {
                                Label("到达 \(arrivalTime.formatted(.dateTime.hour().minute()))", systemImage: "clock")
                                    .foregroundStyle(.secondary)
                            }
                            if let category = publicInfo?.category {
                                Label(category, systemImage: "tag")
                                    .foregroundStyle(.secondary)
                            }
                            if let phoneNumber = publicInfo?.phoneNumber {
                                if let phoneURL = tripPhoneURL(phoneNumber) {
                                    Link(destination: phoneURL) {
                                        HStack {
                                            Label(phoneNumber, systemImage: "phone")
                                            Spacer(minLength: 0)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .foregroundStyle(Color.dfkAccent)
                                    .accessibilityHint("拨打电话")
                                } else {
                                    Label(phoneNumber, systemImage: "phone")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let website = publicInfo?.website {
                                Link(destination: website) {
                                    HStack {
                                        Label("官方网站", systemImage: "safari")
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.up.right")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .foregroundStyle(Color.dfkAccent)
                            }
                            if onSaveNotes == nil, let notes = selection.notes {
                                Label(notes, systemImage: "note.text")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                        if onSaveNotes != nil {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("备注")
                                    .font(.headline)
                                DFKIMEMultilineTextField(placeholder: "添加备注", text: $notes, minHeight: 72)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }

                        if let lookAroundScene {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("街景")
                                    .font(.headline)
                                LookAroundPreview(
                                    initialScene: lookAroundScene,
                                    allowsNavigation: true,
                                    showsRoadLabels: true
                                )
                                .frame(height: 190)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }

                        if isLoadingPublicInfo {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在获取地点资料…")
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.regularMaterial)
                .scrollDismissesKeyboard(.interactively)
            }
            }
            .onDisappear {
                let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != (selection.notes ?? "") { onSaveNotes?(trimmed) }
            }
            .navigationTitle("地点详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task {
                guard let coordinate = selection.coordinate else { return }
                cameraPosition = .region(MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                ))
                isLoadingPublicInfo = true
                publicInfo = await TripPublicPlaceInfoService.load(
                    title: selection.title,
                    coordinate: coordinate
                )
                lookAroundScene = try? await MKLookAroundSceneRequest(coordinate: coordinate).scene
                isLoadingPublicInfo = false
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

private struct TripPublicPlaceInfo: Sendable {
    let category: String?
    /// `MKPointOfInterestCategory` raw value, for decisions such as lodging.
    let categoryRawValue: String?
    let phoneNumber: String?
    let website: URL?
}

private enum TripPublicPlaceInfoService {
    /// Looked-up places this launch, including misses, so the detail sheet
    /// and the share cards never search the same place twice.
    @MainActor private static var cache: [String: TripPublicPlaceInfo?] = [:]

    @MainActor
    static func load(title: String, coordinate: CLLocationCoordinate2D) async -> TripPublicPlaceInfo? {
        let key = "\(title)|\(String(format: "%.5f,%.5f", coordinate.latitude, coordinate.longitude))"
        if let cached = cache[key] { return cached }
        let map = await loadMapInfo(title: title, coordinate: coordinate)
        let info = map.map {
            TripPublicPlaceInfo(
                category: $0.category,
                categoryRawValue: $0.categoryRawValue,
                phoneNumber: $0.phoneNumber,
                website: $0.website
            )
        }
        cache[key] = info
        return info
    }

    private static func loadMapInfo(
        title: String,
        coordinate: CLLocationCoordinate2D
    ) async -> (category: String?, categoryRawValue: String?, phoneNumber: String?, website: URL?)? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = title
        request.region = MKCoordinateRegion(
            center: coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )
        guard let response = try? await MKLocalSearch(request: request).start() else { return nil }
        let normalizedTitle = normalizedPlaceSearchKey(title)
        let item = response.mapItems.first {
            guard let name = $0.name else { return false }
            let normalizedName = normalizedPlaceSearchKey(name)
            return normalizedName == normalizedTitle
                || normalizedName.contains(normalizedTitle)
                || normalizedTitle.contains(normalizedName)
        }
        guard let item else { return nil }
        let category = item.pointOfInterestCategory.map(tripLocalizedPOICategory)
        return (category, item.pointOfInterestCategory?.rawValue, item.phoneNumber?.nilIfEmpty, item.url)
    }

}

private func tripPhoneURL(_ phoneNumber: String) -> URL? {
    let allowedCharacters = CharacterSet(charactersIn: "+0123456789,;*#")
    let normalized = phoneNumber.unicodeScalars
        .filter { allowedCharacters.contains($0) }
        .map(String.init)
        .joined()
    guard !normalized.isEmpty else { return nil }
    return URL(string: "tel:\(normalized)")
}

private enum TripNavigationApp: String, CaseIterable, Identifiable {
    case appleMaps, amap, baiduMaps, tencentMaps, googleMaps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleMaps: return "Apple 地图"
        case .amap: return "高德地图"
        case .baiduMaps: return "百度地图"
        case .tencentMaps: return "腾讯地图"
        case .googleMaps: return "Google 地图"
        }
    }

    var availabilityURL: URL? {
        switch self {
        case .appleMaps: return nil
        case .amap: return URL(string: "iosamap://")
        case .baiduMaps: return URL(string: "baidumap://")
        case .tencentMaps: return URL(string: "qqmap://")
        case .googleMaps: return URL(string: "comgooglemaps://")
        }
    }
}

private struct TripNavigationButton: View {
    let coordinate: CLLocationCoordinate2D
    let title: String
    let transportType: TransportType?
    @State private var isChoosingNavigationApp = false

    private var availableApps: [TripNavigationApp] {
        TripNavigationApp.allCases.filter { app in
            guard let url = app.availabilityURL else { return true }
            return UIApplication.shared.canOpenURL(url)
        }
    }

    var body: some View {
        Button {
            isChoosingNavigationApp = true
        } label: {
            Label("开始导航", systemImage: "location.fill")
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(Color.dfkAccent)
        .confirmationDialog("选择导航 App", isPresented: $isChoosingNavigationApp, titleVisibility: .visible) {
            ForEach(availableApps) { app in
                Button(app.title) {
                    openTripNavigation(
                        with: app,
                        to: coordinate,
                        title: title,
                        transportType: transportType
                    )
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private func openTripNavigation(
    with app: TripNavigationApp,
    to coordinate: CLLocationCoordinate2D,
    title: String,
    transportType: TransportType?
) {
    let openAppleMaps = {
        let placemark = MKPlacemark(coordinate: coordinate)
        let item = MKMapItem(placemark: placemark)
        item.name = title
        let directionsMode: String
        switch transportType {
        case .slow, .running:
            directionsMode = MKLaunchOptionsDirectionsModeWalking
        case .bicycle, .ebike:
            directionsMode = MKLaunchOptionsDirectionsModeCycling
        case .bus, .subway, .train:
            directionsMode = MKLaunchOptionsDirectionsModeTransit
        default:
            directionsMode = MKLaunchOptionsDirectionsModeDriving
        }
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: directionsMode])
    }

    guard app != .appleMaps else {
        openAppleMaps()
        return
    }

    let latitude = String(coordinate.latitude)
    let longitude = String(coordinate.longitude)
    var components = URLComponents()
    switch app {
    case .appleMaps:
        return
    case .amap:
        components.scheme = "iosamap"
        components.host = "path"
        components.queryItems = [
            URLQueryItem(name: "sourceApplication", value: "地方客"),
            URLQueryItem(name: "dlat", value: latitude),
            URLQueryItem(name: "dlon", value: longitude),
            URLQueryItem(name: "dname", value: title),
            URLQueryItem(name: "dev", value: "0"),
            URLQueryItem(name: "t", value: tripAmapNavigationMode(transportType))
        ]
    case .baiduMaps:
        components.scheme = "baidumap"
        components.host = "map"
        components.path = "/direction"
        components.queryItems = [
            URLQueryItem(name: "destination", value: "latlng:\(latitude),\(longitude)|name:\(title)"),
            URLQueryItem(name: "mode", value: tripTextNavigationMode(transportType)),
            URLQueryItem(name: "coord_type", value: "gcj02")
        ]
    case .tencentMaps:
        components.scheme = "qqmap"
        components.host = "map"
        components.path = "/routeplan"
        components.queryItems = [
            URLQueryItem(name: "type", value: tripTencentNavigationMode(transportType)),
            URLQueryItem(name: "to", value: title),
            URLQueryItem(name: "tocoord", value: "\(latitude),\(longitude)"),
            URLQueryItem(name: "referer", value: "地方客")
        ]
    case .googleMaps:
        components.scheme = "comgooglemaps"
        components.host = ""
        components.queryItems = [
            URLQueryItem(name: "daddr", value: "\(latitude),\(longitude)"),
            URLQueryItem(name: "directionsmode", value: tripGoogleNavigationMode(transportType))
        ]
    }

    guard let url = components.url else {
        openAppleMaps()
        return
    }
    UIApplication.shared.open(url) { opened in
        guard !opened else { return }
        DispatchQueue.main.async(execute: openAppleMaps)
    }
}

private func tripTextNavigationMode(_ transportType: TransportType?) -> String {
    switch transportType {
    case .slow, .running: return "walking"
    case .bicycle, .ebike: return "riding"
    case .bus, .subway, .train: return "transit"
    default: return "driving"
    }
}

private func tripGoogleNavigationMode(_ transportType: TransportType?) -> String {
    switch transportType {
    case .bicycle, .ebike: return "bicycling"
    default: return tripTextNavigationMode(transportType)
    }
}

private func tripTencentNavigationMode(_ transportType: TransportType?) -> String {
    switch transportType {
    case .slow, .running: return "walk"
    case .bicycle, .ebike: return "bike"
    case .bus, .subway, .train: return "bus"
    default: return "drive"
    }
}

private func tripAmapNavigationMode(_ transportType: TransportType?) -> String {
    switch transportType {
    case .bus, .subway, .train: return "1"
    case .slow, .running: return "2"
    case .bicycle, .ebike: return "3"
    default: return "0"
    }
}

private func compactTripAddress(
    _ address: String,
    countryName: String?,
    cityName: String?
) -> String {
    var result = address.trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in [countryName, "中华人民共和国", "中国"].compactMap({ $0?.nilIfEmpty }) {
        if result.hasPrefix(prefix) { result.removeFirst(prefix.count) }
    }
    if let cityName = cityName?.nilIfEmpty {
        for prefix in [cityName, cityName.hasSuffix("市") ? nil : "\(cityName)市"].compactMap({ $0 }) {
            if result.hasPrefix(prefix) { result.removeFirst(prefix.count) }
        }
    }
    if let range = result.range(
        of: #"^(?:.{2,8}省|.{2,12}(?:自治区|特别行政区))"#,
        options: .regularExpression
    ) {
        result.removeSubrange(range)
    }
    if let cityName = cityName?.nilIfEmpty {
        for prefix in [cityName, cityName.hasSuffix("市") ? nil : "\(cityName)市"].compactMap({ $0 }) {
            if result.hasPrefix(prefix) { result.removeFirst(prefix.count) }
        }
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? address
}

private func tripLocalizedPOICategory(_ category: MKPointOfInterestCategory) -> String {
    let names: [String: String] = [
        "MKPOICategoryAirport": "机场",
        "MKPOICategoryAmusementPark": "游乐园",
        "MKPOICategoryAnimalService": "宠物服务",
        "MKPOICategoryAquarium": "水族馆",
        "MKPOICategoryATM": "自动取款机",
        "MKPOICategoryAutomotiveRepair": "汽车维修",
        "MKPOICategoryBakery": "烘焙店",
        "MKPOICategoryBank": "银行",
        "MKPOICategoryBaseball": "棒球场",
        "MKPOICategoryBasketball": "篮球场",
        "MKPOICategoryBeach": "海滩",
        "MKPOICategoryBeauty": "美容服务",
        "MKPOICategoryBowling": "保龄球馆",
        "MKPOICategoryBrewery": "啤酒厂",
        "MKPOICategoryCafe": "咖啡馆",
        "MKPOICategoryCampground": "露营地",
        "MKPOICategoryCarRental": "汽车租赁",
        "MKPOICategoryCastle": "城堡",
        "MKPOICategoryConventionCenter": "会展中心",
        "MKPOICategoryDistillery": "酒厂",
        "MKPOICategoryEVCharger": "充电站",
        "MKPOICategoryFairground": "展览场地",
        "MKPOICategoryFireStation": "消防站",
        "MKPOICategoryFishing": "垂钓场所",
        "MKPOICategoryFitnessCenter": "健身中心",
        "MKPOICategoryFoodMarket": "食品市场",
        "MKPOICategoryFortress": "古堡",
        "MKPOICategoryGasStation": "加油站",
        "MKPOICategoryGoKart": "卡丁车场",
        "MKPOICategoryGolf": "高尔夫球场",
        "MKPOICategoryHiking": "徒步地点",
        "MKPOICategoryHospital": "医院",
        "MKPOICategoryHotel": "酒店",
        "MKPOICategoryKayaking": "皮划艇地点",
        "MKPOICategoryLandmark": "地标",
        "MKPOICategoryLaundry": "洗衣服务",
        "MKPOICategoryLibrary": "图书馆",
        "MKPOICategoryMarina": "码头",
        "MKPOICategoryMiniGolf": "迷你高尔夫",
        "MKPOICategoryMovieTheater": "电影院",
        "MKPOICategoryMuseum": "博物馆",
        "MKPOICategoryMusicVenue": "音乐场所",
        "MKPOICategoryNationalMonument": "国家纪念地",
        "MKPOICategoryNationalPark": "国家公园",
        "MKPOICategoryNightlife": "夜生活",
        "MKPOICategoryPark": "公园",
        "MKPOICategoryParking": "停车场",
        "MKPOICategoryPharmacy": "药店",
        "MKPOICategoryPlanetarium": "天文馆",
        "MKPOICategoryPolice": "公安机关",
        "MKPOICategoryPostOffice": "邮局",
        "MKPOICategoryPublicTransport": "公共交通",
        "MKPOICategoryRestaurant": "餐厅",
        "MKPOICategoryRestroom": "洗手间",
        "MKPOICategoryRockClimbing": "攀岩场所",
        "MKPOICategoryRVPark": "房车营地",
        "MKPOICategorySchool": "学校",
        "MKPOICategorySkating": "滑冰场",
        "MKPOICategorySkiing": "滑雪场",
        "MKPOICategorySoccer": "足球场",
        "MKPOICategorySpa": "水疗中心",
        "MKPOICategoryStadium": "体育场",
        "MKPOICategoryStore": "商店",
        "MKPOICategorySurfing": "冲浪地点",
        "MKPOICategorySwimming": "游泳场所",
        "MKPOICategoryTennis": "网球场",
        "MKPOICategoryTheater": "剧院",
        "MKPOICategoryUniversity": "大学",
        "MKPOICategoryVolleyball": "排球场",
        "MKPOICategoryWinery": "酒庄",
        "MKPOICategoryZoo": "动物园"
    ]
    return names[category.rawValue] ?? "其他地点"
}

private struct TripPlanRouteSelection: Identifiable {
    let id: UUID
    let title: String
    let subtitle: String?
    let originName: String?
    let origin: CLLocationCoordinate2D?
    let destinationName: String?
    let destination: CLLocationCoordinate2D?
    let transportTypeRaw: String?
    let transportNotes: String
    let route: TripPlannedRoute?

    init(
        item: TripItem,
        origin: TripPlanOrigin?,
        destination: TripItem?,
        transportTypeRaw: String?,
        route: TripPlannedRoute?
    ) {
        id = item.id
        title = item.placeName ?? item.address ?? item.cityName ?? "地点"
        if let origin, transportTypeRaw?.isEmpty == false {
            subtitle = tripPlanTransportSummary(destination: item, origin: origin)
        } else {
            subtitle = item.address
        }
        originName = origin?.name
        self.origin = origin?.coordinate
        destinationName = destination?.placeName ?? destination?.address ?? destination?.cityName
        if let latitude = destination?.latitude, let longitude = destination?.longitude {
            self.destination = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        } else {
            self.destination = nil
        }
        self.transportTypeRaw = transportTypeRaw
        transportNotes = item.transportNotes
        self.route = route
    }
}

private func tripPlanTransportSummary(destination: TripItem, origin: TripItem) -> String {
    guard let latitude = origin.latitude, let longitude = origin.longitude else {
        return TransportType(rawValue: destination.transportTypeRaw ?? "")?.localizedName ?? "前往"
    }
    return tripPlanTransportSummary(
        destination: destination,
        origin: TripPlanOrigin(
            name: origin.placeName ?? origin.address ?? origin.cityName ?? "上一站",
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        )
    )
}

private func tripPlanTransportSummary(destination: TripCardStop, origin: TripPlanOrigin) -> String {
    let type = TransportType(rawValue: destination.transportTypeRaw ?? "")?.localizedName ?? "前往"
    let distance = tripPlanDirectDistanceText(
        originLatitude: origin.coordinate.latitude,
        originLongitude: origin.coordinate.longitude,
        destinationLatitude: destination.latitude,
        destinationLongitude: destination.longitude
    )
    return [type, distance].compactMap { $0 }.joined(separator: " · ")
}

private func tripPlanTransportSummary(destination: TripItem, origin: TripPlanOrigin) -> String {
    let type = TransportType(rawValue: destination.transportTypeRaw ?? "")?.localizedName ?? "前往"
    let distance = tripPlanDirectDistanceText(
        originLatitude: origin.coordinate.latitude,
        originLongitude: origin.coordinate.longitude,
        destinationLatitude: destination.latitude,
        destinationLongitude: destination.longitude
    )
    return [type, distance].compactMap { $0 }.joined(separator: " · ")
}

private func tripPlanDirectDistanceText(
    originLatitude: Double?, originLongitude: Double?,
    destinationLatitude: Double?, destinationLongitude: Double?
) -> String? {
    guard let originLatitude, let originLongitude, let destinationLatitude, let destinationLongitude else { return nil }
    let distance = CLLocation(latitude: originLatitude, longitude: originLongitude)
        .distance(from: CLLocation(latitude: destinationLatitude, longitude: destinationLongitude))
    if distance < 1_000 { return "约\(max(1, Int(distance.rounded())))米" }
    return String(format: "约%.1f公里", distance / 1_000)
}

private struct TripPlanRouteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selection: TripPlanRouteSelection
    let onTransportTypeChange: (String?) -> Void
    let onRouteOptionChange: () -> Void
    /// Saves the leg note; edited in place and saved when the sheet closes,
    /// like a place's notes.
    let onTransportNotesChange: (String) -> Void
    @State private var transportNotes: String
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var route: TripPlannedRoute?
    @State private var routeOptions: [TripPlannedRoute]
    @State private var selectedRouteIndex = 0
    @State private var isLoadingRoute = false
    @State private var routeLoadFailed = false
    @State private var selectedTransportTypeRaw: String?
    @State private var selectedInstructionIndex: Int?
    @State private var routeMapHeight: CGFloat?
    @State private var routeMapDragStartHeight: CGFloat?
    @State private var displayedRouteMapCamera: MapCamera?
    /// Per-instruction coordinates of the current route, computed once off the
    /// main thread instead of on every map body pass.
    @State private var routeGeometry: TripRouteSheetGeometry?

    init(
        selection: TripPlanRouteSelection,
        onTransportTypeChange: @escaping (String?) -> Void,
        onRouteOptionChange: @escaping () -> Void,
        onTransportNotesChange: @escaping (String) -> Void
    ) {
        self.selection = selection
        self.onTransportTypeChange = onTransportTypeChange
        self.onRouteOptionChange = onRouteOptionChange
        self.onTransportNotesChange = onTransportNotesChange
        _transportNotes = State(initialValue: selection.transportNotes)
        let initialTransportType = TransportType(rawValue: selection.transportTypeRaw ?? "")
        let supportsRoutePlanning = initialTransportType != .airplane && initialTransportType != .ship
        _route = State(initialValue: supportsRoutePlanning ? selection.route : nil)
        _routeOptions = State(initialValue: supportsRoutePlanning ? selection.route.map { [$0] } ?? [] : [])
        _selectedTransportTypeRaw = State(initialValue: selection.transportTypeRaw)
    }

    private var transportType: TransportType? { selectedTransportTypeRaw.flatMap(TransportType.init(rawValue:)) }
    private var supportsRoutePlanning: Bool {
        guard let transportType else { return false }
        return transportType != .airplane && transportType != .ship
    }
    private var showsPublicTransitInstructions: Bool {
        switch transportType {
        case .bus, .subway, .train: return true
        default: return false
        }
    }
    private var supportsExternalNavigation: Bool {
        switch transportType {
        case .slow, .running, .bicycle, .ebike, .motorcycle, .car: return true
        default: return false
        }
    }
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
            let minimumMapHeight = max(150, geometry.size.height * 0.2)
            let maximumMapHeight = max(minimumMapHeight, geometry.size.height * 0.6)
            let baseMapHeight = routeMapHeight ?? geometry.size.height * (supportsRoutePlanning ? 0.36 : 0.58)
            let resolvedMapHeight = min(maximumMapHeight, max(minimumMapHeight, baseMapHeight))
            VStack(spacing: 0) {
                Map(position: $cameraPosition) {
                    if let origin = effectiveOrigin {
                        Marker("", systemImage: "play.fill", coordinate: origin)
                            .tint(.green)
                    }
                    if let destination = selection.destination {
                        Marker("", systemImage: "stop.fill", coordinate: destination)
                            .tint(.blue)
                    }
                    if !supportsRoutePlanning,
                       let origin = effectiveOrigin,
                       let destination = selection.destination {
                        MapPolyline(coordinates: [origin, destination])
                            .browseStroke(
                                opacity: 0.7,
                                style: StrokeStyle(
                                    lineWidth: 4,
                                    lineCap: .round,
                                    lineJoin: .round,
                                    dash: [8, 8]
                                )
                            )
                    }
                    if let route {
                        if routeHasSegments(route) {
                            ForEach(route.instructions.indices, id: \.self) { index in
                                let coordinates = instructionCoordinates(at: index, in: route)
                                if coordinates.count > 1 {
                                    MapPolyline(coordinates: coordinates)
                                        .browseStroke(
                                            opacity: selectedInstructionIndex == nil || selectedInstructionIndex == index
                                                    ? 0.9
                                                    : 0.62,
                                            style: StrokeStyle(
                                                lineWidth: selectedInstructionIndex == index ? 9 : 5,
                                                lineCap: .round,
                                                lineJoin: .round
                                            )
                                        )
                                    if index > route.instructions.startIndex,
                                       let boundary = coordinates.first {
                                        Annotation("", coordinate: boundary) {
                                            Circle()
                                                .fill(Color.dfkAccent)
                                                .frame(width: 8, height: 8)
                                                .overlay(Circle().stroke(.white, lineWidth: 1.5))
                                        }
                                    }
                                    if selectedInstructionIndex == index,
                                       let start = coordinates.first,
                                       let startName = instructionEndpointName(
                                        instructionIndex: index,
                                        endpointIndex: 0,
                                        in: route
                                       )?.nilIfEmpty {
                                        Annotation("", coordinate: start, anchor: .bottom) {
                                            routeEndpointLabel(startName)
                                        }
                                    }
                                    if selectedInstructionIndex == index,
                                       let end = coordinates.last,
                                       let endName = instructionEndpointName(
                                        instructionIndex: index,
                                        endpointIndex: 1,
                                        in: route
                                       )?.nilIfEmpty {
                                        Annotation("", coordinate: end, anchor: .top) {
                                            routeEndpointLabel(endName)
                                        }
                                    }
                                }
                            }
                        } else {
                            MapPolyline(route.polyline)
                                .browseStroke(
                                    opacity: 0.72,
                                    style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                                )
                        }
                    }
                }
                .browseMapStyle(elevation: .realistic)
                .onMapCameraChange(frequency: .continuous) { context in
                    guard routeMapDragStartHeight == nil else { return }
                    displayedRouteMapCamera = context.camera
                }
                .task(id: route.map { ObjectIdentifier($0.polyline) }) {
                    guard let route else {
                        routeGeometry = nil
                        return
                    }
                    let geometry = await Task.detached(priority: .userInitiated) {
                        TripRouteSheetGeometry(route: route)
                    }.value
                    guard !Task.isCancelled else { return }
                    routeGeometry = geometry
                }
                .frame(maxWidth: .infinity)
                .frame(height: resolvedMapHeight)

                routeMapResizeHandle(
                    baseHeight: baseMapHeight,
                    minimumHeight: minimumMapHeight,
                    maximumHeight: maximumMapHeight
                )

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                        Text(routeEndpointText ?? selection.title)
                            .font(.title3.bold())
                            .lineLimit(2)
                        transportTypeMenu
                        VStack(alignment: .leading, spacing: 8) {
                            Text("交通备注")
                                .font(.headline)
                            DFKIMEMultilineTextField(
                                placeholder: tripTransportNotesPlaceholder(transportType),
                                text: $transportNotes,
                                minHeight: 44
                            )
                        }
                        .padding(.vertical, 4)
                        if routeOptions.count > 1 {
                            ScrollViewReader { routeProxy in
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(routeOptions.indices, id: \.self) { index in
                                            Button {
                                                selectRoute(index)
                                            } label: {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text("方案\(index + 1)")
                                                        .font(.subheadline.weight(.semibold))
                                                    Text(routeOptionSummary(routeOptions[index]))
                                                        .font(.caption)
                                                }
                                            }
                                            .buttonStyle(.bordered)
                                            .tint(index == selectedRouteIndex ? Color.dfkAccent : Color.secondary)
                                            .id("route-option-\(index)")
                                        }
                                    }
                                }
                                .task(id: "\(routeOptions.count)-\(selectedRouteIndex)") {
                                    await Task.yield()
                                    routeProxy.scrollTo("route-option-\(selectedRouteIndex)", anchor: .center)
                                }
                            }
                        }
                        if !supportsRoutePlanning, let transportType {
                            directTransportOverview(transportType)
                        } else if isLoadingRoute {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在规划路线…")
                            }
                            .foregroundStyle(.secondary)
                        } else if let routeSummary {
                            Text(routeSummary).foregroundStyle(.secondary)
                        } else if effectiveOrigin != nil, transportType == nil {
                            Text("请先在行程中选择交通方式")
                                .foregroundStyle(.secondary)
                        } else if routeLoadFailed {
                            HStack {
                                Text("暂时无法获取这段路线")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("重试") {
                                    Task { await loadRoute() }
                                }
                                .buttonStyle(.bordered)
                            }
                        } else if let subtitle = selection.subtitle {
                            Text(subtitle).foregroundStyle(.secondary)
                        }
                        if showsPublicTransitInstructions,
                           let route,
                           !nonWalkingInstructionIndices(in: route).isEmpty {
                            VStack(spacing: 0) {
                                ForEach(
                                    nonWalkingInstructionIndices(in: route),
                                    id: \.self
                                ) { index in
                                    let instruction = route.instructions[index]
                                    Button {
                                        selectInstruction(index)
                                    } label: {
                                        HStack(alignment: .top, spacing: 12) {
                                            Image(systemName: instruction.systemImage)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(Color.dfkAccent)
                                                .frame(width: 24, height: 24)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(instructionDisplayTitle(at: index, in: route))
                                                    .font(.body.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                if let detail = instruction.detail?.nilIfEmpty {
                                                    Text(detail)
                                                        .font(.subheadline)
                                                        .foregroundStyle(.secondary)
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                }
                                            }
                                        }
                                        .padding(.vertical, 12)
                                        .padding(.horizontal, 10)
                                        .contentShape(Rectangle())
                                        .background(
                                            selectedInstructionIndex == index
                                                ? Color.dfkAccent.opacity(0.12)
                                                : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .id("route-instruction-\(index)")
                                }
                            }
                        }
                        if supportsExternalNavigation,
                           let destination = selection.destination {
                            TripNavigationButton(
                                coordinate: destination,
                                title: selection.title,
                                transportType: transportType
                            )
                        }
                        }
                        .padding(.top, 14)
                        .padding(.horizontal, 18)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .onChange(of: selectedInstructionIndex) { _, index in
                        guard let index else { return }
                        withAnimation(.snappy) {
                            proxy.scrollTo("route-instruction-\(index)", anchor: .center)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(.regularMaterial)
            }
            }
            .navigationTitle("路线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onDisappear {
                if transportNotes != selection.transportNotes {
                    onTransportNotesChange(transportNotes)
                }
            }
            .task(id: "\(selection.id.uuidString)|\(selectedTransportTypeRaw ?? "none")") { await loadRoute() }
        }
        .presentationDetents([.large])
    }

    private func routeMapResizeHandle(
        baseHeight: CGFloat,
        minimumHeight: CGFloat,
        maximumHeight: CGFloat
    ) -> some View {
        MapPanelResizeHandle(horizontal: false, extent: baseHeight,
                             bounds: minimumHeight...maximumHeight,
                             onBegin: {
            routeMapDragStartHeight = baseHeight
            if let displayedRouteMapCamera {
                cameraPosition = .camera(displayedRouteMapCamera)
            }
        }, onChange: { routeMapHeight = $0 }, onEnd: { _ in
            routeMapDragStartHeight = nil
            Task { @MainActor in
                await Task.yield()
                fitCameraToCurrentSelection()
            }
        })
            .background(.regularMaterial)
            .accessibilityLabel("调整地图高度")
            .accessibilityHint("上下拖动以调整地图和路线列表的高度")
    }

    private var effectiveOrigin: CLLocationCoordinate2D? {
        selection.origin
    }

    private var routeEndpointText: String? {
        guard selection.origin != nil else { return nil }
        let originName = selection.originName?.nilIfEmpty ?? "起点"
        let destinationName = selection.destinationName?.nilIfEmpty ?? selection.title
        return "\(originName) → \(destinationName)"
    }

    private var routeSummary: String? {
        guard let route else { return nil }
        let mode = transportType?.localizedName ?? "前往"
        let distance = route.distance < 1_000
            ? "\(max(1, Int(route.distance.rounded())))米"
            : String(format: "%.1f公里", route.distance / 1_000)
        let minutes = max(1, Int((route.expectedTravelTime / 60).rounded()))
        return "\(mode) · \(distance) · 约\(minutes)分钟"
    }

    private var transportTypeMenu: some View {
        SelectionPopover {
            SelectedMenuOption(selected: transportType == nil) {
                selectTransportType(nil)
            } label: {
                Label("未设置", systemImage: "minus.circle")
            }
            ForEach(TransportType.allCases, id: \.rawValue) { type in
                SelectedMenuOption(selected: transportType == type) {
                    selectTransportType(type)
                } label: {
                    Label(type.localizedName, systemImage: type.icon)
                }
            }
        } label: {
            HStack {
                Label(
                    transportType?.localizedName ?? "选择交通方式",
                    systemImage: transportType?.icon ?? "arrow.triangle.swap"
                )
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.bold())
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private func directTransportOverview(_ transportType: TransportType) -> some View {
        if let origin = effectiveOrigin,
           let destination = selection.destination {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("出发")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(selection.originName ?? "起点")
                            .font(.headline)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: transportType.icon)
                        .foregroundStyle(Color.dfkAccent)
                        .offset(y: 9)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("到达")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(selection.title)
                            .font(.headline)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Divider()

                if let distance = tripPlanDirectDistanceText(
                    originLatitude: origin.latitude,
                    originLongitude: origin.longitude,
                    destinationLatitude: destination.latitude,
                    destinationLongitude: destination.longitude
                ) {
                    LabeledContent("直线距离", value: distance)
                }
            }
            .padding(16)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
        } else {
            Text("没有可显示的起止位置信息")
                .foregroundStyle(.secondary)
        }
    }

    private func loadRoute() async {
        guard let origin = effectiveOrigin, let destination = selection.destination else {
            fitCamera()
            return
        }
        guard transportType != nil else {
            routeLoadFailed = false
            fitCamera()
            return
        }
        guard supportsRoutePlanning else {
            route = nil
            routeOptions = []
            selectedRouteIndex = 0
            selectedInstructionIndex = nil
            routeLoadFailed = false
            isLoadingRoute = false
            fitCamera()
            return
        }
        isLoadingRoute = true
        routeLoadFailed = false

        let plannedRoutes = await requestRoutes(
            from: origin,
            to: destination,
            transportTypeRaw: selectedTransportTypeRaw
        )
        if !plannedRoutes.isEmpty {
            let preferredIndex = TripRouteOptionSelectionStore.selectedIndex(
                for: selection.id,
                optionCount: plannedRoutes.count
            )
            routeOptions = plannedRoutes
            selectedRouteIndex = preferredIndex
            route = plannedRoutes[preferredIndex]
        } else {
            routeLoadFailed = route == nil
        }
        isLoadingRoute = false
        fitCamera()
    }

    private func selectTransportType(_ type: TransportType?) {
        let rawValue = type?.rawValue
        guard rawValue != selectedTransportTypeRaw else { return }
        selectedTransportTypeRaw = rawValue
        route = nil
        routeOptions = []
        selectedRouteIndex = 0
        routeLoadFailed = false
        selectedInstructionIndex = nil
        TripRouteOptionSelectionStore.clear(for: selection.id)
        onTransportTypeChange(rawValue)
    }

    private func selectInstruction(_ index: Int) {
        selectedInstructionIndex = index
        guard let route else { return }
        let coordinates = instructionCoordinates(at: index, in: route)
        guard coordinates.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.45)) {
            cameraPosition = .rect(instructionCameraRect(for: coordinates))
        }
    }

    private func selectRoute(_ index: Int) {
        guard routeOptions.indices.contains(index) else { return }
        selectedRouteIndex = index
        route = routeOptions[index]
        selectedInstructionIndex = nil
        TripRouteOptionSelectionStore.setSelectedIndex(index, for: selection.id)
        onRouteOptionChange()
        fitCamera()
    }

    private func routeOptionSummary(_ option: TripPlannedRoute) -> String {
        let distance = option.distance < 1_000
            ? "\(max(1, Int(option.distance.rounded())))米"
            : String(format: "%.1f公里", option.distance / 1_000)
        let minutes = max(1, Int((option.expectedTravelTime / 60).rounded()))
        return "\(distance) · 约\(minutes)分钟"
    }

    private func instructionDisplayTitle(at index: Int, in route: TripPlannedRoute) -> String {
        let instruction = route.instructions[index]
        guard instruction.title == "步行",
              let destination = instructionEndpointName(
                instructionIndex: index,
                endpointIndex: 1,
                in: route
              )?.nilIfEmpty else {
            return instruction.title
        }
        return "步行至\(destination)"
    }

    private func routeEndpointLabel(_ name: String) -> some View {
        Text(name)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(.primary)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.dfkAccent.opacity(0.55), lineWidth: 1))
    }

    private func requestRoutes(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        transportTypeRaw: String?
    ) async -> [TripPlannedRoute] {
        guard supportsRoutePlanning else { return [] }
        return await TencentTripDirections.routes(
            from: origin,
            to: destination,
            transportTypeRaw: transportTypeRaw
        )
    }

    private func fitCamera() {
        if let route {
            cameraPosition = .rect(route.polyline.boundingMapRect.insetBy(dx: -route.polyline.boundingMapRect.width * 0.18, dy: -route.polyline.boundingMapRect.height * 0.18))
            return
        }
        let coordinates = [effectiveOrigin, selection.destination].compactMap { $0 }
        guard let first = coordinates.first else { return }
        let minLatitude = coordinates.map(\.latitude).min() ?? first.latitude
        let maxLatitude = coordinates.map(\.latitude).max() ?? first.latitude
        let minLongitude = coordinates.map(\.longitude).min() ?? first.longitude
        let maxLongitude = coordinates.map(\.longitude).max() ?? first.longitude
        cameraPosition = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLatitude + maxLatitude) / 2, longitude: (minLongitude + maxLongitude) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(0.015, (maxLatitude - minLatitude) * 1.4), longitudeDelta: max(0.015, (maxLongitude - minLongitude) * 1.4))
        ))
    }

    private func fitCameraToCurrentSelection() {
        if let selectedInstructionIndex, let route {
            let coordinates = instructionCoordinates(at: selectedInstructionIndex, in: route)
            if coordinates.count > 1 {
                cameraPosition = .rect(instructionCameraRect(for: coordinates))
                return
            }
        }
        fitCamera()
    }

    private func instructionCameraRect(
        for coordinates: [CLLocationCoordinate2D]
    ) -> MKMapRect {
        let polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
        let rect = polyline.boundingMapRect
        return rect.insetBy(
            dx: -max(4_000, rect.width * 0.65),
            dy: -max(4_000, rect.height * 0.65)
        )
    }

    private func cachedRouteGeometry(for route: TripPlannedRoute) -> TripRouteSheetGeometry? {
        guard let routeGeometry, routeGeometry.routeID == ObjectIdentifier(route.polyline) else { return nil }
        return routeGeometry
    }

    private func routeHasSegments(_ route: TripPlannedRoute) -> Bool {
        cachedRouteGeometry(for: route)?.hasSegments
            ?? route.instructions.contains(where: { ($0.segmentCoordinates?.count ?? 0) > 1 })
    }

    private func nonWalkingInstructionIndices(in route: TripPlannedRoute) -> [Int] {
        cachedRouteGeometry(for: route)?.nonWalkingIndices
            ?? route.instructions.indices.filter { route.instructions[$0].title != "步行" }
    }

    private func instructionCoordinates(
        at index: Int,
        in route: TripPlannedRoute
    ) -> [CLLocationCoordinate2D] {
        if let cached = cachedRouteGeometry(for: route) {
            return cached.instructionCoordinates.indices.contains(index) ? cached.instructionCoordinates[index] : []
        }
        return TripRouteSheetGeometry.instructionCoordinates(at: index, in: route)
    }
}

/// Route-sheet geometry derived from one `TripPlannedRoute`.
private struct TripRouteSheetGeometry {
    let routeID: ObjectIdentifier
    let hasSegments: Bool
    let nonWalkingIndices: [Int]
    let instructionCoordinates: [[CLLocationCoordinate2D]]

    init(route: TripPlannedRoute) {
        routeID = ObjectIdentifier(route.polyline)
        hasSegments = route.instructions.contains(where: { ($0.segmentCoordinates?.count ?? 0) > 1 })
        nonWalkingIndices = route.instructions.indices.filter { route.instructions[$0].title != "步行" }
        instructionCoordinates = route.instructions.indices.map {
            Self.instructionCoordinates(at: $0, in: route)
        }
    }

    static func instructionCoordinates(
        at index: Int,
        in route: TripPlannedRoute
    ) -> [CLLocationCoordinate2D] {
        guard route.instructions.indices.contains(index) else { return [] }
        let instruction = route.instructions[index]
        let stored = instruction.segmentCoordinates?.map(\.coordinate)
            .filter(CLLocationCoordinate2DIsValid) ?? []
        if stored.count > 1 { return stored }
        guard let start = instruction.coordinate else { return [] }
        let end = route.instructions.dropFirst(index + 1).compactMap(\.coordinate).first
            ?? route.coordinates.last
        guard let end, CLLocationCoordinate2DIsValid(end) else { return [start] }
        return [start, end]
    }
}

private extension TripPlanRouteSheet {
    func instructionEndpointName(
        instructionIndex: Int,
        endpointIndex: Int,
        in route: TripPlannedRoute
    ) -> String? {
        guard route.instructions.indices.contains(instructionIndex) else { return nil }
        let instruction = route.instructions[instructionIndex]
        if endpointIndex == 0 {
            return instruction.startName
                ?? route.instructions[..<instructionIndex].reversed().compactMap(\.endName).first
                ?? (instructionIndex == route.instructions.startIndex ? selection.originName : nil)
        }
        return instruction.endName
            ?? route.instructions.dropFirst(instructionIndex + 1).compactMap(\.startName).first
            ?? (instructionIndex == route.instructions.index(before: route.instructions.endIndex)
                ? selection.destinationName ?? selection.title
                : nil)
    }

}

private struct TripDetailRowIndexKey: Equatable {
    let dayCount: Int
    let cityCount: Int
    let itemCount: Int
    let saveRevision: Int
}

/// ID order of one trip's rows, fetched and sorted in a background context.
private struct TripDetailRowIndex: Sendable {
    /// Days sorted by date.
    var dayIDs: [UUID] = []
    /// Cities of those days sorted by order index.
    var cityIDs: [UUID] = []
    /// Items of those days sorted by start time, then order index.
    var itemIDs: [UUID] = []
    var actualDayRequests: [TripActualDayRequest] = []
    var daySignature = 0

    static func build(container: ModelContainer, tripID: UUID) -> TripDetailRowIndex {
        let context = ModelContext(container)
        let days = ((try? context.fetch(FetchDescriptor<TripDay>(predicate: #Predicate { $0.tripID == tripID }))) ?? [])
            .sorted { $0.day < $1.day }
        let dayIDList = days.map(\.id)
        let cities = ((try? context.fetch(FetchDescriptor<TripDayCity>(predicate: #Predicate { dayIDList.contains($0.tripDayID) }))) ?? [])
            .sorted { $0.orderIndex < $1.orderIndex }
        let items = ((try? context.fetch(FetchDescriptor<TripItem>(predicate: #Predicate { dayIDList.contains($0.tripDayID) }))) ?? [])
            .sorted {
                let leftTime = $0.startTime ?? .distantPast
                let rightTime = $1.startTime ?? .distantPast
                return leftTime == rightTime ? $0.orderIndex < $1.orderIndex : leftTime < rightTime
            }
        var index = TripDetailRowIndex()
        index.dayIDs = dayIDList
        index.cityIDs = cities.map(\.id)
        index.itemIDs = items.map(\.id)
        index.actualDayRequests = days.map {
            TripActualDayRequest(id: $0.id, day: $0.day, timeZoneIdentifier: $0.timeZoneIdentifier)
        }
        var hasher = Hasher()
        for day in days {
            hasher.combine(day.id)
            hasher.combine(day.day)
            hasher.combine(day.timeZoneIdentifier)
        }
        index.daySignature = hasher.finalize()
        return index
    }
}

/// Value copy of a displayed item, taken once per change for map geometry.
private struct TripDetailItemValue: Sendable {
    let id: UUID
    let tripDayID: UUID
    let kindRaw: String
    let latitude: Double?
    let longitude: Double?
    let placeID: UUID?
    let startTime: Date?
    let endTime: Date?
    let sourceTransportRecordID: UUID?
    let transportTypeRaw: String?
    let cityName: String?
    let countryCode: String?
    let photoAssetIDs: [String]

    init(_ item: TripItem) {
        id = item.id
        tripDayID = item.tripDayID
        kindRaw = item.kindRaw
        latitude = item.latitude
        longitude = item.longitude
        placeID = item.placeID
        startTime = item.startTime
        endTime = item.endTime
        sourceTransportRecordID = item.sourceTransportRecordID
        transportTypeRaw = item.transportTypeRaw
        cityName = item.cityName
        countryCode = item.countryCode
        photoAssetIDs = item.actualPhotoAssetIDs
    }
}

/// Immutable input copied from the trip view before playback geometry is
/// prepared off the main thread.
private struct TripPlaybackItemSnapshot: @unchecked Sendable {
    let id: UUID
    let kind: TripItemKind
    let startTime: Date
    let endTime: Date
    let coordinate: CLLocationCoordinate2D?
    let symbolName: String
    let colorHex: String?
    let transportType: TransportType
    let route: [CodableCoordinate]
    let contextLabel: String
    let notes: String
}

private enum TripPlaybackBuilder {
    nonisolated static func make(items: [TripPlaybackItemSnapshot]) -> DayRoutePlayback {
        let inputs: [DayRoutePlaybackInput] = items.compactMap { item in
            guard !Task.isCancelled else { return nil }
            switch item.kind {
            case .stop:
                guard let coordinate = item.coordinate, coordinate.isRenderableMapCoordinate else { return nil }
                return DayRoutePlaybackInput(
                    kind: .stop(
                        coordinate: coordinate,
                        startTime: item.startTime,
                        endTime: item.endTime,
                        symbolName: item.symbolName,
                        colorHex: item.colorHex
                    ),
                    startTime: item.startTime,
                    contextLabel: item.contextLabel,
                    contextDetail: item.notes.nilIfEmpty
                )
            case .transport:
                let route = item.route.filter {
                    let coordinate = CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
                    return coordinate.isRenderableMapCoordinate
                }
                guard route.count >= 2 else { return nil }
                let coordinates = route.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                var distance: CLLocationDistance = 0
                for index in 1..<coordinates.count {
                    distance += CLLocation(latitude: coordinates[index - 1].latitude, longitude: coordinates[index - 1].longitude)
                        .distance(from: CLLocation(latitude: coordinates[index].latitude, longitude: coordinates[index].longitude))
                }
                let duration = max(item.endTime.timeIntervalSince(item.startTime), 1)
                let pathPoints = route.map {
                    TransportPathPoint(
                        coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon),
                        timestamp: $0.timestamp,
                        isSyntheticPadding: $0.isSyntheticPadding == true
                    )
                }
                let transport = Transport(
                    id: item.id,
                    startTime: item.startTime,
                    endTime: item.endTime,
                    startLocation: "",
                    endLocation: "",
                    type: item.transportType,
                    distance: distance,
                    averageSpeed: distance / duration,
                    points: coordinates,
                    pathPoints: pathPoints
                )
                return DayRoutePlaybackInput(
                    kind: .transport(transport),
                    startTime: item.startTime,
                    contextLabel: item.contextLabel,
                    contextDetail: item.notes.nilIfEmpty
                )
            }
        }
        return DayRoutePlayback.make(inputs: inputs)
    }
}

/// A stop cluster without the selection-dependent representative, which the
/// view resolves cheaply per body.
private struct TripDetailStopBucket: Sendable {
    let id: String
    let weightedCoordinate: CLLocationCoordinate2D
    let totalDuration: TimeInterval
    let representativeID: UUID
    let itemIDs: Set<UUID>
    let photoAssetIDs: [String]
}

/// Map geometry of the trip detail map, computed off the main thread.
private struct TripDetailMapModel: Sendable {
    var mapRoutes = BrowseRouteBatch.empty
    var routeSegments: [TripMapRouteSegment] = []
    var transportMarkers: [TripTransportMapMarkerData] = []
    var stopBuckets: [TripDetailStopBucket] = []
    var mapCoordinates: [CLLocationCoordinate2D] = []
    var coordinatesByItemID: [UUID: [CLLocationCoordinate2D]] = [:]
    var hasStopItemsWithCoordinates = false
    /// Timeline rows of the detail sheet: item IDs per day in display order,
    /// recorded route distances and travel direction.
    var dayItemIDs: [UUID: [UUID]] = [:]
    var transportDistanceByItemID: [UUID: Double] = [:]
    var travelsWestByItemID: [UUID: Bool] = [:]

    static func build(
        items: [TripDetailItemValue],
        cities: [TripCardMapInput.City],
        homeCity: TripHomeCitySnapshot?,
        transportRoutes: [UUID: [CodableCoordinate]]
    ) -> TripDetailMapModel {
        var model = TripDetailMapModel()
        // Each source route is segmented and smoothed once.
        var segmentsBySource: [UUID: [TripMapRouteSegment]] = [:]
        func segments(for sourceID: UUID) -> [TripMapRouteSegment] {
            if let cached = segmentsBySource[sourceID] { return cached }
            let typeRaw = items.first { $0.sourceTransportRecordID == sourceID }?.transportTypeRaw
            let made = TripMapRouteSegment.make(sourceID: sourceID, points: transportRoutes[sourceID] ?? [], typeRaw: typeRaw)
            segmentsBySource[sourceID] = made
            return made
        }
        model.routeSegments = items.compactMap(\.sourceTransportRecordID).flatMap { segments(for: $0) }
        model.transportMarkers = items.compactMap { item in
            guard item.kindRaw == TripItemKind.transport.rawValue,
                  let sourceID = item.sourceTransportRecordID,
                  let points = transportRoutes[sourceID], points.count > 1 else { return nil }
            let displayedCoordinates = segments(for: sourceID)
                .flatMap(\.coordinates)
                .filter(\.isRenderableMapCoordinate)
            guard let midpoint = displayedCoordinates.distanceMidpoint else { return nil }
            let icon = TransportType(rawValue: item.transportTypeRaw ?? "")?.icon ?? "arrow.triangle.swap"
            return TripTransportMapMarkerData(
                itemID: item.id,
                coordinate: midpoint,
                coordinates: displayedCoordinates,
                icon: icon,
                travelsWest: displayedCoordinates.travelsWest
            )
        }

        func duration(_ item: TripDetailItemValue) -> TimeInterval {
            guard let start = item.startTime, let end = item.endTime else { return 0 }
            return max(0, end.timeIntervalSince(start))
        }
        struct Bucket {
            var weightedLatitude: Double
            var weightedLongitude: Double
            var totalWeight: TimeInterval
            var totalDuration: TimeInterval
            var representative: TripDetailItemValue
            var items: [TripDetailItemValue]
        }
        let stopItems = items.filter {
            $0.kindRaw == TripItemKind.stop.rawValue && $0.latitude != nil && $0.longitude != nil
        }
        model.hasStopItemsWithCoordinates = !stopItems.isEmpty
        var buckets: [String: Bucket] = [:]
        var orderedKeys: [String] = []
        for item in stopItems {
            guard let latitude = item.latitude, let longitude = item.longitude else { continue }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            guard coordinate.isRenderableMapCoordinate else { continue }
            let key = item.placeID.map { "place:\($0.uuidString)" }
                ?? String(format: "coord:%.5f,%.5f", latitude, longitude)
            let itemDuration = duration(item)
            let weight = max(itemDuration, 1)
            if var bucket = buckets[key] {
                bucket.weightedLatitude += latitude * weight
                bucket.weightedLongitude += longitude * weight
                bucket.totalWeight += weight
                bucket.totalDuration += itemDuration
                bucket.items.append(item)
                if itemDuration > duration(bucket.representative) {
                    bucket.representative = item
                }
                buckets[key] = bucket
            } else {
                orderedKeys.append(key)
                buckets[key] = Bucket(
                    weightedLatitude: latitude * weight,
                    weightedLongitude: longitude * weight,
                    totalWeight: weight,
                    totalDuration: itemDuration,
                    representative: item,
                    items: [item]
                )
            }
        }
        model.stopBuckets = orderedKeys.compactMap { key in
            guard let bucket = buckets[key] else { return nil }
            let divisor = max(bucket.totalWeight, 1)
            return TripDetailStopBucket(
                id: key,
                weightedCoordinate: CLLocationCoordinate2D(
                    latitude: bucket.weightedLatitude / divisor,
                    longitude: bucket.weightedLongitude / divisor
                ),
                totalDuration: bucket.totalDuration,
                representativeID: bucket.representative.id,
                itemIDs: Set(bucket.items.map(\.id)),
                photoAssetIDs: bucket.items
                    .sorted { ($0.startTime ?? .distantPast) > ($1.startTime ?? .distantPast) }
                    .first(where: { !$0.photoAssetIDs.isEmpty })?
                    .photoAssetIDs ?? []
            )
        }

        let allCityCoordinates = cities.compactMap { city -> CLLocationCoordinate2D? in
            guard let latitude = city.latitude, let longitude = city.longitude else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
        }
        let awayCityCoordinates = cities.compactMap { city -> CLLocationCoordinate2D? in
            guard let latitude = city.latitude, let longitude = city.longitude else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            guard CLLocationCoordinate2DIsValid(coordinate),
                  !tripCityMatchesHome(cityName: city.cityName, countryCode: city.countryCode, homeCity: homeCity) else { return nil }
            return coordinate
        }
        let allItemCoordinates = items.compactMap { item -> CLLocationCoordinate2D? in
            guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
        }
        let awayItemCoordinates = items.compactMap { item -> CLLocationCoordinate2D? in
            guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            guard CLLocationCoordinate2DIsValid(coordinate),
                  !tripCityMatchesHome(cityName: item.cityName, countryCode: item.countryCode, homeCity: homeCity) else { return nil }
            return coordinate
        }
        let routeCoordinates = model.routeSegments.flatMap(\.coordinates)
        let awayCoordinates = awayCityCoordinates + awayItemCoordinates
        let inCityFallbackCoordinates = !allItemCoordinates.isEmpty ? allItemCoordinates : allCityCoordinates
        model.mapCoordinates = !awayCoordinates.isEmpty
            ? awayCoordinates
            : (!inCityFallbackCoordinates.isEmpty ? inCityFallbackCoordinates : routeCoordinates)

        for item in items where model.coordinatesByItemID[item.id] == nil {
            if item.kindRaw == TripItemKind.transport.rawValue,
               let sourceID = item.sourceTransportRecordID,
               transportRoutes[sourceID] != nil {
                model.coordinatesByItemID[item.id] = segments(for: sourceID)
                    .flatMap(\.coordinates).filter(\.isRenderableMapCoordinate)
            } else if let latitude = item.latitude, let longitude = item.longitude {
                let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                model.coordinatesByItemID[item.id] = CLLocationCoordinate2DIsValid(coordinate) ? [coordinate] : []
            } else {
                model.coordinatesByItemID[item.id] = []
            }
        }

        for item in items {
            model.dayItemIDs[item.tripDayID, default: []].append(item.id)
            guard let sourceID = item.sourceTransportRecordID,
                  let points = transportRoutes[sourceID] else { continue }
            model.travelsWestByItemID[item.id] = points
                .map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                .filter(\.isRenderableMapCoordinate)
                .travelsWest
            guard item.kindRaw == TripItemKind.transport.rawValue else { continue }
            let locations = points.compactMap { point -> CLLocation? in
                guard point.lat.isFinite, point.lon.isFinite else { return nil }
                let coordinate = CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
                guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
                return CLLocation(latitude: point.lat, longitude: point.lon)
            }
            guard locations.count > 1 else { continue }
            model.transportDistanceByItemID[item.id] = zip(locations, locations.dropFirst()).reduce(0) { partial, pair in
                partial + pair.0.distance(from: pair.1)
            }
        }
        model.mapRoutes = BrowseRouteBatch(model.routeSegments, coordinates: \.coordinates, dashed: \.isDashed)
        return model
    }
}

struct TripDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var photoService = PhotoService.shared
    let trip: Trip
    var showsLifecycleActions = true
    let onClose: () -> Void
    @Query private var homeCities: [HomeCity]
    @Query private var allDays: [TripDay]
    @Query private var allCities: [TripDayCity]
    @Query private var allItems: [TripItem]
    @State private var showingSheet = false
    @State private var detailDetent: PresentationDetent = .medium
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var selectedTimelineItemID: UUID?
    @State private var transportRoutes: [UUID: [CodableCoordinate]] = [:]
    @State private var activityStyles: [TripActivityStyle] = []
    @State private var mapViewportSize: CGSize = .zero
    @State private var actualItems: [TripItem] = []
    @State private var visibleTimelineItemIDs = Set<UUID>()
    @State private var renderedCameraCoordinateKey = ""
    @State private var visibleMapUpdateTask: Task<Void, Never>?
    @State private var recordRefreshVersion = 0
    @State private var mapRequestedTimelineItemID: UUID?
    /// Row order is fetched in a background context; the dictionaries resolve
    /// IDs to the live query objects once per change.
    @State private var rowIndex = TripDetailRowIndex()
    @State private var isRowIndexLoaded = false
    @State private var dayObjects: [UUID: TripDay] = [:]
    @State private var cityObjects: [UUID: TripDayCity] = [:]
    @State private var itemObjects: [UUID: TripItem] = [:]
    @State private var rowSaveRevision = 0
    /// Map geometry derived off the main thread from the displayed items.
    @State private var mapModel = TripDetailMapModel()
    @State private var displayedItemIDs: [UUID] = []
    @State private var displayedItemsByID: [UUID: TripItem] = [:]
    @State private var mapModelGeneration = 0
    @State private var cameraFitGeneration = 0
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var appliedMapModelRevision = 0
    /// Transport icons mid-way along the on-screen part of each route,
    /// computed off the main thread after each camera move.
    @State private var visibleTransportMidpoints: [UUID: CLLocationCoordinate2D] = [:]
    /// Transport icons hidden because they touch a same-type icon on screen.
    @State private var mergedTransportMarkerIDs: Set<UUID> = []
    @State private var tripPlayback = DayRoutePlayback.empty
    @State private var tripPlaybackFrameIndex = 0
    @State private var requestedTripPlaybackFrameIndex = 0
    @State private var tripPlaybackHighlightedRoutes = BrowseRouteBatch.empty
    @State private var tripPlaybackRevision = 0
    @State private var isTripPlaybackPaused = false
    @State private var tripPlaybackWasPlayingBeforeVideoExport = false
    @State private var isTripPlaybackScrubbing = false
    @State private var isTripPlaybackCoveredByUI = false
    @State private var isTouchingTripPlaybackMap = false
    @State private var isTripPlaybackCameraTransitioning = false
    @State private var tripPlaybackCameraTransitionTask: Task<Void, Never>?
    @State private var tripPlaybackCameraTransitionID: UUID?
    @State private var tripPlaybackFramedRouteIndex: Int?
    @State private var tripPlaybackFramedStopIndex: Int?
    @State private var tripPlaybackTransportFollowRegion: MKCoordinateRegion?
    @State private var tripPlaybackStopFollowRegion: MKCoordinateRegion?
    @State private var tripPlaybackControlSize: CGSize = .zero
    @State private var isPreparingTripPlayback = false
    @State private var tripPlaybackPreparationTask: Task<Void, Never>?
    @State private var tripPlaybackScrubFrameTask: Task<Void, Never>?
    @StateObject private var tripPlaybackScrubGate = TimelinePlaybackScrubGate()
    @State private var tripPlaybackDefersDataRefresh = false
    @State private var detailDetentBeforeTripPlayback: PresentationDetent?
    @State private var cameraPositionBeforeTripPlayback: MapCameraPosition?
    @AppStorage("transportRouteAnimationFollowEnabled") private var followsTripPlayback = false
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    private func liveRow<Model: PersistentModel>(_ object: Model?) -> Model? {
        guard let object, object.modelContext != nil else { return nil }
        return object
    }
    /// Recorded items are unsaved copies (no context); stored planned items
    /// must still be live.
    private func displayedItem(_ id: UUID) -> TripItem? {
        guard let item = displayedItemsByID[id] else { return nil }
        return trip.state != .planned || item.modelContext != nil ? item : nil
    }
    private var days: [TripDay] { rowIndex.dayIDs.compactMap { liveRow(dayObjects[$0]) } }
    private var cities: [TripDayCity] { rowIndex.cityIDs.compactMap { liveRow(cityObjects[$0]) } }
    private var items: [TripItem] { rowIndex.itemIDs.compactMap { liveRow(itemObjects[$0]) } }
    private var displayedItems: [TripItem] { trip.state != .planned ? actualItems : items }

    private var hasPlayableTripRoute: Bool {
        trip.state != .planned && mapModel.routeSegments.contains { $0.coordinates.count >= 2 }
    }

    private var canAdvanceTripPlayback: Bool {
        !tripPlayback.frames.isEmpty &&
            !isTripPlaybackPaused &&
            !isTripPlaybackScrubbing &&
            !tripPlaybackScrubGate.isActive &&
            !isTripPlaybackCoveredByUI &&
            !isTouchingTripPlaybackMap &&
            !isTripPlaybackCameraTransitioning &&
            scenePhase == .active
    }

    private var tripPlaybackProgress: Binding<Double> {
        Binding(
            get: {
                TimelinePlaybackScrubPipeline.progress(
                    frameIndex: tripPlaybackFrameIndex,
                    frameCount: tripPlayback.frames.count
                )
            },
            set: { value in
                TimelinePlaybackScrubPipeline.seek(
                    to: value,
                    frameCount: tripPlayback.frames.count,
                    task: &tripPlaybackScrubFrameTask
                ) { index in
                    await setTripPlaybackFrame(index, framesSegmentCamera: false)
                }
            }
        )
    }

    private var rowIndexKey: TripDetailRowIndexKey {
        TripDetailRowIndexKey(
            dayCount: allDays.count,
            cityCount: allCities.count,
            itemCount: allItems.count,
            saveRevision: rowSaveRevision
        )
    }

    /// Saves to the trip store from any context rebuild the row index.
    private var tripStoreDidSave: Publishers.ReceiveOn<Publishers.Filter<NotificationCenter.Publisher>, RunLoop> {
        let container = context.container
        return NotificationCenter.default.publisher(for: ModelContext.didSave)
            .filter { ($0.object as? ModelContext)?.container === container }
            .receive(on: RunLoop.main)
    }

    @MainActor
    private func rebuildRowIndex() async {
        let container = context.container
        let tripID = trip.id
        let index = await Task.detached(priority: .userInitiated) {
            TripDetailRowIndex.build(container: container, tripID: tripID)
        }.value
        guard !Task.isCancelled else { return }
        let dayIDs = Set(index.dayIDs)
        dayObjects = Dictionary(
            allDays.filter { dayIDs.contains($0.id) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        cityObjects = Dictionary(
            allCities.filter { dayIDs.contains($0.tripDayID) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        itemObjects = Dictionary(
            allItems.filter { dayIDs.contains($0.tripDayID) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        rowIndex = index
        isRowIndexLoaded = true
        await rebuildMapModel()
    }

    /// Copies the displayed items once and derives clusters, routes, markers
    /// and camera coordinates off the main thread.
    @MainActor
    private func rebuildMapModel() async {
        mapModelGeneration &+= 1
        let generation = mapModelGeneration
        let displayed = displayedItems
        let values = displayed.map(TripDetailItemValue.init)
        let cityValues = cities.map(TripCardMapInput.City.init)
        let home = homeCities.first.map(TripHomeCitySnapshot.init)
        let routes = transportRoutes
        let model = await Task.detached(priority: .userInitiated) {
            TripDetailMapModel.build(items: values, cities: cityValues, homeCity: home, transportRoutes: routes)
        }.value
        guard generation == mapModelGeneration else { return }
        displayedItemIDs = displayed.map(\.id)
        displayedItemsByID = Dictionary(displayed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        mapModel = model
        appliedMapModelRevision &+= 1
    }

    private var visibleTransportMidpointKey: String {
        guard let region = mapVisibleRegion else { return "\(appliedMapModelRevision)#none" }
        return String(
            format: "%ld#%.5f,%.5f,%.5f,%.5f#%.0f",
            appliedMapModelRevision,
            region.center.latitude, region.center.longitude, region.span.latitudeDelta, region.span.longitudeDelta,
            mapViewportSize.width
        )
    }

    /// Moves each transport icon to the middle of the visible part of its
    /// route and merges touching same-type icons, off the main thread.
    @MainActor
    private func refreshVisibleTransportMidpoints() async {
        guard let region = mapVisibleRegion else { return }
        let routes = mapModel.transportMarkers.map { (id: $0.id, coordinates: $0.coordinates, midpoint: $0.coordinate, icon: $0.icon) }
        let viewWidth = mapViewportSize.width
        let diameter = RouteTransportMarker.diameter
        let result = await Task.detached(priority: .userInitiated) {
            var midpoints: [UUID: CLLocationCoordinate2D] = [:]
            for route in routes {
                midpoints[route.id] = route.coordinates.visibleDistanceMidpoint(in: region)
            }
            let kept = MapTransportIconMerge.keptIndices(
                coordinates: routes.map { midpoints[$0.id] ?? $0.midpoint },
                types: routes.map(\.icon),
                region: region,
                viewWidth: viewWidth,
                diameter: diameter
            )
            let keptIDs = Set(kept.map { routes[$0].id })
            return (midpoints: midpoints, merged: Set(routes.map(\.id)).subtracting(keptIDs))
        }.value
        guard !Task.isCancelled else { return }
        visibleTransportMidpoints = result.midpoints
        mergedTransportMarkerIDs = result.merged
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var mapDivision: DisplayFoldDivision?

    private var usesSidebarLayout: Bool {
        mapDivision != nil || horizontalSizeClass == .regular || verticalSizeClass == .compact
    }

    private var sidebarWidth: CGFloat {
        if !tripPlayback.frames.isEmpty { return 260 }
        let windowWidth = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: { $0.isKeyWindow })?
            .bounds.width ?? 0
        guard windowWidth > 0 else { return 340 }
        return min(360, max(300, windowWidth * 0.38))
    }

    private var detailSheetPresentation: Binding<Bool> {
        Binding(
            get: { showingSheet && !usesSidebarLayout },
            set: { isPresented in
                // An adaptive sheet is dismissed automatically when rotating
                // into the landscape sidebar. That is a layout transition,
                // not a request to discard the already-loaded detail content.
                if isPresented { showingSheet = true }
            }
        )
    }

    @MapContentBuilder
    private var tripMapContent: some MapContent {
        if tripPlayback.frames.isEmpty && !mapModel.hasStopItemsWithCoordinates {
            ForEach(cities) { city in
                if let latitude = city.latitude, let longitude = city.longitude {
                    Marker(
                        city.cityName,
                        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                    )
                    .tint(trip.state == .planned ? .blue : .orange)
                }
            }
        }

        if tripPlayback.frames.isEmpty {
            ForEach(mapModel.transportMarkers) { marker in
                if !mergedTransportMarkerIDs.contains(marker.id) || selectedTimelineItemID == marker.itemID {
                    Annotation("", coordinate: visibleTransportMidpoints[marker.id] ?? marker.coordinate) {
                        RouteTransportMarker(icon: marker.icon, travelsWest: marker.travelsWest)
                            .mapAnnotationLayer(MapAnnotationLayer.transport)
                    }
                }
            }
            ForEach(aggregatedStopItems) { group in
                Annotation("", coordinate: group.coordinate) {
                    Button {
                        selectedTimelineItemID = group.representative.id
                        mapRequestedTimelineItemID = group.representative.id
                    } label: {
                        TripFootprintMapMarker(
                            icon: activityStyle(for: group.representative)?.icon ?? FootprintIconDefaults.map,
                            tint: activityStyle(for: group.representative).flatMap { Color(hex: $0.colorHex) } ?? Color.dfkAccent,
                            duration: group.totalDuration,
                            photoAssetIDs: group.photoAssetIDs,
                            isSelected: selectedTimelineItemID.map(group.itemIDs.contains) ?? false
                        )
                    }
                    .buttonStyle(.plain)
                    .mapAnnotationLayer(MapAnnotationLayer.footprint)
                }
            }
        } else if let playbackOverlay = tripPlaybackOverlay {
            ForEach(playbackOverlay.visibleStopMarkers) { marker in
                Annotation("", coordinate: marker.coordinate, anchor: .bottom) {
                    TripFootprintMapMarker(
                        icon: marker.symbolName,
                        tint: marker.colorHex.flatMap { Color(hex: $0) } ?? .dfkAccent,
                        duration: marker.duration,
                        photoAssetIDs: [],
                        isSelected: false
                    )
                    .mapAnnotationLayer(MapAnnotationLayer.footprint)
                }
            }
        }

        if let playbackOverlay = tripPlaybackOverlay,
           !tripPlaybackCentersMarkerOnScreen,
           !playbackOverlay.isMarkerHidden {
            Annotation("", coordinate: playbackOverlay.coordinate) {
                DFKMapPlaybackMarker(playbackOverlay: playbackOverlay)
                    .mapAnnotationLayer(MapAnnotationLayer.animatedTransport)
            }
        }
    }

    var body: some View {
        let layout = DisplayFoldDivision.layout(for: mapDivision)
        return layout {
            if usesSidebarLayout {
                Group {
                    if showingSheet {
                        tripDetailSheet
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: mapDivision?.stacksVertically == true ? nil : (mapDivision?.leadingExtent ?? sidebarWidth),
                       height: mapDivision?.stacksVertically == true ? mapDivision?.leadingExtent : nil)
                Divider()
            }

            GeometryReader { detailViewport in
                ZStack(alignment: .bottom) {
                Map(position: $cameraPosition.onUserMapMove {
                    if !tripPlayback.frames.isEmpty, followsTripPlayback { disableTripPlaybackFollow() }
                }) {
                    BrowseMapRoutes(routes: tripPlayback.frames.isEmpty ? mapModel.mapRoutes : tripPlayback.mapRoutes,
                                    highlighted: tripPlaybackHighlightedRoutes, playing: !tripPlayback.frames.isEmpty)
                    tripMapContent
        }
        .browseMapStyle(
            elevation: tripPlayback.frames.isEmpty ? .realistic : .flat
        )
        .onMapCameraChange(frequency: .continuous) { context in
            if tripPlayback.frames.isEmpty || isTouchingTripPlaybackMap {
                mapVisibleRegion = context.region
            }
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            if tripPlayback.frames.isEmpty ||
                isTouchingTripPlaybackMap ||
                isTripPlaybackCameraTransitioning {
                mapVisibleRegion = context.region
            }
        }
        .background {
            if !tripPlayback.frames.isEmpty {
                RouteMapNativeGestureObserver(
                    onInteractionChanged: { _, _ in },
                    onTouchChanged: tripPlaybackMapTouchChanged
                )
            }
        }
        .task(id: visibleTransportMidpointKey) {
            await refreshVisibleTransportMidpoints()
        }
        .overlay {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        mapViewportSize = proxy.size
                        if tripPlayback.frames.isEmpty { fitCamera(to: mapCoordinates) }
                    }
                    .onChange(of: proxy.size) { _, size in
                        mapViewportSize = size
                        if tripPlayback.frames.isEmpty { fitCamera(to: mapCoordinates) }
                    }
            }
            .allowsHitTesting(false)
        }
        .overlay {
            if tripPlaybackCentersMarkerOnScreen,
               let playbackOverlay = tripPlaybackOverlay,
               !playbackOverlay.isMarkerHidden {
                DFKMapPlaybackMarker(playbackOverlay: playbackOverlay)
                    .offset(y: playbackOverlay.isStop ? -20 : 0)
                    .allowsHitTesting(false)
            }
        }

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .tripCloseButtonStyle()
                    .padding(.leading, 16)
                    .padding(
                        .top,
                        max(detailViewport.safeAreaInsets.top, currentTopSafeAreaInset) + 8
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .zIndex(20)

                    if !tripPlayback.frames.isEmpty {
                        tripPlaybackControls
                            .background {
                                GeometryReader { controlGeometry in
                                    Color.clear
                                        .onAppear { tripPlaybackControlSize = controlGeometry.size }
                                        .onChange(of: controlGeometry.size) { _, size in
                                            tripPlaybackControlSize = size
                                        }
                                }
                            }
                            .padding(.leading, 24)
                            .padding(
                                .trailing,
                                usesSidebarLayout
                                    ? max(24, currentTrailingSafeAreaInset + 12)
                                    : 24
                            )
                            .padding(
                                .bottom,
                                usesSidebarLayout
                                    ? 0
                                    : collapsedTimelineDetentHeight + currentBottomSafeAreaInset + 14
                            )
                            .frame(
                                maxWidth: .infinity,
                                maxHeight: .infinity,
                                alignment: usesSidebarLayout ? .trailing : .bottom
                            )
                            .zIndex(30)

                    }
                }
            }
            .ignoresSafeArea()
        }
        .onGeometryChange(for: DisplayFoldDivision?.self) { DisplayFoldDivision($0) } action: { mapDivision = $0 }
        .background {
            DFKEdgeDismissGesture(onDismiss: onClose)
        }
        .onAppear {
            fitCamera(to: mapCoordinates)
        }
        .task(id: "\(tripPlaybackRevision)-\(canAdvanceTripPlayback)") {
            await TimelinePlaybackAdvancePipeline.run(
                frameCount: { tripPlayback.frames.count },
                frameInterval: { tripPlayback.frameInterval },
                endPause: { tripPlayback.endPause },
                frameIndex: { tripPlaybackFrameIndex },
                canAdvance: { canAdvanceTripPlayback },
                resetLoopState: {
                    tripPlaybackFramedRouteIndex = nil
                    tripPlaybackFramedStopIndex = nil
                },
                applyFrame: { index in
                    await setTripPlaybackFrame(index)
                }
            )
        }
        .onChange(of: scenePhase) { _, phase in
            handleTripPlaybackScenePhase(phase)
        }
        .onChange(of: selectedTimelineItemID) { _, selectedID in
            guard usesSidebarLayout || detailDetent != .large else { return }
            guard let selectedID, let item = displayedItem(selectedID) else { return }
            if let sourceID = item.sourceTransportRecordID, let route = transportRoutes[sourceID] {
                fitCamera(to: route.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
            } else if let latitude = item.latitude, let longitude = item.longitude {
                fitCamera(to: [CLLocationCoordinate2D(latitude: latitude, longitude: longitude)])
            }
        }
        .onChange(of: usesSidebarLayout, initial: true) { _, isSidebar in
            if !isSidebar, !tripPlayback.frames.isEmpty {
                detailDetent = .height(collapsedTimelineDetentHeight)
            }
        }
        .onChange(of: detailDetent) { _, _ in
            if !tripPlayback.frames.isEmpty {
                if !usesSidebarLayout, detailDetent != .height(collapsedTimelineDetentHeight) {
                    detailDetentBeforeTripPlayback = nil
                    stopTripPlayback()
                }
                return
            }
            guard usesSidebarLayout || detailDetent != .large else { return }
            if let selectedID = selectedTimelineItemID,
               let item = displayedItem(selectedID) {
                if let sourceID = item.sourceTransportRecordID, let route = transportRoutes[sourceID] {
                    fitCamera(to: route.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                } else if let latitude = item.latitude, let longitude = item.longitude {
                    fitCamera(to: [CLLocationCoordinate2D(latitude: latitude, longitude: longitude)])
                }
            } else {
                fitCamera(to: mapCoordinates)
            }
        }
        .onChange(of: visibleTimelineItemIDs) { _, itemIDs in
            guard !itemIDs.isEmpty, detailDetent == .medium else { return }
            selectedTimelineItemID = nil
            visibleMapUpdateTask?.cancel()
            let targetItemIDs = itemIDs
            let model = mapModel
            let orderedIDs = displayedItemIDs
            visibleMapUpdateTask = Task { @MainActor in
                guard !Task.isCancelled, selectedTimelineItemID == nil else { return }
                // Coordinate collection and the sorted key run off the main thread.
                let visible = await Task.detached(priority: .userInitiated) {
                    let coordinates = orderedIDs.filter { targetItemIDs.contains($0) }
                        .flatMap { model.coordinatesByItemID[$0] ?? [] }
                    let key = coordinates
                        .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
                        .sorted()
                        .joined(separator: "|")
                    return (coordinates: coordinates, key: key)
                }.value
                guard !Task.isCancelled, selectedTimelineItemID == nil else { return }
                let coordinates = visible.coordinates
                guard !coordinates.isEmpty else { return }
                let coordinateKey = visible.key
                guard coordinateKey != renderedCameraCoordinateKey else { return }
                renderedCameraCoordinateKey = coordinateKey
                fitCamera(to: coordinates)
            }
        }
        .task(id: rowIndexKey) { await rebuildRowIndex() }
        .onReceive(tripStoreDidSave) { _ in rowSaveRevision &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: TransportRouteCompletion.didChange)) { _ in
            Task { await rebuildMapModel() }
        }
        .task(id: "\(rowIndex.daySignature)#\(recordRefreshVersion)#\(isRowIndexLoaded)#photos:\(photoService.authorizationStatus.rawValue):\(photoService.identifierResolutionRevision)") {
            guard isRowIndexLoaded else { return }
            if !tripPlayback.frames.isEmpty {
                tripPlaybackDefersDataRefresh = true
                return
            }
            if trip.state != .planned {
                let requests = rowIndex.actualDayRequests
                let snapshots = await TripScanManager.shared.actualItems(
                    for: requests,
                    includingHomeCity: trip.originRaw == TripOrigin.manual.rawValue
                )
                // Reuse the footprint photo recovery path here instead of
                // waiting for FootprintDetailView to trigger photo linking.
                // Every Photos query and its time/location matching run off main.
                var displayableAssetIDs: [[String]] = []
                displayableAssetIDs.reserveCapacity(snapshots.count)
                for snapshot in snapshots {
                    let resolved: [String]
                    if snapshot.kind == .stop,
                       let latitude = snapshot.latitude,
                       let longitude = snapshot.longitude {
                        resolved = await photoService.displayableAssetIDs(
                            storedAssetIDs: snapshot.photoAssetIDs,
                            startTime: snapshot.startTime,
                            endTime: snapshot.endTime,
                            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                        )
                    } else {
                        resolved = await photoService.displayableAssetIDsAsync(snapshot.photoAssetIDs)
                    }
                    displayableAssetIDs.append(resolved)
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled else { return }
                actualItems = snapshots.enumerated().map { index, snapshot in
                    let item = TripItem(tripDayID: snapshot.dayID, kind: snapshot.kind, orderIndex: index)
                    item.countryCode = snapshot.countryCode; item.countryName = snapshot.countryName; item.cityName = snapshot.cityName
                    item.placeID = snapshot.placeID; item.placeName = snapshot.placeName; item.address = snapshot.address
                    item.latitude = snapshot.latitude; item.longitude = snapshot.longitude
                    item.startTime = snapshot.startTime; item.endTime = snapshot.endTime; item.activityTypeValue = snapshot.activityTypeValue
                    item.transportTypeRaw = snapshot.transportTypeRaw; item.startLocationName = snapshot.startLocationName; item.endLocationName = snapshot.endLocationName
                    item.notes = snapshot.notes; item.sourceFootprintID = snapshot.sourceFootprintID; item.sourceTransportRecordID = snapshot.sourceTransportRecordID
                    item.planStatusRaw = "actual"
                    item.actualPhotoAssetIDs = displayableAssetIDs[index]
                    return item
                }
            }
            let ids = Set(displayedItems.compactMap(\.sourceTransportRecordID))
            async let loadedRoutes = TripScanManager.shared.transportRoutes(for: ids)
            async let loadedStyles = TripScanManager.shared.activityStyles()
            transportRoutes = await loadedRoutes
            activityStyles = await loadedStyles
            await rebuildMapModel()
            fitCamera(to: mapCoordinates)
            showingSheet = true
        }
        .sheet(isPresented: detailSheetPresentation) {
            tripDetailSheet
            .presentationDetents(
                [.height(collapsedTimelineDetentHeight), .medium, .large],
                selection: $detailDetent
            )
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
            .presentationBackgroundInteraction(.enabled)
            .interactiveDismissDisabled()
        }
        .onDisappear {
            visibleMapUpdateTask?.cancel()
            tripPlaybackPreparationTask?.cancel()
            tripPlaybackScrubFrameTask?.cancel()
            tripPlaybackCameraTransitionTask?.cancel()
        }
    }

    private var tripDetailSheet: some View {
        TripDetailSheet(
            trip: trip,
            days: days,
            cities: cities,
            items: displayedItems,
            transportRoutes: transportRoutes,
            itemLayout: mapModel,
            itemsByID: displayedItemsByID,
            showsLifecycleActions: showsLifecycleActions,
            detent: $detailDetent,
            selectedTimelineItemID: $selectedTimelineItemID,
            mapRequestedTimelineItemID: $mapRequestedTimelineItemID,
            visibleTimelineItemIDsChanged: { visibleTimelineItemIDs = $0 },
            onRecordChanged: { recordRefreshVersion &+= 1 },
            onPresentationChanged: { isCovered in
                isTripPlaybackCoveredByUI = isCovered
                if isCovered {
                    tripPlaybackCameraTransitionTask?.cancel()
                    tripPlaybackCameraTransitionTask = nil
                    tripPlaybackCameraTransitionID = nil
                    isTripPlaybackCameraTransitioning = false
                }
            },
            canPlay: hasPlayableTripRoute && tripPlayback.frames.isEmpty,
            isPreparingPlayback: isPreparingTripPlayback,
            onPlay: startTripPlayback,
            collapsesAtCompactDetent: !usesSidebarLayout
        )
    }

    private var currentTopSafeAreaInset: CGFloat {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow.safeAreaInsets.top
            }
        }
        return 0
    }

    private var currentBottomSafeAreaInset: CGFloat {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow.safeAreaInsets.bottom
            }
        }
        return 0
    }

    private var currentTrailingSafeAreaInset: CGFloat {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow.safeAreaInsets.right
            }
        }
        return 0
    }

    private var mapCoordinates: [CLLocationCoordinate2D] { mapModel.mapCoordinates }

    private var aggregatedStopItems: [TripAggregatedStop] {
        mapModel.stopBuckets.compactMap { bucket in
            let selected = selectedTimelineItemID.flatMap { selectedID in
                bucket.itemIDs.contains(selectedID) ? displayedItem(selectedID) : nil
            }
            guard let representative = selected ?? displayedItem(bucket.representativeID) else { return nil }
            let coordinate: CLLocationCoordinate2D
            if selectedTimelineItemID == representative.id,
               let latitude = representative.latitude,
               let longitude = representative.longitude {
                coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            } else {
                coordinate = bucket.weightedCoordinate
            }
            return TripAggregatedStop(
                id: bucket.id,
                coordinate: coordinate,
                totalDuration: bucket.totalDuration,
                representative: representative,
                itemIDs: bucket.itemIDs,
                photoAssetIDs: bucket.photoAssetIDs
            )
        }
    }

    private func activityStyle(for item: TripItem) -> TripActivityStyle? {
        guard let value = item.activityTypeValue else { return nil }
        return activityStyles.first { $0.id == value || $0.name == value }
    }

    private var currentTripPlaybackFrame: DayRoutePlaybackFrame? {
        guard tripPlayback.frames.indices.contains(tripPlaybackFrameIndex) else { return nil }
        return tripPlayback.frames[tripPlaybackFrameIndex]
    }

    private var tripPlaybackCentersMarkerOnScreen: Bool {
        followsTripPlayback && !isTouchingTripPlaybackMap
    }

    private var tripPlaybackOverlay: DFKMapPlaybackOverlay? {
        guard let frame = currentTripPlaybackFrame else { return nil }
        return DFKMapPlaybackOverlay(
            coordinate: frame.coordinate,
            symbolName: frame.symbolName,
            timeText: tripPlaybackTimeText,
            markerColor: frame.isStop
                ? (frame.activityColorHex.flatMap { Color(hex: $0) } ?? .dfkAccent)
                : .dfkAccent,
            isStop: frame.isStop,
            isMarkerHidden: frame.isStop && isTripPlaybackCameraTransitioning,
            travelsWest: frame.travelsWest,
            highlightedRoutes: tripPlaybackHighlightedRoutes,
            stopMarkers: tripPlayback.stopMarkers,
            revealedStopCount: frame.completedStopCount
        )
    }

    private func startTripPlayback() {
        guard hasPlayableTripRoute, !isPreparingTripPlayback else { return }
        tripPlaybackPreparationTask?.cancel()
        var stylesByValue: [String: TripActivityStyle] = [:]
        for style in activityStyles {
            stylesByValue[style.id] = style
            stylesByValue[style.name] = style
        }
        let dayLabels = Dictionary(
            uniqueKeysWithValues: days.enumerated().map { index, day in
                (day.id, "第\(index + 1)天")
            }
        )
        let snapshots: [TripPlaybackItemSnapshot] = displayedItems.compactMap { item in
            guard let startTime = item.startTime, let endTime = item.endTime, endTime >= startTime,
                  let kind = TripItemKind(rawValue: item.kindRaw) else { return nil }
            let style = item.activityTypeValue.flatMap { stylesByValue[$0] }
            let coordinate = item.latitude.flatMap { latitude in
                item.longitude.map { CLLocationCoordinate2D(latitude: latitude, longitude: $0) }
            }
            let route = item.sourceTransportRecordID.flatMap { transportRoutes[$0] } ?? []
            return TripPlaybackItemSnapshot(
                id: item.sourceTransportRecordID ?? item.id,
                kind: kind,
                startTime: startTime,
                endTime: endTime,
                coordinate: coordinate,
                symbolName: style?.icon ?? FootprintIconDefaults.map,
                colorHex: style?.colorHex,
                transportType: item.transportTypeRaw.flatMap(TransportType.init(rawValue:)) ?? .slow,
                route: route,
                contextLabel: dayLabels[item.tripDayID] ?? "",
                notes: (kind == .transport ? item.transportNotes : item.notes)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        guard snapshots.contains(where: { $0.kind == .transport && $0.route.count >= 2 }) else { return }
        isPreparingTripPlayback = true
        tripPlaybackPreparationTask = Task { @MainActor in
            let prepared = await Task.detached(priority: .userInitiated) {
                TripPlaybackBuilder.make(items: snapshots)
            }.value
            guard !Task.isCancelled else { return }
            isPreparingTripPlayback = false
            guard prepared.frames.count >= 2 else { return }
            visibleMapUpdateTask?.cancel()
            visibleMapUpdateTask = nil
            // Invalidate every pre-playback framing calculation before it can
            // publish a stale full-trip camera over the playback camera.
            cameraFitGeneration &+= 1
            detailDetentBeforeTripPlayback = detailDetent
            cameraPositionBeforeTripPlayback = cameraPosition
            selectedTimelineItemID = nil
            if !usesSidebarLayout {
                detailDetent = .height(collapsedTimelineDetentHeight)
            }
            // A new playback session must not inherit transient blockers from
            // the previous map/sheet lifecycle. Daily playback establishes the
            // same clean state before its first frame.
            tripPlaybackCameraTransitionTask?.cancel()
            tripPlaybackCameraTransitionTask = nil
            tripPlaybackCameraTransitionID = nil
            isTripPlaybackCoveredByUI = false
            isTouchingTripPlaybackMap = false
            isTripPlaybackCameraTransitioning = false
            var mapContentTransaction = Transaction(animation: nil)
            mapContentTransaction.disablesAnimations = true
            withTransaction(mapContentTransaction) {
                tripPlayback = prepared
                tripPlaybackFrameIndex = 0
                requestedTripPlaybackFrameIndex = 0
                tripPlaybackHighlightedRoutes = .empty
            }
            tripPlaybackFramedRouteIndex = nil
            tripPlaybackFramedStopIndex = nil
            tripPlaybackTransportFollowRegion = nil
            tripPlaybackStopFollowRegion = nil
            isTripPlaybackPaused = TimelinePlaybackMotionPolicy.startsPaused(
                reduceMotionEnabled: accessibilityReduceMotion
            )
            isTripPlaybackScrubbing = false
            tripPlaybackScrubGate.setActive(false)
            tripPlaybackRevision &+= 1
            if !followsTripPlayback { fitCamera(to: mapCoordinates) }
            await setTripPlaybackFrame(0)
        }
    }

    private func stopTripPlayback() {
        tripPlaybackPreparationTask?.cancel()
        tripPlaybackPreparationTask = nil
        tripPlaybackScrubFrameTask?.cancel()
        tripPlaybackScrubFrameTask = nil
        isPreparingTripPlayback = false
        guard !tripPlayback.frames.isEmpty else { return }
        let reloadDeferredData = tripPlaybackDefersDataRefresh
        let previousDetent = detailDetentBeforeTripPlayback
        let previousCamera = cameraPositionBeforeTripPlayback
        cameraFitGeneration &+= 1
        var mapContentTransaction = Transaction(animation: nil)
        mapContentTransaction.disablesAnimations = true
        withTransaction(mapContentTransaction) {
            tripPlayback = .empty
            tripPlaybackFrameIndex = 0
            requestedTripPlaybackFrameIndex = 0
            tripPlaybackHighlightedRoutes = .empty
        }
        tripPlaybackFramedRouteIndex = nil
        tripPlaybackFramedStopIndex = nil
        tripPlaybackTransportFollowRegion = nil
        tripPlaybackStopFollowRegion = nil
        isTripPlaybackPaused = false
        isTripPlaybackScrubbing = false
        tripPlaybackScrubGate.setActive(false)
        isTripPlaybackCoveredByUI = false
        isTouchingTripPlaybackMap = false
        isTripPlaybackCameraTransitioning = false
        tripPlaybackCameraTransitionTask?.cancel()
        tripPlaybackCameraTransitionTask = nil
        tripPlaybackCameraTransitionID = nil
        tripPlaybackDefersDataRefresh = false
        detailDetentBeforeTripPlayback = nil
        cameraPositionBeforeTripPlayback = nil
        tripPlaybackRevision &+= 1
        if let previousDetent { detailDetent = previousDetent }
        if let previousCamera {
            withAnimation(.easeInOut(duration: 0.45)) {
                cameraPosition = previousCamera
            }
        }
        if reloadDeferredData {
            recordRefreshVersion &+= 1
        }
    }

    private func setTripPlaybackFrame(
        _ index: Int,
        framesSegmentCamera: Bool = true
    ) async {
        guard !framesSegmentCamera ||
                (!isTripPlaybackScrubbing && !tripPlaybackScrubGate.isActive) else { return }
        guard tripPlayback.frames.indices.contains(index) else { return }
        requestedTripPlaybackFrameIndex = index
        let playback = tripPlayback
        let revision = tripPlaybackRevision
        guard let resolved = await TimelinePlaybackFramePipeline.resolve(
            playback: playback,
            index: index
        ) else { return }
        guard !Task.isCancelled, revision == tripPlaybackRevision,
              !framesSegmentCamera ||
                (!isTripPlaybackScrubbing && !tripPlaybackScrubGate.isActive),
              requestedTripPlaybackFrameIndex == index,
              tripPlayback.frames.indices.contains(index) else { return }
        let frame = resolved.frame
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            tripPlaybackFrameIndex = resolved.index
            tripPlaybackHighlightedRoutes = resolved.mapRoutes
            if !framesSegmentCamera, followsTripPlayback {
                centerTripPlaybackCamera(on: frame, animated: false)
            }
        }
        guard framesSegmentCamera else { return }
        if let routeIndex = frame.activeRouteIndex,
           routeIndex != tripPlaybackFramedRouteIndex {
            frameTripPlaybackRoute(routeIndex, frame: frame)
        } else if let stopIndex = frame.stopIndex,
                  stopIndex != tripPlaybackFramedStopIndex {
            frameTripPlaybackStop(stopIndex, frame: frame)
        } else if followsTripPlayback, !frame.isStop {
            centerTripPlaybackCamera(on: frame, animated: false)
        }
    }

    private func handleTripPlaybackScenePhase(_ phase: ScenePhase) {
        guard !tripPlayback.frames.isEmpty else { return }
        tripPlaybackScrubFrameTask?.cancel()
        tripPlaybackScrubFrameTask = nil
        tripPlaybackCameraTransitionTask?.cancel()
        tripPlaybackCameraTransitionTask = nil
        tripPlaybackCameraTransitionID = nil
        isTripPlaybackCameraTransitioning = false
        tripPlaybackScrubGate.setActive(false)
        guard phase == .active else { return }

        isTripPlaybackScrubbing = false
        isTouchingTripPlaybackMap = false
    }

    private func centerTripPlaybackCamera(
        on frame: DayRoutePlaybackFrame,
        animated: Bool
    ) {
        guard var region = frame.isStop
                ? (tripPlaybackStopFollowRegion ?? mapVisibleRegion ?? cameraPosition.region)
                : (tripPlaybackTransportFollowRegion ?? mapVisibleRegion ?? cameraPosition.region)
        else { return }
        region.center = frame.coordinate
        if animated {
            withAnimation(.easeInOut(duration: 0.35)) {
                cameraPosition = .region(region)
            }
        } else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                cameraPosition = .region(region)
            }
        }
    }

    private func tripPlaybackMapTouchChanged(_ isTouching: Bool) {
        if isTripPlaybackScrubbing {
            isTouchingTripPlaybackMap = false
            return
        }
        guard followsTripPlayback, isTouchingTripPlaybackMap != isTouching else { return }
        if isTouching {
            tripPlaybackCameraTransitionTask?.cancel()
            tripPlaybackCameraTransitionTask = nil
            tripPlaybackCameraTransitionID = nil
            isTripPlaybackCameraTransitioning = false
            tripPlaybackTransportFollowRegion = nil
            tripPlaybackStopFollowRegion = nil
        }
        isTouchingTripPlaybackMap = isTouching
        guard !isTouching else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled, !isTouchingTripPlaybackMap,
                  followsTripPlayback, let frame = currentTripPlaybackFrame else { return }
            beginTripPlaybackCameraTransition(to: frame)
        }
    }

    private func tripPlaybackCameraLayout() -> DayRoutePlaybackCameraLayout? {
        let viewport = mapViewportSize
        guard viewport.width > 1, viewport.height > 1 else { return nil }
        let leadingInset = viewport.width * 0.08
        let trailingInset = usesSidebarLayout
            ? max(
                viewport.width * 0.08,
                tripPlaybackControlSize.width + max(40, currentTrailingSafeAreaInset + 32)
            )
            : leadingInset
        let topInset = viewport.height * 0.10
        let sheetInset = usesSidebarLayout
            ? 24
            : collapsedTimelineDetentHeight + currentBottomSafeAreaInset + 14
        let bottomInset = sheetInset + max(tripPlaybackControlSize.height, 48) + 16
        let visibleHeight = max(viewport.height - topInset - bottomInset, viewport.height * 0.25)
        return DayRoutePlaybackCameraLayout(
            viewport: viewport,
            visibleRect: CGRect(
                x: leadingInset,
                y: topInset,
                width: viewport.width - leadingInset - trailingInset,
                height: visibleHeight
            )
        )
    }

    private func frameTripPlaybackRoute(
        _ routeIndex: Int,
        frame: DayRoutePlaybackFrame
    ) {
        tripPlaybackFramedRouteIndex = routeIndex
        tripPlaybackFramedStopIndex = nil
        tripPlaybackStopFollowRegion = nil
        tripPlaybackTransportFollowRegion = nil
        guard tripPlayback.routeGeometries.indices.contains(routeIndex),
              let layout = tripPlaybackCameraLayout() else { return }
        let coordinates = tripPlayback.routeGeometries[routeIndex].coordinates
        guard coordinates.count >= 2 else { return }
        let isFollowing = followsTripPlayback
        startTripPlaybackCameraTransition { transitionID in
            let prepared = await Task.detached(priority: .userInitiated) {
                DayRoutePlaybackCameraFraming.transportRegion(
                    coordinates: coordinates,
                    layout: layout,
                    isFollowing: isFollowing
                )
            }.value
            guard !Task.isCancelled,
                  tripPlaybackFramedRouteIndex == routeIndex,
                  tripPlaybackCameraTransitionID == transitionID,
                  var target = prepared else { return }
            if followsTripPlayback {
                target.center = frame.coordinate
                tripPlaybackTransportFollowRegion = target
            }
            withAnimation(.easeInOut(duration: 0.5)) {
                cameraPosition = .region(target)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled,
                  tripPlaybackFramedRouteIndex == routeIndex,
                  tripPlaybackCameraTransitionID == transitionID else { return }
        }
    }

    private func frameTripPlaybackStop(
        _ stopIndex: Int,
        frame: DayRoutePlaybackFrame
    ) {
        tripPlaybackFramedStopIndex = stopIndex
        tripPlaybackFramedRouteIndex = nil
        tripPlaybackTransportFollowRegion = nil
        tripPlaybackStopFollowRegion = nil
        guard let layout = tripPlaybackCameraLayout() else { return }
        startTripPlaybackCameraTransition { transitionID in
            let prepared = await Task.detached(priority: .userInitiated) {
                DayRoutePlaybackCameraFraming.stopRegion(
                    coordinate: frame.coordinate,
                    layout: layout
                )
            }.value
            guard !Task.isCancelled,
                  tripPlaybackFramedStopIndex == stopIndex,
                  tripPlaybackCameraTransitionID == transitionID,
                  var target = prepared else { return }
            if followsTripPlayback {
                target.center = frame.coordinate
                tripPlaybackStopFollowRegion = target
            }
            withAnimation(.easeInOut(duration: 0.5)) {
                cameraPosition = .region(target)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled,
                  tripPlaybackFramedStopIndex == stopIndex,
                  tripPlaybackCameraTransitionID == transitionID else { return }
        }
    }

    private func beginTripPlaybackCameraTransition(to frame: DayRoutePlaybackFrame) {
        startTripPlaybackCameraTransition { transitionID in
            centerTripPlaybackCamera(on: frame, animated: true)
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled,
                  tripPlaybackCameraTransitionID == transitionID else { return }
        }
    }

    private func startTripPlaybackCameraTransition(
        _ operation: @escaping @MainActor (UUID) async -> Void
    ) {
        tripPlaybackCameraTransitionTask?.cancel()
        let transitionID = UUID()
        tripPlaybackCameraTransitionID = transitionID
        isTripPlaybackCameraTransitioning = true
        tripPlaybackCameraTransitionTask = Task { @MainActor in
            await operation(transitionID)
            guard tripPlaybackCameraTransitionID == transitionID else { return }
            tripPlaybackCameraTransitionID = nil
            isTripPlaybackCameraTransitioning = false
            tripPlaybackCameraTransitionTask = nil
            // Force the advance task to be recreated after framing, even if
            // SwiftUI coalesces the transient boolean state updates.
            tripPlaybackRevision &+= 1
        }
    }

    private var tripPlaybackTimeText: String {
        guard let frame = currentTripPlaybackFrame else { return "" }
        let components = Calendar.current.dateComponents([.hour, .minute], from: frame.timestamp)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    private func clearTripPlaybackControlScrubCameraWork() {
        tripPlaybackCameraTransitionTask?.cancel()
        tripPlaybackCameraTransitionTask = nil
        tripPlaybackCameraTransitionID = nil
        isTripPlaybackCameraTransitioning = false
        isTouchingTripPlaybackMap = false
    }

    private var tripPlaybackDayLabel: String? {
        guard let label = currentTripPlaybackFrame?.contextLabel, !label.isEmpty else { return nil }
        return label
    }

    private func disableTripPlaybackFollow() {
        followsTripPlayback = false
        tripPlaybackCameraTransitionTask?.cancel()
        tripPlaybackCameraTransitionTask = nil
        tripPlaybackCameraTransitionID = nil
        isTripPlaybackCameraTransitioning = false
        isTouchingTripPlaybackMap = false
    }

    private var tripPlaybackFollowButton: some View {
        Button {
            if followsTripPlayback {
                disableTripPlaybackFollow()
            } else if let frame = currentTripPlaybackFrame {
                followsTripPlayback = true
                beginTripPlaybackCameraTransition(to: frame)
            }
        } label: {
            Image(systemName: "plus.viewfinder")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(followsTripPlayback ? Color.white : Color.dfkAccent)
                .frame(width: 32, height: 32)
                .background(Circle().fill(followsTripPlayback ? Color.dfkAccent : Color.secondary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(followsTripPlayback ? "关闭镜头跟随" : "开启镜头跟随")
    }

    private func tripPlaybackScrubber(axis: Axis) -> some View {
        TimelinePlaybackScrubber(
            progress: tripPlaybackProgress,
            isPaused: $isTripPlaybackPaused,
            isScrubbing: $isTripPlaybackScrubbing,
            axis: axis,
            floatingLabel: tripPlaybackDayLabel,
            trackSegments: tripPlayback.trackSegments,
            progressAccessibilityLabel: "行程轨迹播放进度",
            resumeAccessibilityLabel: "继续播放行程轨迹",
            pauseAccessibilityLabel: "暂停播放行程轨迹",
            onEditingChanged: { isEditing in
                TimelinePlaybackScrubLifecycle.update(
                    isEditing: isEditing,
                    gate: tripPlaybackScrubGate,
                    invalidateAutomaticAdvance: { tripPlaybackRevision &+= 1 }
                ) {
                    clearTripPlaybackControlScrubCameraWork()
                }
            }
        )
    }

    private var tripPlaybackCloseButton: some View {
        Button(action: stopTripPlayback) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .tint(.secondary)
        .accessibilityLabel("关闭行程轨迹播放")
    }

    private var tripPlaybackExportButton: some View {
        RouteVideoExportButton(
            source: .day(
                tripPlayback,
                followsPlayback: followsTripPlayback,
                videoHeader: RouteVideoHeader(
                    title: trip.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    notes: trip.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            ),
            accessibilityLabel: "导出行程路线视频",
            onPresentationChanged: { isPresented in
                if isPresented {
                    tripPlaybackWasPlayingBeforeVideoExport = !isTripPlaybackPaused
                    isTripPlaybackPaused = true
                } else if tripPlaybackWasPlayingBeforeVideoExport {
                    tripPlaybackWasPlayingBeforeVideoExport = false
                    isTripPlaybackPaused = false
                }
            }
        )
    }

    @ViewBuilder
    private var tripPlaybackControls: some View {
        Group {
            if usesSidebarLayout {
                VStack(spacing: 12) {
                    tripPlaybackFollowButton
                    tripPlaybackScrubber(axis: .vertical)
                    tripPlaybackExportButton
                    tripPlaybackCloseButton
                }
            } else {
                HStack(spacing: 12) {
                    tripPlaybackFollowButton
                    tripPlaybackScrubber(axis: .horizontal)
                    tripPlaybackExportButton
                    tripPlaybackCloseButton
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .dfkDetailMaterial(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    }

    private func fitCamera(to coordinates: [CLLocationCoordinate2D]) {
        guard usesSidebarLayout || detailDetent != .large else { return }
        guard !coordinates.isEmpty, mapViewportSize.width > 1, mapViewportSize.height > 1 else { return }
        let visibleRect: CGRect
        if usesSidebarLayout {
            visibleRect = CGRect(
                x: mapViewportSize.width * 0.08,
                y: mapViewportSize.height * 0.10,
                width: mapViewportSize.width * 0.84,
                height: mapViewportSize.height * 0.80
            )
        } else {
            let visibleHeight: CGFloat
            if detailDetent == .height(collapsedTimelineDetentHeight) {
                visibleHeight = mapViewportSize.height - collapsedTimelineDetentHeight
            } else if detailDetent == .medium {
                visibleHeight = mapViewportSize.height * 0.5
            } else {
                visibleHeight = max(1, mapViewportSize.height * 0.12)
            }
            let topChromeHeight = currentTopSafeAreaInset + 60
            let unobscuredTop = min(topChromeHeight, visibleHeight * 0.15)
            let unobscuredHeight = max(1, visibleHeight - unobscuredTop)
            visibleRect = CGRect(
                x: mapViewportSize.width * 0.08,
                y: unobscuredTop,
                width: mapViewportSize.width * 0.84,
                height: unobscuredHeight * 0.72
            )
        }
        let viewport = mapViewportSize
        cameraFitGeneration &+= 1
        let generation = cameraFitGeneration
        Task { @MainActor in
            // Framing over every coordinate runs off the main thread.
            let rect = await Task.detached(priority: .userInitiated) { () -> MKMapRect? in
                let valid = coordinates.filter { CLLocationCoordinate2DIsValid($0) }
                guard !valid.isEmpty else { return nil }
                return FootprintCameraFraming.mapRect(
                    coordinates: valid,
                    viewport: viewport,
                    visibleRect: visibleRect
                )
            }.value
            guard generation == cameraFitGeneration, let rect else { return }
            withAnimation(.easeInOut(duration: 0.6)) {
                cameraPosition = .rect(rect)
            }
        }
    }
}

private extension View {
    func tripCloseButtonStyle() -> some View {
        dfkCircleGlassButtonStyle()
    }

    @ViewBuilder
    func tripFloatingActionButtonStyle() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
        } else {
            self.buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
        }
    }

    /// Match the footprint timeline's native sheet rim. A scroll edge effect
    /// here otherwise paints over the top highlight when content is scrolled.
    @ViewBuilder
    func tripTimelineHiddenScrollEdges() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: [.top, .bottom])
        } else {
            self
        }
    }
}

private struct TripAggregatedStop: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let totalDuration: TimeInterval
    let representative: TripItem
    let itemIDs: Set<UUID>
    let photoAssetIDs: [String]
}

struct TripMapRouteSegment: Identifiable {
    let id: String
    let coordinates: [CLLocationCoordinate2D]
    let isDashed: Bool

    static func make(sourceID: UUID, points: [CodableCoordinate], typeRaw: String? = nil) -> [TripMapRouteSegment] {
        if let typeRaw {
            let transport = TransportRouteCompletion.transport(id: sourceID, typeRaw: typeRaw, points: points)
            return TransportRouteProgressGeometry.renderableSegments(
                TransportRouteCompletion.cachedSegments(for: transport),
                idPrefix: "trip-\(sourceID.uuidString)"
            ).map {
                .init(id: $0.id, coordinates: $0.coordinates, isDashed: $0.isDashed)
            }
        }
        let valid = points.filter {
            $0.lat.isFinite && $0.lon.isFinite && CLLocationCoordinate2DIsValid(.init(latitude: $0.lat, longitude: $0.lon))
        }
        guard valid.count >= 2 else { return [] }
        var result: [TripMapRouteSegment] = []
        var chunk = [CLLocationCoordinate2D(latitude: valid[0].lat, longitude: valid[0].lon)]
        var currentDashed: Bool?
        for index in 0..<(valid.count - 1) {
            let first = valid[index]
            let second = valid[index + 1]
            let firstCoordinate = CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon)
            let secondCoordinate = CLLocationCoordinate2D(latitude: second.lat, longitude: second.lon)
            let distance = CLLocation(latitude: first.lat, longitude: first.lon).distance(from: CLLocation(latitude: second.lat, longitude: second.lon))
            let timeGap = first.timestamp.flatMap { start in second.timestamp.map { abs($0.timeIntervalSince(start)) } }
            let dashed = first.isSyntheticPadding == true || second.isSyntheticPadding == true || timeGap == nil || timeGap! > AppConfig.shared.transportInferredRouteTimeGap || distance > AppConfig.shared.widgetInferredRouteDistanceThreshold
            if currentDashed == nil { currentDashed = dashed }
            if currentDashed == dashed {
                chunk.append(secondCoordinate)
            } else {
                let coordinates = TransportRouteProgressGeometry.renderableCoordinates(chunk.smoothed())
                if coordinates.count >= 2 {
                    result.append(.init(id: "\(sourceID)-\(result.count)", coordinates: coordinates, isDashed: currentDashed!))
                }
                chunk = [firstCoordinate, secondCoordinate]
                currentDashed = dashed
            }
        }
        if let currentDashed, chunk.count > 1 {
            let coordinates = TransportRouteProgressGeometry.renderableCoordinates(chunk.smoothed())
            if coordinates.count >= 2 {
                result.append(.init(id: "\(sourceID)-\(result.count)", coordinates: coordinates, isDashed: currentDashed))
            }
        }
        return result
    }
}

private struct TripTransportMapMarkerData: Identifiable {
    let itemID: UUID
    let coordinate: CLLocationCoordinate2D
    /// The displayed route, for placing the icon on its visible part.
    let coordinates: [CLLocationCoordinate2D]
    let icon: String
    let travelsWest: Bool
    var id: UUID { itemID }
}

private struct TripFootprintMapMarker: View {
    let icon: String
    let tint: Color
    let duration: TimeInterval
    let photoAssetIDs: [String]
    let isSelected: Bool

    var body: some View {
        let size: CGFloat = 33
        ZStack(alignment: .top) {
            MapPinTeardropShape()
                .fill(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(0.15), radius: 2, x: 0, y: 2)
                .frame(width: size, height: size * 1.2)
            Circle()
                .fill(LinearGradient(colors: [tint, tint.darker(by: 0.20)], startPoint: .top, endPoint: .bottom))
                .frame(width: size - 5, height: size - 5)
                .offset(y: 2.5)
            if photoAssetIDs.isEmpty {
                Image(systemName: icon)
                    .font(.system(size: 13.2, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
            } else {
                ContinuousTimelinePhotoThumbnail(assetIDs: photoAssetIDs, targetSide: size * 2)
                    .frame(width: size - 3, height: size - 3)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(tint, lineWidth: 1.5))
                    .offset(y: 1.5)
            }
            if duration >= AppConfig.shared.stayDurationThreshold {
                Text(durationLabel)
                    .font(.system(size: 8.6, weight: .bold, design: .rounded))
                    .foregroundStyle(tint.darker(by: 0.30))
                    .padding(.horizontal, 2).padding(.vertical, 1)
                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(tint, lineWidth: 0.5))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(y: size - 8)
            }
        }
        .padding(2.64)
        .frame(width: size + 5.28, height: size * 1.2 + 5.28)
        .scaleEffect(isSelected ? 1.5 : 1, anchor: .bottom)
    }

    private var durationLabel: String {
        let minutes = Int(duration / 60)
        if minutes < 60 { return "\(max(1, minutes))分钟" }
        let hours = Double(minutes) / 60
        return hours >= 10 ? "\(Int(round(hours)))小时" : "\(String(format: "%g", (hours * 10).rounded() / 10))小时"
    }
}

private struct TripDetailSheet: View {
    @Environment(\.modelContext) private var context
    @Query private var homeCities: [HomeCity]
    let trip: Trip
    let days: [TripDay]
    let cities: [TripDayCity]
    let items: [TripItem]
    let transportRoutes: [UUID: [CodableCoordinate]]
    /// Precomputed per-day rows, distances and directions (built off main).
    let itemLayout: TripDetailMapModel
    let itemsByID: [UUID: TripItem]
    let showsLifecycleActions: Bool
    @Binding var detent: PresentationDetent
    @Binding var selectedTimelineItemID: UUID?
    @Binding var mapRequestedTimelineItemID: UUID?
    let visibleTimelineItemIDsChanged: (Set<UUID>) -> Void
    let onRecordChanged: () -> Void
    let onPresentationChanged: (Bool) -> Void
    let canPlay: Bool
    let isPreparingPlayback: Bool
    let onPlay: () -> Void
    let collapsesAtCompactDetent: Bool
    @State private var showingEditor = false
    @State private var activityStyles: [TripActivityStyle] = []
    @State private var followsVisibleTimelineContent = false
    @State private var latestVisibleTimelineItemIDs = Set<UUID>()
    @State private var timelineScrollSettleTask: Task<Void, Never>?
    @State private var selectedFootprint: Footprint?
    @State private var selectedFootprintStartsExpanded = false
    @State private var selectedTransport: Transport?
    @State private var detentBeforeFootprintDetail: PresentationDetent?
    @State private var activityPickerPresentation: ActivityPickerPresentation?
    @State private var showingEndConfirmation = false
    @State private var sharePayload: DFKShareCardPayload?

    private var isCollapsed: Bool {
        collapsesAtCompactDetent && detent == .height(collapsedTimelineDetentHeight)
    }

    private var coveringPresentationKey: String {
        if showingEditor { return "editor" }
        if sharePayload != nil { return "share" }
        if selectedFootprint != nil { return "footprint" }
        if selectedTransport != nil { return "transport" }
        if activityPickerPresentation != nil { return "activity" }
        if showingEndConfirmation { return "end-confirmation" }
        return "none"
    }

    private var visibleDayEntries: [(offset: Int, element: TripDay)] {
        days.enumerated().filter { entry in
            !(itemLayout.dayItemIDs[entry.element.id] ?? []).isEmpty
        }
    }

    private func dayItems(for day: TripDay) -> [TripItem] {
        (itemLayout.dayItemIDs[day.id] ?? []).compactMap { id in
            // Recorded rows are unsaved copies; stored planned rows must still be live.
            itemsByID[id].flatMap { trip.state != .planned || $0.modelContext != nil ? $0 : nil }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isCollapsed {
                    Color.clear
                } else {
                    GeometryReader { viewport in
                        ScrollView {
                            detailContent
                                .padding()
                        }
                        .tripTimelineHiddenScrollEdges()
                        .coordinateSpace(name: "tripTimelineScroll")
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8)
                                .onChanged { value in
                                    guard abs(value.translation.height) > abs(value.translation.width) else { return }
                                    followsVisibleTimelineContent = true
                                    timelineScrollSettleTask?.cancel()
                                }
                        )
                        .onPreferenceChange(TripTimelineItemFramePreferenceKey.self) { frames in
                            guard followsVisibleTimelineContent else { return }
                            let itemIDs = significantVisibleItemIDs(
                                in: frames,
                                viewportHeight: viewport.size.height
                            )
                            latestVisibleTimelineItemIDs = itemIDs
                            timelineScrollSettleTask?.cancel()
                            let settledItemIDs = itemIDs
                            timelineScrollSettleTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 120_000_000)
                                guard !Task.isCancelled,
                                      settledItemIDs == latestVisibleTimelineItemIDs else { return }
                                visibleTimelineItemIDsChanged(settledItemIDs)
                            }
                        }
                        // Keep timeline rows below the native title band so
                        // they cannot cover the sheet's glass top rim.
                        .clipped()
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if showsLifecycleActions && !isCollapsed {
                    tripLifecycleActionBar
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button { showingEditor = true } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("编辑行程")
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(trip.title).font(.headline).lineLimit(1)
                        Text(headerSubtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if canPlay {
                        Button(action: onPlay) {
                            if isPreparingPlayback {
                                ProgressView()
                            } else {
                                Image(systemName: "play.fill")
                            }
                        }
                        .disabled(isPreparingPlayback)
                        .accessibilityLabel("播放行程轨迹")
                    }
                    Button(action: prepareTripShare) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("分享行程")
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            IsolatedTripEditorHost(container: context.container, tripID: trip.id)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: coveringPresentationKey) { _, key in
            onPresentationChanged(key != "none")
        }
        .onDisappear {
            onPresentationChanged(false)
        }
        .sheet(item: $sharePayload) { _ in
            DFKShareCardSheet(payload: $sharePayload)
        }
        .popover(item: $activityPickerPresentation) { value in
            StableActivityPickerPopover(
                selectedValue: value.selectedValue,
                suggestedItems: value.suggestedItems,
                allItems: value.allItems,
                onSelect: updateTripActivityType
            )
        }
        .sheet(item: $selectedFootprint) { footprint in
            if let container = TripScanManager.shared.recordModelContainer {
                FootprintModalView(
                    footprint: footprint,
                    autoFocus: false,
                    startsExpanded: selectedFootprintStartsExpanded,
                    scrollsToPhotosOnAppear: selectedFootprintStartsExpanded,
                    onDismiss: { changed in
                        if changed { onRecordChanged() }
                    }
                )
                .modelContainer(container)
            }
        }
        .sheet(item: $selectedTransport, onDismiss: {
            selectedTimelineItemID = nil
        }) { transport in
            if let container = TripScanManager.shared.recordModelContainer {
                TransportModalView(transport: transport) { newType in
                    updateTransport(transport, type: newType, in: container)
                } onLocationUpdate: {
                    onRecordChanged()
                    NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
                }
                .modelContainer(container)
            }
        }
        .confirmationDialog("结束行程？", isPresented: $showingEndConfirmation, titleVisibility: .visible) {
            Button("结束行程", role: .destructive) { endTrip() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("结束后会移到历史行程，计划内容和已有足迹都会保留。")
        }
        .onChange(of: selectedFootprint?.footprintID) { _, footprintID in
            if footprintID != nil {
                if detentBeforeFootprintDetail == nil {
                    detentBeforeFootprintDetail = detent
                }
                detent = .medium
            } else if let previousDetent = detentBeforeFootprintDetail {
                selectedFootprintStartsExpanded = false
                detentBeforeFootprintDetail = nil
                detent = previousDetent
            }
        }
        .task(id: mapRequestedTimelineItemID) {
            guard let itemID = mapRequestedTimelineItemID,
                  let item = items.first(where: { $0.id == itemID }) else { return }
            mapRequestedTimelineItemID = nil
            openRecordDetail(for: item)
        }
        .onDisappear {
            timelineScrollSettleTask?.cancel()
        }
        .toolbar(removing: .sidebarToggle)
    }

    private var detailContent: some View {
        LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                if !trip.notes.isEmpty { Text(trip.notes).foregroundStyle(.secondary) }
                ForEach(visibleDayEntries, id: \.element.id) { dayIndex, day in
                    let dayItems = dayItems(for: day)
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                        ForEach(dayItems) { item in
                            TripTimelineRow(
                                item: item,
                                activityStyle: activityStyle(for: item),
                                transportDistance: itemLayout.transportDistanceByItemID[item.id],
                                travelsWest: itemLayout.travelsWestByItemID[item.id] ?? false,
                                photoAssetIDs: item.actualPhotoAssetIDs,
                                onSelect: { openRecordDetail(for: item) },
                                onShowAllPhotos: { openRecordDetail(for: item, startsExpanded: true) }
                            )
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(
                                        key: TripTimelineItemFramePreferenceKey.self,
                                        value: [item.id: geometry.frame(in: .named("tripTimelineScroll"))]
                                    )
                                }
                            }
                        }
                    }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } header: {
                        TripDayTitleBadge(dayNumber: dayIndex + 1, dateText: dayTitle(day))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
        }
        .padding(.bottom, showsLifecycleActions ? 64 : 0)
        .task {
            activityStyles = await TripScanManager.shared.activityStyles()
        }
    }

    @ViewBuilder
    private var tripLifecycleActionBar: some View {
        if trip.state == .planned {
            Button { startTrip() } label: {
                Text("开始行程")
                    .font(.headline)
                    .padding(.horizontal, 28)
            }
            .dfkPrimaryActionButtonStyle()
            .buttonBorderShape(.capsule)
            .tint(Color.dfkAccent)
        } else if trip.state == .active {
            Button("结束行程", role: .destructive) {
                showingEndConfirmation = true
            }
            .tripFloatingActionButtonStyle()
        }
    }

    private func dayTitle(_ day: TripDay) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN"); formatter.dateFormat = "M月d日"
        return formatter.string(from: day.day)
    }

    private func significantVisibleItemIDs(
        in frames: [UUID: CGRect],
        viewportHeight: CGFloat
    ) -> Set<UUID> {
        guard viewportHeight > 0 else { return [] }
        let bandTop: CGFloat = 52
        let bandBottom = max(bandTop, viewportHeight - 72)
        let centerY = viewportHeight * 0.5
        var result = Set<UUID>()
        for (id, frame) in frames {
            let visibleTop = max(frame.minY, bandTop)
            let visibleBottom = min(frame.maxY, bandBottom)
            let visibleHeight = max(0, visibleBottom - visibleTop)
            let minimumVisibleHeight = min(48, max(16, frame.height * 0.3))
            let containsCenter = frame.minY <= centerY && frame.maxY >= centerY
            if visibleHeight >= minimumVisibleHeight || containsCenter {
                result.insert(id)
            }
        }
        return result
    }

    private func openRecordDetail(for item: TripItem, startsExpanded: Bool = false) {
        selectedTimelineItemID = item.id
        guard let container = TripScanManager.shared.recordModelContainer else { return }
        if let footprintID = item.sourceFootprintID {
            let descriptor = FetchDescriptor<Footprint>(
                predicate: #Predicate { $0.footprintID == footprintID }
            )
            if detentBeforeFootprintDetail == nil {
                detentBeforeFootprintDetail = detent
            }
            detent = .medium
            selectedFootprintStartsExpanded = startsExpanded
            selectedFootprint = try? container.mainContext.fetch(descriptor).first
            return
        }
        guard let recordID = item.sourceTransportRecordID else { return }
        let descriptor = FetchDescriptor<TransportRecord>(
            predicate: #Predicate { $0.recordID == recordID }
        )
        guard let record = try? container.mainContext.fetch(descriptor).first else { return }
        // Open the same persisted record as Footprints, even before the trip
        // map's asynchronous geometry load has completed.
        let pointsData = record.pointsData
        let type = TransportType(rawValue: record.typeRaw) ?? .slow
        let manualType = record.manualTypeRaw.flatMap(TransportType.init(rawValue:))
        let startTime = record.startTime
        let endTime = record.endTime
        let startLocation = record.startLocation
        let endLocation = record.endLocation
        let distance = record.distance
        let averageSpeed = record.averageSpeed
        let stepCount = record.stepCount
        Task { @MainActor in
            let detailTransport = await Task.detached(priority: .userInitiated) { () -> Transport? in
                guard let route = try? JSONDecoder().decode([CodableCoordinate].self, from: pointsData) else {
                    return nil
                }
                // Reuse the route conversion used by the trip map/cache. Keep
                // timestamps and synthetic flags: coordinates alone turn every
                // recorded edge into an inferred gap and change its cache key.
                let recorded = TransportRouteCompletion.transport(
                    id: recordID, typeRaw: (manualType ?? type).rawValue, points: route
                )
                return Transport(
                    id: recordID,
                    startTime: startTime,
                    endTime: endTime,
                    startLocation: startLocation,
                    endLocation: endLocation,
                    type: type,
                    distance: distance,
                    averageSpeed: averageSpeed,
                    points: recorded.points,
                    pathPoints: recorded.pathPoints,
                    manualType: manualType,
                    stepCount: stepCount
                )
            }.value
            guard selectedTimelineItemID == item.id, let detailTransport else { return }
            selectedTransport = detailTransport
        }
    }

    private func updateTransport(_ transport: Transport, type: TransportType, in container: ModelContainer) {
        let recordID = transport.id
        let descriptor = FetchDescriptor<TransportRecord>(
            predicate: #Predicate { $0.recordID == recordID }
        )
        if let record = try? container.mainContext.fetch(descriptor).first {
            record.manualTypeRaw = type.rawValue
            record.typeRaw = type.rawValue
            try? container.mainContext.save()
            CloudSettingsManager.shared.triggerDataSyncPulse()
            onRecordChanged()
            NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
        }
    }

    private var headerSubtitle: String {
        let calendar = Calendar.current
        let startYear = calendar.component(.year, from: trip.plannedStartDay)
        let endYear = calendar.component(.year, from: trip.plannedEndDay)
        let year = startYear == endYear ? "\(startYear)年" : "\(startYear)–\(endYear)年"
        let count = max(1, (calendar.dateComponents([.day], from: calendar.startOfDay(for: trip.plannedStartDay), to: calendar.startOfDay(for: trip.plannedEndDay)).day ?? 0) + 1)
        return "\(year) · 共\(count)天"
    }

    private func activityStyle(for item: TripItem) -> TripActivityStyle? {
        guard let value = item.activityTypeValue else { return nil }
        return activityStyles.first { $0.id == value || $0.name == value }
    }
    private var tripActivityStyle: TripActivityStyle? {
        guard let value = trip.activityTypeValue else { return nil }
        return activityStyles.first { $0.id == value || $0.name == value }
    }
    private func showActivityTypePicker() {
        let items = activityStyles.compactMap { style -> StableActivityPickerItem? in
            guard let id = UUID(uuidString: style.id) else { return nil }
            return StableActivityPickerItem(id: id, name: style.name, icon: style.icon)
        }
        activityPickerPresentation = ActivityPickerPresentation(selectedValue: trip.activityTypeValue, suggestedItems: [], allItems: items)
    }
    private func updateTripActivityType(_ id: UUID?) {
        trip.activityTypeValue = id?.uuidString
        trip.updatedAt = Date()
        try? context.save()
    }
    private func prepareTripShare() {
        presentTripShare(
            trip: trip,
            days: days,
            cities: cities,
            items: items,
            homeCity: homeCities.first,
            activityStyles: activityStyles,
            container: context.container,
            payload: $sharePayload
        )
    }
    private func startTrip() {
        trip.state = .active; trip.actualStartedAt = Date(); trip.updatedAt = Date(); try? context.save()
        TripScanManager.shared.refreshActiveTripProgress()
    }
    private func endTrip() {
        trip.state = .historical; trip.kind = .historical; trip.actualEndedAt = Date(); trip.endReasonRaw = TripEndReason.manual.rawValue; trip.updatedAt = Date(); try? context.save()
        TripScanManager.shared.endTripProgressActivity(for: trip.id)
    }
}

private struct TripTimelineItemFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct TripPlaceSelection: Sendable {
    let name: String
    let address: String
    let latitude: Double
    let longitude: Double
    let cityName: String
    let cityIdentifier: String?
    let countryCode: String
    let countryName: String
    let timeZoneIdentifier: String?
}

private struct TripPlaceSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = PlacePickerViewModel()
    @State private var showingMapPicker = false
    @State private var mapSelection: TripPlaceSelection?
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var resolvingID: String?
    @State private var resolutionError: String?
    let searchScope: PlaceSearchScope?
    let onSelect: (TripPlaceSelection) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(search.searchResults) { result in
                        placeRow(result)
                    }
                } header: {
                    if search.isShowingPopularPlaces && !search.searchResults.isEmpty {
                        Text("\(searchScope?.cityName ?? "") · 热门地点")
                    }
                }
            }
            .overlay {
                if search.isSearching && search.searchResults.isEmpty {
                    ProgressView(search.isShowingPopularPlaces ? "正在加载热门地点…" : "正在搜索…")
                } else if let error = search.searchError, search.searchResults.isEmpty {
                    ContentUnavailableView {
                        Label("热门地点加载失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重试") {
                            search.search(query: query, userCoord: searchScope?.coordinate, scope: searchScope, suggestPopularPlaces: true)
                        }
                        .dfkPrimaryActionButtonStyle()
                    }
                } else if search.searchResults.isEmpty {
                    ContentUnavailableView(
                        search.isShowingPopularPlaces ? "暂无热门地点" : "未找到地点",
                        systemImage: "magnifyingglass",
                        description: Text("可以搜索地点名称，或使用右上角地图选点。")
                    )
                }
            }
            .navigationTitle("选择地点")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $query,
                isPresented: $isSearchPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索地点"
            )
            .task {
                search.search(query: query, userCoord: searchScope?.coordinate, scope: searchScope, suggestPopularPlaces: true)
            }
            .onChange(of: query) { _, value in
                search.search(query: value, userCoord: searchScope?.coordinate, scope: searchScope, suggestPopularPlaces: true)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isSearchPresented = false
                        showingMapPicker = true
                    } label: {
                        Image(systemName: "map")
                    }
                    .accessibilityLabel("地图选点")
                    .disabled(searchScope?.coordinate == nil || resolvingID != nil)
                }
            }
            .sheet(isPresented: $showingMapPicker, onDismiss: {
                guard let selection = mapSelection else { return }
                mapSelection = nil
                onSelect(selection)
                dismiss()
            }) {
                if let coordinate = searchScope?.coordinate {
                    TripPlaceMapPickerView(initialCoordinate: coordinate) { selection in
                        mapSelection = selection
                    }
                }
            }
            .alert("无法添加这个地点", isPresented: Binding(
                get: { resolutionError != nil },
                set: { if !$0 { resolutionError = nil } }
            )) {
                Button("知道了", role: .cancel) { resolutionError = nil }
            } message: {
                Text(resolutionError ?? "")
            }
        }
    }

    private func placeRow(_ result: PlaceSearchResult) -> some View {
        Button { resolve(result) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.name).foregroundStyle(.primary)
                    if !result.address.isEmpty {
                        Text(result.address).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                if resolvingID == result.id { ProgressView() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(resolvingID != nil)
    }

    private func resolve(_ result: PlaceSearchResult) {
        resolvingID = result.id
        Task {
            guard let selection = await TripPlaceSelection.resolve(result) else {
                resolvingID = nil
                resolutionError = "暂时无法确定这个地点所在的城市，请稍后重试或选择其他结果。"
                return
            }
            onSelect(selection)
            dismiss()
        }
    }
}

extension TripPlaceSelection {
    /// The one path from a place search result to the structured city fields
    /// a trip stop stores. Returns nil when the city cannot be determined.
    static func resolve(_ result: PlaceSearchResult) async -> TripPlaceSelection? {
        await resolve(coordinate: result.coordinate, name: result.name, address: result.address)
    }

    static func resolve(coordinate: CLLocationCoordinate2D, name: String? = nil, address: String? = nil) async -> TripPlaceSelection? {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first
        guard !Task.isCancelled else { return nil }
        func nonempty(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        let appleCity = nonempty(placemark?.locality) ?? nonempty(placemark?.subAdministrativeArea)
        let appleCountry = nonempty(placemark?.isoCountryCode)
        // Use the same overseas hierarchy service as the standard city picker.
        // A visible map tile does not imply CLGeocoder supports this location.
        let hierarchy: OpenStreetMapGeocoder.Result?
        if appleCity == nil || appleCountry == nil {
            hierarchy = await OpenStreetMapGeocoder.shared.lookupInternationalHierarchy(
                coordinate: coordinate, language: appleCountry == "CN" ? "zh" : "en"
            )
        } else {
            hierarchy = nil
        }
        guard !Task.isCancelled else { return nil }
        guard let city = nonempty(hierarchy?.cityName) ?? appleCity,
              let countryCode = nonempty(hierarchy?.countryCode) ?? appleCountry else { return nil }
        let countryName = nonempty(hierarchy?.countryName) ?? nonempty(placemark?.country)
            ?? Locale.current.localizedString(forRegionCode: countryCode) ?? countryCode
        let cityIdentifier = await TripCityIdentityResolver.shared.identifier(
            coordinate: coordinate,
            cityName: city,
            countryCode: countryCode
        )
        guard !Task.isCancelled else { return nil }
        let nearbyPlace: PlaceSearchResult?
        if nonempty(name) == nil && nonempty(placemark?.areasOfInterest?.first) == nil {
            nearbyPlace = try? await OpenStreetMapGeocoder.shared.nearbyPointOfInterest(at: coordinate)
        } else {
            nearbyPlace = nil
        }
        guard !Task.isCancelled else { return nil }
        let detail: OpenStreetMapGeocoder.Result?
        if nearbyPlace == nil && nonempty(name) == nil && nonempty(placemark?.name) == nil {
            detail = await OpenStreetMapGeocoder.shared.lookup(coordinate: coordinate)
        } else {
            detail = nil
        }
        guard !Task.isCancelled else { return nil }
        let coordinateLabel = String(format: "%.6f, %.6f", coordinate.latitude, coordinate.longitude)
        let resolvedAddress = [placemark?.country, placemark?.administrativeArea, placemark?.locality, placemark?.thoroughfare, placemark?.subThoroughfare]
            .compactMap(nonempty).joined(separator: " ")
        return TripPlaceSelection(
            name: nonempty(name) ?? nonempty(placemark?.areasOfInterest?.first) ?? nearbyPlace?.name ?? nonempty(placemark?.name) ?? nonempty(detail?.pointOfInterestName) ?? "地图选点（\(coordinateLabel)）",
            address: nonempty(address) ?? nearbyPlace?.address ?? nonempty(resolvedAddress) ?? detail?.address ?? hierarchy?.address ?? coordinateLabel,
            latitude: coordinate.latitude, longitude: coordinate.longitude,
            cityName: city, cityIdentifier: cityIdentifier, countryCode: countryCode,
            countryName: countryName, timeZoneIdentifier: placemark?.timeZone?.identifier
        )
    }
}

/// Presentation only: map gestures and city resolution use the shared paths.
private struct TripPlaceMapPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var selectionPanelHeight: CGFloat = 200
    let initialCoordinate: CLLocationCoordinate2D
    let onConfirm: (TripPlaceSelection) -> Void
    @State private var pickedPoint: PlaceSearchResult?
    @State private var pickRequestID = UUID()
    @State private var selection: TripPlaceSelection?
    @State private var isMoving = false
    @State private var isResolving = false
    @State private var resolutionError: String?
    @State private var centerTrigger = UUID()
    @State private var radiusTrigger = UUID()

    var body: some View {
        NavigationStack {
            MapPickerView(
                selectedCoord: .constant(nil),
                radius: .constant(0),
                address: .constant(""),
                centerTrigger: centerTrigger,
                shouldSnapToUser: .constant(false),
                userCoord: initialCoordinate,
                radiusTrigger: radiusTrigger,
                initialRegionMeters: AppConfig.shared.tripPlaceMapInitialSpanKm * 1000,
                onCenterSelected: { coordinate in
                    isMoving = false
                    selection = nil
                    resolutionError = nil
                    isResolving = true
                    pickedPoint = PlaceSearchResult(name: "", address: "", coordinate: coordinate)
                    pickRequestID = UUID()
                },
                onMovementBegan: {
                    isMoving = true
                    selection = nil
                    resolutionError = nil
                    isResolving = false
                    pickedPoint = nil
                    pickRequestID = UUID()
                }
            )
            .overlay {
                // Fixed target follows the existing important-place picker pattern.
                ZStack {
                    Circle().stroke(Color.dfkAccent, lineWidth: 2)
                        .frame(width: 24, height: 24)
                    Circle().fill(Color.dfkAccent).frame(width: 6, height: 6)
                }
                .allowsHitTesting(false)
                .accessibilityLabel("地图中心选点")
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if isMoving {
                                Text("移动地图，将目标地点对准中心，松手后识别。")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            } else if isResolving {
                                ProgressView("正在识别地点…")
                            } else if let selection {
                                Text(selection.name).font(.headline)
                                Text(selection.address).font(.subheadline).foregroundStyle(.secondary)
                            } else {
                                Text(resolutionError ?? "移动地图选择中心地点，可缩放地图精确选点。")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    HStack {
                        if resolutionError != nil {
                            Button("重试识别") {
                                resolutionError = nil
                                isResolving = true
                                pickRequestID = UUID()
                            }
                            .dfkPrimaryActionButtonStyle()
                        }
                        Button("确认地点") {
                            guard let selection else { return }
                            onConfirm(selection)
                            dismiss()
                        }
                        .dfkPrimaryActionButtonStyle()
                        .disabled(selection == nil || isResolving || isMoving)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: selectionPanelHeight, alignment: .top)
                .background(.regularMaterial)
            }
            .navigationTitle("地图选点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("取消地图选点")
                }
            }
            .task(id: pickRequestID) {
                guard let point = pickedPoint else { return }
                let requestID = pickRequestID
                let task = Task.detached {
                    await TripPlaceSelection.resolve(point)
                }
                let resolved = await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
                guard !Task.isCancelled, pickRequestID == requestID, pickedPoint?.id == point.id else { return }
                selection = resolved
                isResolving = false
                if resolved == nil {
                    resolutionError = "地点信息服务暂时未返回城市信息，已保留选点，请重试。"
                }
            }
        }
    }
}

private struct TripPlaceEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let day: TripDay
    let item: TripItem?
    let searchScope: PlaceSearchScope?
    let onSave: (TripPlaceSelection?, Date?, String) -> Void
    @State private var selection: TripPlaceSelection?
    @State private var notes: String
    @State private var hasArrivalTime: Bool
    @State private var arrivalTime: Date
    @State private var showingPlaceSearch = false

    init(
        day: TripDay,
        item: TripItem?,
        isPlanned: Bool,
        searchScope: PlaceSearchScope?,
        onSave: @escaping (TripPlaceSelection?, Date?, String) -> Void
    ) {
        self.day = day
        self.item = item
        self.searchScope = searchScope
        self.onSave = onSave
        _selection = State(initialValue: nil)
        _notes = State(initialValue: item?.notes ?? "")
        let storedTime = item?.startTime
        let isLegacyMidnight = isPlanned && storedTime.map { $0 == Calendar.current.startOfDay(for: day.day) } == true
        _hasArrivalTime = State(initialValue: storedTime != nil && !isLegacyMidnight)
        let defaultTime = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day.day) ?? day.day
        _arrivalTime = State(initialValue: isLegacyMidnight ? defaultTime : (storedTime ?? defaultTime))
    }

    private var placeName: String? {
        selection?.name ?? item?.placeName ?? item?.address
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("地点") {
                    Button {
                        showingPlaceSearch = true
                    } label: {
                        HStack {
                            Text(placeName ?? "选择地点")
                                .foregroundStyle(placeName == nil ? Color.dfkAccent : Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Section {
                    Toggle("到达时间", isOn: $hasArrivalTime)
                    if hasArrivalTime {
                        DatePicker("时间", selection: $arrivalTime, displayedComponents: .hourAndMinute)
                    }
                }

                Section("备注") {
                    DFKIMEMultilineTextField(placeholder: "备注", text: $notes, minHeight: 72)
                }
            }
            .navigationTitle(item == nil ? "添加地点" : "编辑地点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(item == nil ? "添加" : "保存") {
                        onSave(selection, hasArrivalTime ? arrivalTime : nil, notes)
                        dismiss()
                    }
                    .disabled(placeName == nil)
                }
            }
            .sheet(isPresented: $showingPlaceSearch) {
                TripPlaceSearchView(searchScope: selection.map { PlaceSearchScope(cityName: $0.cityName, countryCode: $0.countryCode, countryName: $0.countryName, latitude: $0.latitude, longitude: $0.longitude) } ?? searchScope) { selectedPlace in
                    selection = selectedPlace
                    showingPlaceSearch = false
                }
            }
        }
    }
}

private enum PlannedTripEditorMode: String, Identifiable {
    case basic
    case itinerary

    var id: String { rawValue }
}

private struct TripEditorPresentation: Identifiable {
    let trip: Trip
    let mode: PlannedTripEditorMode?

    var id: UUID { trip.id }
}

private struct IsolatedTripEditorHost: View {
    let tripID: UUID
    let mode: PlannedTripEditorMode?
    @State private var draftContext: ModelContext

    init(container: ModelContainer, tripID: UUID, mode: PlannedTripEditorMode? = nil) {
        self.tripID = tripID
        self.mode = mode
        let context = ModelContext(container)
        context.autosaveEnabled = false
        _draftContext = State(initialValue: context)
    }

    var body: some View {
        IsolatedTripEditorLoader(tripID: tripID, mode: mode)
            .modelContext(draftContext)
    }
}

private struct IsolatedTripEditorLoader: View {
    let tripID: UUID
    let mode: PlannedTripEditorMode?
    @Query private var trips: [Trip]

    var body: some View {
        if let trip = trips.first(where: { $0.id == tripID }) {
            TripEditorView(trip: trip, mode: mode)
        } else {
            ContentUnavailableView("无法打开行程", systemImage: "exclamationmark.triangle")
        }
    }
}

/// Per-body derived ordering for the trip editor; see `rebuildEditorIndex`.
private struct TripEditorIndex {
    var itemsByDay: [UUID: [TripItem]] = [:]
    var citiesByDay: [UUID: [TripDayCity]] = [:]
    var sequenceByStopID: [UUID: Int] = [:]
    var originByStopID: [UUID: TripPlanOrigin] = [:]
    var originResolvedStopIDs = Set<UUID>()
    /// Items of every kind per day.
    var itemCountByDay: [UUID: Int] = [:]
    /// Stops with coordinates, in sequence order, for the itinerary map.
    var mapStops: [TripEditorMapStop] = []
    /// Legs into each stop from its origin (previous stop or home city).
    var mapLegs: [TripEditorMapLeg] = []
    /// Changes whenever a stop's position or a leg's transport changes.
    var mapRouteKey = ""
    var mapCoordinateKey = 0
}

private struct TripEditorMapStop: Identifiable {
    let id: UUID
    let dayID: UUID
    let number: Int
    let title: String
    let coordinate: CLLocationCoordinate2D
}

private struct TripEditorMapLeg: Identifiable {
    /// The destination stop.
    let id: UUID
    let from: CLLocationCoordinate2D
    let to: CLLocationCoordinate2D
    let transportTypeRaw: String?

    /// Identifies the route to fetch; a moved stop or a new transport gives a new key.
    var routeKey: String {
        String(format: "%@|%.5f,%.5f>%.5f,%.5f|%@", id.uuidString, from.latitude, from.longitude, to.latitude, to.longitude, transportTypeRaw ?? "")
    }
}

/// Reference holder so the body can refresh the index without invalidating
/// itself; it is written only at the start of each body pass.
private final class TripEditorIndexBox {
    var index = TripEditorIndex()
}

private struct TripEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let trip: Trip
    let mode: PlannedTripEditorMode?
    @Query private var allDays: [TripDay]
    @Query private var allCities: [TripDayCity]
    @Query private var allItems: [TripItem]
    @Query private var homeCities: [HomeCity]
    @State private var title: String
    @State private var notes: String
    @State private var placeTarget: PlaceTarget?
    @State private var addPlaceDay: TripDay?
    @State private var routeSelection: TripPlanRouteSelection?
    @State private var activityStyles: [TripActivityStyle] = []
    @State private var activityTypeValue: String?
    @State private var startDay: Date
    @State private var endDay: Date
    @State private var hasPlannedDates: Bool
    @State private var draggedItemID: UUID?
    @State private var swipingItemID: UUID?
    @State private var itemDragFrames: [UUID: CGRect] = [:]
    @State private var dropTargetDayID: UUID?
    @State private var dropTargetBeforeItemID: UUID?
    @State private var titleWasEdited = false
    @State private var confirmingShorterPlan = false
    /// Asked when leaving with unsaved edits, by 取消 or by swiping down.
    @State private var confirmingDiscard = false
    @State private var isSaving = false
    @State private var saveError: String?
    @AppStorage("isAiAssistantEnabled") private var isAiAssistantEnabled = false
    @State private var aiPlannerSession: TripAIPlannerSession?
    @State private var showingAINotEnabledAlert = false
    /// AI answers applied to this draft; marked unapplied again if the editor
    /// closes without saving.
    @State private var pendingAIAppliedMessageIDs = Set<UUID>()
    @State private var didCommitDraft = false
    /// The itinerary map starts collapsed each time the editor opens.
    @State private var isItineraryMapExpanded = false
    @State private var itineraryMapPosition: MapCameraPosition = .automatic
    @State private var itineraryRoutes: [String: TripPlannedRoute] = [:]
    /// The day at the top of the list; the map focuses on it.
    @State private var visibleMapDayID: UUID?
    /// Ordering derived once per body pass and shared by every day section and
    /// stop card, instead of each card filtering and sorting the whole store.
    @State private var editorIndexBox = TripEditorIndexBox()

    init(trip: Trip, mode: PlannedTripEditorMode? = nil) {
        self.trip = trip
        self.mode = mode
        _title = State(initialValue: trip.title)
        _notes = State(initialValue: trip.notes)
        _activityTypeValue = State(initialValue: trip.activityTypeValue)
        _startDay = State(initialValue: Calendar.autoupdatingCurrent.startOfDay(for: trip.plannedStartDay))
        _endDay = State(initialValue: Calendar.autoupdatingCurrent.startOfDay(for: trip.plannedEndDay))
        _hasPlannedDates = State(initialValue: trip.datesUserEdited)
    }

    private var editorTitle: String {
        switch mode {
        case .basic: return "基本信息"
        case .itinerary: return "行程安排"
        case nil: return editsPlan ? "编辑计划" : "编辑行程"
        }
    }

    private var days: [TripDay] {
        allDays.filter { $0.tripID == trip.id }.sorted { $0.day < $1.day }
    }

    private var editsPlan: Bool {
        trip.state == .planned || trip.state == .active
    }

    var body: some View {
        let _ = rebuildEditorIndex()
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if mode != .itinerary {
                        tripInfoCard
                        if !editsPlan {
                            historicalDateSummary
                        } else {
                            plannedDateSummary
                        }
                    }
                    if editsPlan, mode != .basic {
                        ForEach(Array(days.prefix(requestedPlanDayCount).enumerated()), id: \.element.id) { index, day in
                            daySection(
                                for: day,
                                dayNumber: index + 1,
                                displayedDate: hasPlannedDates ? (Calendar.autoupdatingCurrent.date(byAdding: .day, value: index, to: startDay) ?? day.day) : nil
                            )
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
            }
            .scrollPosition(id: $visibleMapDayID, anchor: .top)
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsItineraryMap {
                    itineraryMapHeader
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsAIPlannerButton {
                    aiPlannerButton
                }
            }
            .onChange(of: editorIndexBox.index.mapCoordinateKey) { _, _ in fitItineraryMap(animated: true) }
            .onChange(of: visibleMapDayID) { _, _ in fitItineraryMap(animated: true) }
            .task(id: editorIndexBox.index.mapRouteKey) { await loadItineraryRoutes() }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(editorTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasUnsavedChanges {
                            confirmingDiscard = true
                        } else {
                            dismiss()
                        }
                    }
                    // Anchored to 取消, which a swipe-down attempt also opens.
                    .confirmationDialog("保存这次的修改？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                        Button("保存") { attemptSave() }
                        Button("不保存", role: .destructive) { dismiss() }
                        Button("继续编辑", role: .cancel) { }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: attemptSave)
                        .disabled(isSaving)
                }
            }
            .dfkSheetDismissGuard(isBlocked: { hasUnsavedChanges && !isSaving }) {
                confirmingDiscard = true
            }
        }
        .sheet(item: $addPlaceDay) { day in
            TripPlaceSearchView(searchScope: placeSearchScope(for: day)) { selection in
                save(
                    selection,
                    arrivalTime: nil,
                    notes: "",
                    target: PlaceTarget(day: day, item: nil)
                )
            }
        }
        .sheet(item: $placeTarget) { target in
            TripPlaceEditorView(
                day: target.day,
                item: target.item,
                isPlanned: editsPlan,
                searchScope: placeSearchScope(for: target.day, item: target.item)
            ) { selection, arrivalTime, notes in
                save(selection, arrivalTime: arrivalTime, notes: notes, target: target)
                placeTarget = nil
            }
        }
        .sheet(item: $routeSelection) { selection in
            TripPlanRouteSheet(
                selection: selection,
                onTransportTypeChange: { rawValue in
                    guard let destination = allItems.first(where: { $0.id == selection.id }) else { return }
                    setTransportType(rawValue.flatMap(TransportType.init(rawValue:)), for: destination)
                },
                onRouteOptionChange: {},
                onTransportNotesChange: { notes in
                    guard let destination = allItems.first(where: { $0.id == selection.id }) else { return }
                    destination.transportNotes = notes
                    markEdited()
                }
            )
        }
        .task {
            await enrichMissingCityIdentifiers()
            migrateLegacyPlannedTransports()
            activityStyles = await TripScanManager.shared.activityStyles()
        }
        .sheet(item: $aiPlannerSession) { session in
            TripAIPlannerView(session: session)
        }
        .onDisappear {
            // Closed without 保存: the draft is discarded, so the answers
            // applied to it are no longer applied.
            guard !didCommitDraft, !pendingAIAppliedMessageIDs.isEmpty else { return }
            let tripID = trip.id
            let messageIDs = pendingAIAppliedMessageIDs
            Task { await TripAIConversationStore.shared.markUnapplied(tripID: tripID, messageIDs: messageIDs) }
        }
        .alert("开启 AI 智能助手", isPresented: $showingAINotEnabledAlert) {
            Button("立刻开启") {
                isAiAssistantEnabled = true
                presentAIPlanner()
            }
            Button("暂时不用", role: .cancel) { }
        } message: {
            Text("智能优化行程需要使用 AI 智能辅助，开启后会把这份行程的地点安排发送给 AI 服务生成建议。")
        }
        .alert("缩短行程？", isPresented: $confirmingShorterPlan) {
            Button("取消", role: .cancel) { }
            Button("缩短并保存", role: .destructive) { save() }
        } message: {
            Text(shortenedPlanMessage)
        }
        .alert("没有保存成功", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("知道了", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private var tripInfoCard: some View {
        VStack(spacing: 14) {
            DFKIMETextField(placeholder: "标题", text: $title, textStyle: .headline)
                .onChange(of: title) { _, _ in titleWasEdited = true }
            Divider()
            DFKIMEMultilineTextField(placeholder: "备注", text: $notes, minHeight: 44)
            Divider()
            TripActivityTypePicker(styles: activityStyles, selection: $activityTypeValue)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var historicalDateSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("行程记录", systemImage: "calendar")
                .font(.headline)
            Text("这里会显示这段时间内的足迹、交通和照片，并随记录页的修改更新。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Divider()
            DatePicker("开始日期", selection: $startDay, displayedComponents: .date)
            DatePicker("结束日期", selection: $endDay, in: startDay..., displayedComponents: .date)
            Text("调整日期后，行程内容会自动更新。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onChange(of: startDay) { _, value in
            if endDay < value { endDay = value }
        }
    }

    private var plannedDateSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("行程日期", systemImage: "calendar")
                .font(.headline)
            Toggle("设置日期", isOn: $hasPlannedDates)
            if hasPlannedDates {
                DatePicker("开始日期", selection: $startDay, displayedComponents: .date)
                    .onChange(of: startDay) { oldValue, newValue in
                        let calendar = Calendar.autoupdatingCurrent
                        let duration = calendar.dateComponents(
                            [.day],
                            from: calendar.startOfDay(for: oldValue),
                            to: calendar.startOfDay(for: endDay)
                        ).day ?? 0
                        endDay = calendar.date(byAdding: .day, value: max(0, duration), to: calendar.startOfDay(for: newValue)) ?? newValue
                    }
            }
            Stepper(value: planDayCountBinding, in: 1...AppConfig.shared.tripMaximumDurationDays) {
                LabeledContent("行程天数", value: "\(requestedPlanDayCount)天")
            }
            if hasPlannedDates {
                LabeledContent("结束日期", value: endDay.formatted(.dateTime.year().month().day()))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func daySection(for day: TripDay, dayNumber: Int, displayedDate: Date?) -> some View {
        let items = editorIndexBox.index.itemsByDay[day.id] ?? []
        let groups = cityGroups(day: day, items: items)
        let stops = items.filter { $0.kindRaw == TripItemKind.stop.rawValue }
        VStack(alignment: .leading, spacing: 12) {
            TripDayTitleBadge(
                dayNumber: dayNumber,
                dateText: displayedDate?.formatted(.dateTime.month().day().weekday(.wide))
            )
            ForEach(groups) { group in
                citySection(group, day: day, items: items)
            }
            if stops.isEmpty {
                Text("还没有安排，先添加一个想去的地点。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if draggedItemID != nil,
               dropTargetDayID == day.id,
               dropTargetBeforeItemID == nil {
                itemDropPlaceholder
                    .onDrop(
                        of: [UTType.text],
                        delegate: TripItemDropDelegate(
                            dayID: day.id,
                            beforeItemID: nil,
                            onTarget: setSystemDropTarget,
                            onDrop: performSystemItemDrop
                        )
                    )
            }
            addPlaceButton(for: day)
                .onDrop(
                    of: [UTType.text],
                    delegate: TripItemDropDelegate(
                        dayID: day.id,
                        beforeItemID: nil,
                        onTarget: setSystemDropTarget,
                        onDrop: performSystemItemDrop
                    )
                )
        }
    }

    @ViewBuilder
    private func citySection(_ group: CityGroup, day: TripDay, items: [TripItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            cityHeader(group, day: day)
            ForEach(group.stops) { stop in
                if draggedItemID != nil,
                   dropTargetDayID == day.id,
                   dropTargetBeforeItemID == stop.id,
                   draggedItemID != stop.id {
                    itemDropPlaceholder
                        .onDrop(
                            of: [UTType.text],
                            delegate: TripItemDropDelegate(
                                dayID: day.id,
                                beforeItemID: stop.id,
                                onTarget: setSystemDropTarget,
                                onDrop: performSystemItemDrop
                            )
                        )
                }
                stopContent(stop, group: group, day: day, items: items)
                    .frame(
                        height: isCollapsedDragSource(stop) ? 0 : nil,
                        alignment: .top
                    )
                    .clipped()
                    .onDrop(
                        of: [UTType.text],
                        delegate: TripItemDropDelegate(
                            dayID: day.id,
                            beforeItemID: stop.id,
                            onTarget: setSystemDropTarget,
                            onDrop: performSystemItemDrop
                        )
                    )
            }
        }
        .padding(.bottom, 8)
    }

    private func cityHeader(_ group: CityGroup, day: TripDay) -> some View {
        HStack(spacing: 12) {
            Text(group.name)
                .font(.headline)
                .foregroundStyle(.primary)
            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(height: 1)
            if group.stops.isEmpty, let cityID = group.storedCityID {
                Button(role: .destructive) {
                    if let city = allCities.first(where: { $0.id == cityID && $0.tripDayID == day.id }) {
                        context.delete(city)
                        markEdited()
                    }
                } label: {
                    Image(systemName: "minus.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除城市")
            }
        }
        .padding(.top, 14)
    }

    private func addPlaceButton(for day: TripDay) -> some View {
        Button {
            addPlaceDay = day
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.headline.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.dfkAccent.opacity(0.12), in: Circle())
                Text("添加地点")
                    .font(.headline)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(Color.dfkAccent)
            .frame(minHeight: 64)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.42))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.dfkAccent.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [7, 5]))
                    }
            }
        }
        .buttonStyle(.plain)
    }

    private func placeSearchScope(for day: TripDay, item: TripItem? = nil) -> PlaceSearchScope? {
        if let item, let cityName = item.cityName, !cityName.isEmpty {
            return PlaceSearchScope(cityName: cityName, countryCode: item.countryCode ?? "", countryName: item.countryName ?? "", latitude: item.latitude, longitude: item.longitude)
        }
        guard let city = editorIndexBox.index.citiesByDay[day.id]?.last else { return nil }
        return PlaceSearchScope(cityName: city.cityName, countryCode: city.countryCode, countryName: city.countryName, latitude: city.latitude, longitude: city.longitude)
    }

    /// One pass over the queries per body: per-day rows, stop sequence numbers
    /// and incoming origins. Edits in the draft context are live in the
    /// queries, so this must read them rather than a background store fetch.
    private func rebuildEditorIndex() {
        var index = TripEditorIndex()
        let tripDays = allDays.filter { $0.tripID == trip.id }
        let tripDayIDs = Set(tripDays.map(\.id))
        let tripItems = allItems.filter { tripDayIDs.contains($0.tripDayID) }
        let stopKind = TripItemKind.stop.rawValue
        index.itemsByDay = Dictionary(grouping: tripItems.filter { !editsPlan || $0.kindRaw == stopKind }, by: \.tripDayID)
            .mapValues { $0.sorted { $0.orderIndex < $1.orderIndex } }
        index.citiesByDay = Dictionary(grouping: allCities.filter { tripDayIDs.contains($0.tripDayID) }, by: \.tripDayID)
            .mapValues { $0.sorted { $0.orderIndex < $1.orderIndex } }
        let stops = tripItems.filter { $0.kindRaw == stopKind }
        for item in tripItems { index.itemCountByDay[item.tripDayID, default: 0] += 1 }

        // Sequence numbers follow days ordered by date.
        let sequenceDays = tripDays.sorted { $0.day < $1.day }
        let sequenceOrder = Dictionary(sequenceDays.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let sequenceStops = stops.sorted {
            let leftDay = sequenceOrder[$0.tripDayID] ?? .max
            let rightDay = sequenceOrder[$1.tripDayID] ?? .max
            return leftDay == rightDay ? $0.orderIndex < $1.orderIndex : leftDay < rightDay
        }
        for (offset, stop) in sequenceStops.enumerated() where index.sequenceByStopID[stop.id] == nil {
            index.sequenceByStopID[stop.id] = offset + 1
        }

        // Incoming origins follow days ordered by date, then order index.
        let originDays = sequenceDays.sorted { $0.day == $1.day ? $0.orderIndex < $1.orderIndex : $0.day < $1.day }
        let originOrder = Dictionary(originDays.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let originStops = stops.sorted {
            let left = originOrder[$0.tripDayID] ?? .max
            let right = originOrder[$1.tripDayID] ?? .max
            return left == right ? $0.orderIndex < $1.orderIndex : left < right
        }
        let homeOrigin: TripPlanOrigin? = homeCities.first.flatMap { home in
            guard let latitude = home.latitude, let longitude = home.longitude else { return nil }
            return TripPlanOrigin(
                name: home.cityName.isEmpty ? "常居地" : home.cityName,
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            )
        }
        for (offset, stop) in originStops.enumerated() where !index.originResolvedStopIDs.contains(stop.id) {
            index.originResolvedStopIDs.insert(stop.id)
            if offset > 0,
               let latitude = originStops[offset - 1].latitude,
               let longitude = originStops[offset - 1].longitude {
                let previous = originStops[offset - 1]
                index.originByStopID[stop.id] = TripPlanOrigin(
                    name: previous.placeName ?? previous.address ?? previous.cityName ?? "上一站",
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                )
            } else if let homeOrigin {
                index.originByStopID[stop.id] = homeOrigin
            }
        }

        // Map content follows the same sequence and origins as the list.
        var coordinateHasher = Hasher()
        for stop in sequenceStops {
            guard let latitude = stop.latitude, let longitude = stop.longitude else { continue }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            index.mapStops.append(TripEditorMapStop(
                id: stop.id,
                dayID: stop.tripDayID,
                number: index.sequenceByStopID[stop.id] ?? 1,
                title: itemTitle(stop),
                coordinate: coordinate
            ))
            coordinateHasher.combine(stop.id)
            coordinateHasher.combine(latitude)
            coordinateHasher.combine(longitude)
            if let origin = index.originByStopID[stop.id] {
                index.mapLegs.append(TripEditorMapLeg(
                    id: stop.id,
                    from: origin.coordinate,
                    to: coordinate,
                    transportTypeRaw: stop.transportTypeRaw
                ))
            }
        }
        index.mapCoordinateKey = coordinateHasher.finalize()
        index.mapRouteKey = index.mapLegs.map(\.routeKey).joined(separator: ";")
        editorIndexBox.index = index
    }

    @ViewBuilder
    private func stopContent(_ stop: TripItem, group: CityGroup, day: TripDay, items: [TripItem]) -> some View {
        let isDragging = draggedItemID == stop.id
        ZStack {
            if isDragging {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.dfkAccent.opacity(0.07))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.dfkAccent.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                    }
            }

            VStack(spacing: 6) {
                if let origin = incomingOrigin(before: stop) {
                    incomingTransportRow(to: stop, from: origin)
                }
                TripSwipeDeleteContainer(
                    deleteLabel: "删除地点",
                    swipeEnabled: draggedItemID == nil && (swipingItemID == nil || swipingItemID == stop.id),
                    onSwipeStateChanged: { isActive in
                        if isActive {
                            swipingItemID = stop.id
                        } else if swipingItemID == stop.id {
                            swipingItemID = nil
                        }
                    }
                ) {
                    deleteStop(stop, in: items)
                } content: { selectionEnabled in
                    stopCard(
                        stop,
                        day: day,
                        isDragging: isDragging,
                        selectionEnabled: selectionEnabled,
                        onSelect: { placeTarget = PlaceTarget(day: day, item: stop) }
                    )
                }
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { updateItemDragFrame(stop.id, frame: proxy.frame(in: .global)) }
                        .onChange(of: proxy.frame(in: .global)) { _, frame in
                            updateItemDragFrame(stop.id, frame: frame)
                        }
                }
            }
            .background {
                if isDragging {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                }
            }
            .compositingGroup()
            .opacity(isDragging ? 0 : 1)
        }
        .zIndex(isDragging ? 100 : 0)
        .animation(.snappy(duration: 0.18), value: isDragging)
    }

    private var itemDropPlaceholder: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.dfkAccent.opacity(0.08))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        Color.dfkAccent.opacity(0.5),
                        style: StrokeStyle(lineWidth: 1.2, dash: [7, 5])
                    )
            }
        .frame(height: draggedItemID.flatMap { itemDragFrames[$0]?.height } ?? 80)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    private func incomingTransportRow(to destination: TripItem, from origin: TripPlanOrigin) -> some View {
        let hasTransport = destination.transportTypeRaw?.isEmpty == false
        let type = TransportType(rawValue: destination.transportTypeRaw ?? "")
        return Button {
            routeSelection = TripPlanRouteSelection(
                item: destination,
                origin: origin,
                destination: destination,
                transportTypeRaw: destination.transportTypeRaw,
                route: nil
            )
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TimelineTransportMarker(
                    icon: hasTransport ? (type?.icon ?? "arrow.triangle.swap") : "plus"
                )
                    .frame(width: 24)
                    // Lines up with the leg's first line.
                    .alignmentGuide(.firstTextBaseline) { dimensions in
                        dimensions[VerticalAlignment.center] + UIFont.preferredFont(forTextStyle: .subheadline).capHeight / 2
                    }
                tripTransportRowLabel(
                    summary: hasTransport ? tripPlanTransportSummary(destination: destination, origin: origin) : nil,
                    placeholder: "设置交通方式",
                    notes: destination.transportNotes
                )
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .padding(.leading, 28)
    }

    private func setTransportType(_ type: TransportType?, for destination: TripItem) {
        destination.transportTypeRaw = type?.rawValue
        markEdited()
    }

    private func stopCard(
        _ stop: TripItem,
        day: TripDay,
        isDragging: Bool,
        selectionEnabled: Bool,
        onSelect: @escaping () -> Void
    ) -> some View {
        return HStack(spacing: 12) {
            HStack(spacing: 12) {
                TripPlanSequenceMarker(
                    number: stopSequenceNumber(for: stop),
                    size: 36
                )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(itemTitle(stop)).font(.headline).foregroundStyle(.primary)
                    if let startTime = stop.startTime,
                       !editsPlan || startTime != Calendar.current.startOfDay(for: day.day) {
                        Text(startTime.formatted(.dateTime.hour().minute()))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let address = stop.address, !address.isEmpty, address != stop.placeName {
                        Text(address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !stop.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(stop.notes).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard selectionEnabled else { return }
                onSelect()
            }
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityLabel("拖动地点排序")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .overlay {
                    TripReorderDragSource(
                        isEnabled: swipingItemID == nil && (draggedItemID == nil || draggedItemID == stop.id),
                        isActive: draggedItemID == stop.id,
                        itemID: stop.id,
                        previewFrame: itemDragFrames[stop.id] ?? .zero,
                        onBegan: { beginSystemItemDrag(stop) },
                        onEnded: finishSystemItemDrag
                    )
                }
        }
        .frame(minHeight: 64)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            Color(uiColor: isDragging ? .systemBackground : .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private func dayItems(for day: TripDay) -> [TripItem] {
        allItems
            .filter { $0.tripDayID == day.id && (!editsPlan || $0.kindRaw == TripItemKind.stop.rawValue) }
            .sorted { $0.orderIndex < $1.orderIndex }
    }

    private func itemTitle(_ item: TripItem) -> String {
        return item.placeName ?? item.address ?? item.cityName ?? "足迹"
    }

    private func stopSequenceNumber(for stop: TripItem) -> Int {
        editorIndexBox.index.sequenceByStopID[stop.id] ?? 1
    }

    private func save(
        _ selection: TripPlaceSelection?,
        arrivalTime: Date?,
        notes: String,
        target: PlaceTarget
    ) {
        let previousCityKey = target.item.map {
            tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName)
        }
        let item = target.item ?? TripItem(tripDayID: target.day.id, kind: .stop, orderIndex: allItems.filter { $0.tripDayID == target.day.id }.count)
        if let selection {
            item.placeName = selection.name; item.address = selection.address
            item.latitude = selection.latitude; item.longitude = selection.longitude
            item.countryCode = selection.countryCode; item.countryName = selection.countryName
            item.cityName = selection.cityName; item.cityIdentifier = selection.cityIdentifier
            ensureCity(for: selection, day: target.day)
        }
        item.startTime = arrivalTime
        item.endTime = nil
        item.activityTypeValue = nil
        item.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.item == nil { context.insert(item) }
        if let selection, let previousCityKey,
           previousCityKey != tripCityIdentityKey(identifier: selection.cityIdentifier, countryCode: selection.countryCode, cityName: selection.cityName),
           !allItems.contains(where: {
               $0.tripDayID == target.day.id && $0.id != item.id &&
               tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) == previousCityKey
           }),
           let unused = allCities.first(where: {
               $0.tripDayID == target.day.id &&
               tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) == previousCityKey
           }) {
            context.delete(unused)
        }
        markEdited()
    }

    /// `cities` replaces the query results when the caller has inserted rows
    /// the query has not picked up yet.
    @discardableResult
    private func ensureCity(for place: TripPlaceSelection, day: TripDay, among cities: [TripDayCity]? = nil) -> TripDayCity? {
        let knownCities = cities ?? allCities
        let key = tripCityIdentityKey(identifier: place.cityIdentifier, countryCode: place.countryCode, cityName: place.cityName)
        guard !knownCities.contains(where: {
            $0.tripDayID == day.id &&
            tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) == key
        }) else { return nil }
        let city = TripDayCity(tripDayID: day.id, countryCode: place.countryCode, countryName: place.countryName, cityName: place.cityName, cityIdentifier: place.cityIdentifier, latitude: place.latitude, longitude: place.longitude, timeZoneIdentifier: place.timeZoneIdentifier, orderIndex: knownCities.filter { $0.tripDayID == day.id }.count)
        context.insert(city)
        return city
    }

    @MainActor
    private func enrichMissingCityIdentifiers() async {
        let dayIDs = Set(days.map(\.id))
        var changed = false
        for city in allCities where dayIDs.contains(city.tripDayID) && city.cityIdentifier?.isEmpty != false {
            guard let latitude = city.latitude, let longitude = city.longitude,
                  let identifier = await TripCityIdentityResolver.shared.identifier(
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    cityName: city.cityName,
                    countryCode: city.countryCode
                  ), !identifier.isEmpty else { continue }
            // Only real identifiers are written, so merely opening the editor
            // leaves no unsaved change behind.
            city.cityIdentifier = identifier
            changed = true
        }
        for item in allItems where dayIDs.contains(item.tripDayID) && item.cityIdentifier?.isEmpty != false {
            guard let latitude = item.latitude, let longitude = item.longitude,
                  let cityName = item.cityName, !cityName.isEmpty,
                  let identifier = await TripCityIdentityResolver.shared.identifier(
                    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    cityName: cityName,
                    countryCode: item.countryCode ?? ""
                  ), !identifier.isEmpty else { continue }
            item.cityIdentifier = identifier
            changed = true
        }
        if changed { try? context.save() }
    }

    private func cityGroups(day: TripDay, items: [TripItem]) -> [CityGroup] {
        let stops = items.filter { $0.kindRaw == TripItemKind.stop.rawValue }
        let storedCities = editorIndexBox.index.citiesByDay[day.id] ?? []
        var storedByKey: [String: TripDayCity] = [:]
        for city in storedCities {
            let key = tripCityIdentityKey(identifier: city.cityIdentifier, countryCode: city.countryCode, cityName: city.cityName)
            if storedByKey[key] == nil { storedByKey[key] = city }
        }
        var groups: [CityGroup] = []
        var representedKeys = Set<String>()
        for stop in stops {
            let name = stop.cityName.flatMap { $0.isEmpty ? nil : $0 } ?? "未识别城市"
            let key = tripCityIdentityKey(identifier: stop.cityIdentifier, countryCode: stop.countryCode, cityName: name)
            representedKeys.insert(key)
            if groups.last?.key == key {
                groups[groups.count - 1].stops.append(stop)
            } else {
                groups.append(CityGroup(
                    id: "\(key)#\(groups.count)", key: key, name: name,
                    storedCityID: storedByKey[key]?.id, stops: [stop]
                ))
            }
        }
        var appendedEmptyKeys = Set<String>()
        for city in storedCities {
            let key = tripCityIdentityKey(identifier: city.cityIdentifier, countryCode: city.countryCode, cityName: city.cityName)
            guard !representedKeys.contains(key), appendedEmptyKeys.insert(key).inserted else { continue }
            groups.append(CityGroup(
                id: "\(key)#empty", key: key, name: city.cityName,
                storedCityID: city.id, stops: []
            ))
        }
        return groups
    }

    private func incomingOrigin(before stop: TripItem) -> TripPlanOrigin? {
        editorIndexBox.index.originByStopID[stop.id]
    }

    private func deleteStop(_ stop: TripItem, in items: [TripItem]) {
        context.delete(stop)
        normalize(items.filter { $0.id != stop.id })
        markEdited()
    }

    private func migrateLegacyPlannedTransports() {
        guard editsPlan else { return }
        let orderedDays = days.sorted { $0.day == $1.day ? $0.orderIndex < $1.orderIndex : $0.day < $1.day }
        let order = Dictionary(uniqueKeysWithValues: orderedDays.enumerated().map { ($0.element.id, $0.offset) })
        let ordered = allItems.filter { order[$0.tripDayID] != nil }.sorted {
            let left = order[$0.tripDayID] ?? .max
            let right = order[$1.tripDayID] ?? .max
            return left == right ? $0.orderIndex < $1.orderIndex : left < right
        }
        let legacy = ordered.filter { $0.kindRaw == TripItemKind.transport.rawValue }
        guard !legacy.isEmpty else { return }
        for transport in legacy {
            guard let index = ordered.firstIndex(where: { $0.id == transport.id }),
                  let destination = ordered.dropFirst(index + 1).first(where: { $0.kindRaw == TripItemKind.stop.rawValue }) else {
                context.delete(transport)
                continue
            }
            destination.transportTypeRaw = transport.transportTypeRaw
            destination.lineName = transport.lineName
            context.delete(transport)
        }
        for day in orderedDays { normalize(dayItems(for: day)) }
        try? context.save()
    }

    private func updateItemDragFrame(_ id: UUID, frame: CGRect) {
        guard draggedItemID != id, frame.height > 1 else { return }
        itemDragFrames[id] = frame
    }

    private func isCollapsedDragSource(_ item: TripItem) -> Bool {
        draggedItemID == item.id && (
            dropTargetDayID != item.tripDayID || dropTargetBeforeItemID != item.id
        )
    }

    private func beginSystemItemDrag(_ item: TripItem) -> Bool {
        guard draggedItemID == nil, swipingItemID == nil else { return false }
        draggedItemID = item.id
        dropTargetDayID = item.tripDayID
        dropTargetBeforeItemID = item.id
        return true
    }

    private func setSystemDropTarget(dayID: UUID, beforeItemID: UUID?) {
        guard draggedItemID != nil else { return }
        if dropTargetDayID != dayID || dropTargetBeforeItemID != beforeItemID {
            withAnimation(.snappy(duration: 0.16)) {
                dropTargetDayID = dayID
                dropTargetBeforeItemID = beforeItemID
            }
        }
    }

    private func performSystemItemDrop(dayID: UUID, beforeItemID: UUID?) -> Bool {
        guard let targetDay = days.first(where: { $0.id == dayID }) else {
            finishSystemItemDrag()
            return false
        }
        let changed = performItemDrop(on: targetDay, before: beforeItemID)
        finishSystemItemDrag()
        return changed
    }

    private func finishSystemItemDrag() {
        dropTargetDayID = nil
        dropTargetBeforeItemID = nil
        draggedItemID = nil
    }

    @discardableResult
    private func performItemDrop(on targetDay: TripDay, before targetID: UUID?) -> Bool {
        defer { draggedItemID = nil }
        guard let draggedItemID,
              let draggedItem = allItems.first(where: { $0.id == draggedItemID }) else { return false }

        let sourceDayID = draggedItem.tripDayID
        let sourceItems = allItems.filter { $0.tripDayID == sourceDayID && $0.kindRaw == TripItemKind.stop.rawValue }.sorted { $0.orderIndex < $1.orderIndex }
        guard sourceItems.contains(where: { $0.id == draggedItemID }) else { return false }

        let movingItems = [draggedItem]
        let movingIDs = Set(movingItems.map(\.id))
        if let targetID, movingIDs.contains(targetID) { return true }

        let remainingSource = sourceItems.filter { !movingIDs.contains($0.id) }
        var targetItems = sourceDayID == targetDay.id
            ? remainingSource
            : allItems.filter { $0.tripDayID == targetDay.id && $0.kindRaw == TripItemKind.stop.rawValue }.sorted { $0.orderIndex < $1.orderIndex }

        var insertionIndex = targetID.flatMap { id in targetItems.firstIndex(where: { $0.id == id }) } ?? targetItems.count
        insertionIndex = min(insertionIndex, targetItems.count)
        movingItems.forEach { $0.tripDayID = targetDay.id }
        targetItems.insert(contentsOf: movingItems, at: insertionIndex)

        if sourceDayID != targetDay.id { normalize(remainingSource) }
        normalize(targetItems)
        ensureCity(for: draggedItem, day: targetDay)
        removeUnusedCity(for: draggedItem, fromDayID: sourceDayID, excluding: movingIDs)
        markEdited()
        return true
    }

    @discardableResult
    private func ensureCity(for item: TripItem, day: TripDay, among cities: [TripDayCity]? = nil) -> TripDayCity? {
        guard let cityName = item.cityName, !cityName.isEmpty else { return nil }
        let knownCities = cities ?? allCities
        let countryCode = item.countryCode ?? ""
        let key = tripCityIdentityKey(identifier: item.cityIdentifier, countryCode: countryCode, cityName: cityName)
        guard !knownCities.contains(where: {
            $0.tripDayID == day.id &&
            tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) == key
        }) else { return nil }
        let city = TripDayCity(
            tripDayID: day.id,
            countryCode: countryCode,
            countryName: item.countryName ?? "",
            cityName: cityName,
            cityIdentifier: item.cityIdentifier,
            latitude: item.latitude,
            longitude: item.longitude,
            orderIndex: knownCities.filter { $0.tripDayID == day.id }.count
        )
        context.insert(city)
        return city
    }

    private func removeUnusedCity(for item: TripItem, fromDayID dayID: UUID, excluding movedIDs: Set<UUID>) {
        guard dayID != item.tripDayID, let cityName = item.cityName else { return }
        let key = tripCityIdentityKey(identifier: item.cityIdentifier, countryCode: item.countryCode, cityName: cityName)
        let stillUsed = allItems.contains {
            $0.tripDayID == dayID && !movedIDs.contains($0.id) &&
            tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) == key
        }
        guard !stillUsed,
              let unused = allCities.first(where: {
                  $0.tripDayID == dayID &&
                  tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) == key
              }) else { return }
        context.delete(unused)
    }

    private func normalize(_ items: [TripItem]) { items.enumerated().forEach { $0.element.orderIndex = $0.offset } }

    /// Anything not yet saved: rows changed in the draft store, or the
    /// fields kept in view state until save.
    private var hasUnsavedChanges: Bool {
        if context.hasChanges { return true }
        let calendar = Calendar.autoupdatingCurrent
        return title != trip.title
            || notes != trip.notes
            || activityTypeValue != trip.activityTypeValue
            || hasPlannedDates != trip.datesUserEdited
            || startDay != calendar.startOfDay(for: trip.plannedStartDay)
            || endDay != calendar.startOfDay(for: trip.plannedEndDay)
    }

    private func markEdited() {
        trip.citiesUserEdited = true
        trip.updatedAt = Date()
    }

    private var requestedPlanDayCount: Int {
        tripDates(from: startDay, through: endDay).count
    }

    private var planDayCountBinding: Binding<Int> {
        Binding(
            get: { requestedPlanDayCount },
            set: { count in
                let resolvedCount = max(1, count)
                if resolvedCount > days.count {
                    for index in days.count..<resolvedCount {
                        let date = Calendar.autoupdatingCurrent.date(
                            byAdding: .day,
                            value: index,
                            to: Calendar.autoupdatingCurrent.startOfDay(for: trip.plannedStartDay)
                        ) ?? trip.plannedStartDay
                        context.insert(TripDay(tripID: trip.id, day: date, orderIndex: index))
                    }
                }
                endDay = Calendar.autoupdatingCurrent.date(
                    byAdding: .day,
                    value: resolvedCount - 1,
                    to: Calendar.autoupdatingCurrent.startOfDay(for: startDay)
                ) ?? startDay
            }
        )
    }

    private var shortenedPlanMessage: String {
        let removedDays = Array(days.dropFirst(requestedPlanDayCount))
        let index = editorIndexBox.index
        let cityCount = removedDays.reduce(0) { $0 + (index.citiesByDay[$1.id]?.count ?? 0) }
        let itemCount = removedDays.reduce(0) { $0 + (index.itemCountByDay[$1.id] ?? 0) }
        return "将移除最后\(removedDays.count)天、\(cityCount)座城市安排和\(itemCount)个地点或交通。原始足迹与交通不会改变。"
    }

    private func attemptSave() {
        guard !isSaving else { return }
        if editsPlan, requestedPlanDayCount < days.count {
            confirmingShorterPlan = true
        } else {
            save()
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        if commitDraft() {
            didCommitDraft = true
            dismiss()
        } else {
            isSaving = false
            saveError = "你的修改还在当前页面，请稍后再试。"
        }
    }

    /// Writes the draft to the trip store. Shared by the save button and by
    /// applying an AI suggestion, which saves without leaving the editor.
    @discardableResult
    private func commitDraft() -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode != .itinerary {
            trip.notes = notes
            trip.activityTypeValue = activityTypeValue
            if trimmedTitle.isEmpty {
                trip.titleUserEdited = false
            } else if titleWasEdited, trimmedTitle != trip.title {
                trip.titleUserEdited = true
            }
            trip.title = trimmedTitle.isEmpty ? trip.title : trimmedTitle
        }
        if !editsPlan {
            updateHistoricalDateRange()
        } else {
            let titleDayIDs = Set(days.prefix(requestedPlanDayCount).map(\.id))
            if mode != .itinerary {
                updatePlannedDateRange()
            }
            if !trip.titleUserEdited {
                // Read the draft itself: rows inserted in this pass (for example
                // by an applied AI suggestion) may not be in the query yet.
                let draftCities = (try? context.fetch(FetchDescriptor<TripDayCity>())) ?? allCities
                let orderedCityNames = days.filter { titleDayIDs.contains($0.id) }.flatMap { day in
                    draftCities.filter { $0.tripDayID == day.id }.sorted { $0.orderIndex < $1.orderIndex }
                }.map(\.cityName)
                trip.title = tripAutomaticTitle(cityNames: orderedCityNames, dayCount: requestedPlanDayCount)
            }
        }
        trip.updatedAt = Date()
        do {
            try context.save()
            return true
        } catch {
            return false
        }
    }

    private func updatePlannedDateRange() {
        let calendar = Calendar.autoupdatingCurrent
        let oldStart = calendar.startOfDay(for: trip.plannedStartDay)
        let oldEnd = calendar.startOfDay(for: trip.plannedEndDay)
        let newStart = calendar.startOfDay(for: startDay)
        let newEnd = max(newStart, calendar.startOfDay(for: endDay))
        let offset = calendar.dateComponents([.day], from: oldStart, to: newStart).day ?? 0

        let existingDays = days
        for day in existingDays {
            day.day = calendar.date(byAdding: .day, value: offset, to: day.day) ?? day.day
            for item in allItems.filter({ $0.tripDayID == day.id }) {
                item.startTime = item.startTime.flatMap { calendar.date(byAdding: .day, value: offset, to: $0) }
                item.endTime = item.endTime.flatMap { calendar.date(byAdding: .day, value: offset, to: $0) }
            }
        }

        let newCount = tripDates(from: newStart, through: newEnd).count
        if newCount < existingDays.count {
            let removed = existingDays.dropFirst(newCount)
            let removedIDs = Set(removed.map(\.id))
            allCities.filter { removedIDs.contains($0.tripDayID) }.forEach(context.delete)
            allItems.filter { removedIDs.contains($0.tripDayID) }.forEach(context.delete)
            removed.forEach(context.delete)
        } else if newCount > existingDays.count {
            for index in existingDays.count..<newCount {
                let date = calendar.date(byAdding: .day, value: index, to: newStart) ?? newEnd
                context.insert(TripDay(tripID: trip.id, day: date, orderIndex: index))
            }
        }

        existingDays.prefix(newCount).enumerated().forEach { index, day in day.orderIndex = index }
        trip.plannedStartDay = newStart
        trip.plannedEndDay = newEnd
        trip.datesUserEdited = hasPlannedDates
        if oldStart != newStart || oldEnd != newEnd {
            trip.actualEndedAt = nil
            trip.endReasonRaw = nil
        }
    }

    private func updateHistoricalDateRange() {
        let calendar = Calendar.autoupdatingCurrent
        let start = calendar.startOfDay(for: startDay)
        let end = max(start, calendar.startOfDay(for: endDay))
        trip.plannedStartDay = start
        trip.plannedEndDay = end
        trip.datesUserEdited = true

        let existingDays = allDays.filter { $0.tripID == trip.id }
        let retainedDays = existingDays.filter { day in
            let value = calendar.startOfDay(for: day.day)
            return value >= start && value <= end
        }
        let removedDayIDs = Set(existingDays.filter { day in
            let value = calendar.startOfDay(for: day.day)
            return value < start || value > end
        }.map(\.id))
        allCities.filter { removedDayIDs.contains($0.tripDayID) }.forEach(context.delete)
        allItems.filter { removedDayIDs.contains($0.tripDayID) }.forEach(context.delete)
        existingDays.filter { removedDayIDs.contains($0.id) }.forEach(context.delete)

        var resultingDays = retainedDays
        var cursor = start
        while cursor <= end {
            if !resultingDays.contains(where: { calendar.isDate($0.day, inSameDayAs: cursor) }) {
                let day = TripDay(tripID: trip.id, day: cursor)
                context.insert(day)
                resultingDays.append(day)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        for (index, day) in resultingDays.sorted(by: { $0.day < $1.day }).enumerated() {
            day.orderIndex = index
        }
    }

    struct CityGroup: Identifiable {
        let id: String
        let key: String
        let name: String
        let storedCityID: UUID?
        var stops: [TripItem]
    }
    struct PlaceTarget: Identifiable { let id = UUID(); let day: TripDay; let item: TripItem? }

}

// MARK: - Itinerary map

extension TripEditorView {
    fileprivate var showsItineraryMap: Bool {
        editsPlan && mode != .basic
    }

    @ViewBuilder
    fileprivate var itineraryMapHeader: some View {
        if isItineraryMapExpanded {
            itineraryMap
                .frame(height: 240)
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        withAnimation(.snappy) { isItineraryMapExpanded = false }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.footnote.weight(.semibold))
                            .frame(width: 32, height: 32)
                            .background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                    .accessibilityLabel("收起地图")
                }
                .transition(.move(edge: .top).combined(with: .opacity))
        } else {
            Button {
                withAnimation(.snappy) { isItineraryMapExpanded = true }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "map")
                    Text("显示地图")
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.dfkAccent)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    /// Draft stops and legs, updated live as the itinerary is edited. Stops of
    /// the day at the top of the list stand out; tapping a stop edits it.
    private var itineraryMap: some View {
        let index = editorIndexBox.index
        let focusedDayID = visibleMapDayID
        return Map(position: $itineraryMapPosition) {
            ForEach(index.mapLegs) { leg in
                if let route = itineraryRoutes[leg.routeKey] {
                    MapPolyline(route.polyline)
                        .browseStroke(opacity: 0.78, style: StrokeStyle(lineWidth: 5))
                } else {
                    MapPolyline(coordinates: [leg.from, leg.to])
                        .browseStroke(
                            opacity: 0.5,
                            style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [5, 5])
                        )
                }
            }
            ForEach(index.mapStops) { stop in
                Annotation(stop.title, coordinate: stop.coordinate) {
                    Button {
                        if let day = days.first(where: { $0.id == stop.dayID }),
                           let item = allItems.first(where: { $0.id == stop.id }) {
                            placeTarget = PlaceTarget(day: day, item: item)
                        }
                    } label: {
                        TripPlanSequenceMarker(
                            number: stop.number,
                            size: ContinuousTimelineLayout.markerSize,
                            isEmphasized: focusedDayID == nil || stop.dayID == focusedDayID,
                            tint: .dfkAccent
                        )
                        .padding(6)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .browseMapStyle(elevation: .realistic)
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onAppear { fitItineraryMap(animated: false) }
    }

    /// Frames the day at the top of the list, or the whole trip when that day
    /// has no located stops.
    fileprivate func fitItineraryMap(animated: Bool) {
        let stops = editorIndexBox.index.mapStops
        let dayStops = visibleMapDayID.map { dayID in stops.filter { $0.dayID == dayID } } ?? []
        let coordinates = (dayStops.isEmpty ? stops : dayStops).map(\.coordinate)
        guard !coordinates.isEmpty else { return }
        let position: MapCameraPosition
        if coordinates.count == 1, let coordinate = coordinates.first {
            position = .region(MKCoordinateRegion(
                center: coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
            ))
        } else {
            let rect = coordinates.reduce(MKMapRect.null) { rect, coordinate in
                let point = MKMapPoint(coordinate)
                return rect.union(MKMapRect(x: point.x, y: point.y, width: 0, height: 0))
            }
            position = .rect(rect.insetBy(dx: -rect.width * 0.25 - 500, dy: -rect.height * 0.3 - 500))
        }
        if animated {
            withAnimation(.snappy) { itineraryMapPosition = position }
        } else {
            itineraryMapPosition = position
        }
    }

    /// Loads road routes for legs that have a transport type, the same way
    /// the trip detail map does; legs already loaded are kept.
    fileprivate func loadItineraryRoutes() async {
        let legs = editorIndexBox.index.mapLegs.filter { $0.transportTypeRaw?.isEmpty == false }
        let wantedKeys = Set(legs.map(\.routeKey))
        itineraryRoutes = itineraryRoutes.filter { wantedKeys.contains($0.key) }
        for leg in legs where itineraryRoutes[leg.routeKey] == nil {
            guard !Task.isCancelled else { return }
            // A preview: stored routes are good enough and spare requests
            // while the itinerary is being rearranged.
            let routes = await TencentTripDirections.routes(
                from: leg.from,
                to: leg.to,
                transportTypeRaw: leg.transportTypeRaw,
                prefersStoredRoutes: true
            )
            guard !Task.isCancelled, !routes.isEmpty else { continue }
            let selected = TripRouteOptionSelectionStore.selectedIndex(for: leg.id, optionCount: routes.count)
            itineraryRoutes[leg.routeKey] = routes[selected]
        }
    }
}

// MARK: - AI planning

/// Value copy of every itinerary row of a trip, used to undo an applied AI
/// suggestion. IDs are kept so references to stops stay valid after undo.
private struct TripAIDraftBackup {
    struct Item {
        let id: UUID
        let tripDayID: UUID
        let kindRaw: String
        let orderIndex: Int
        let stopScopeRaw: String?
        let countryCode: String?
        let countryName: String?
        let cityName: String?
        let cityIdentifier: String?
        let placeID: UUID?
        let placeName: String?
        let address: String?
        let latitude: Double?
        let longitude: Double?
        let startTime: Date?
        let endTime: Date?
        let activityTypeValue: String?
        let transportTypeRaw: String?
        let lineName: String?
        let startLocationName: String?
        let endLocationName: String?
        let notes: String
        let sourceFootprintID: UUID?
        let sourceTransportRecordID: UUID?
        let planStatusRaw: String

        init(_ item: TripItem) {
            id = item.id; tripDayID = item.tripDayID; kindRaw = item.kindRaw; orderIndex = item.orderIndex
            stopScopeRaw = item.stopScopeRaw; countryCode = item.countryCode; countryName = item.countryName
            cityName = item.cityName; cityIdentifier = item.cityIdentifier; placeID = item.placeID
            placeName = item.placeName; address = item.address; latitude = item.latitude; longitude = item.longitude
            startTime = item.startTime; endTime = item.endTime; activityTypeValue = item.activityTypeValue
            transportTypeRaw = item.transportTypeRaw; lineName = item.lineName
            startLocationName = item.startLocationName; endLocationName = item.endLocationName
            notes = item.notes; sourceFootprintID = item.sourceFootprintID
            sourceTransportRecordID = item.sourceTransportRecordID; planStatusRaw = item.planStatusRaw
        }

        func restore(into item: TripItem) {
            item.tripDayID = tripDayID; item.kindRaw = kindRaw; item.orderIndex = orderIndex
            item.stopScopeRaw = stopScopeRaw; item.countryCode = countryCode; item.countryName = countryName
            item.cityName = cityName; item.cityIdentifier = cityIdentifier; item.placeID = placeID
            item.placeName = placeName; item.address = address; item.latitude = latitude; item.longitude = longitude
            item.startTime = startTime; item.endTime = endTime; item.activityTypeValue = activityTypeValue
            item.transportTypeRaw = transportTypeRaw; item.lineName = lineName
            item.startLocationName = startLocationName; item.endLocationName = endLocationName
            item.notes = notes; item.sourceFootprintID = sourceFootprintID
            item.sourceTransportRecordID = sourceTransportRecordID; item.planStatusRaw = planStatusRaw
        }
    }

    struct City {
        let id: UUID
        let tripDayID: UUID
        let countryCode: String
        let countryName: String
        let cityName: String
        let cityIdentifier: String?
        let latitude: Double?
        let longitude: Double?
        let timeZoneIdentifier: String?
        let orderIndex: Int
        let notes: String
        let isUserEdited: Bool

        init(_ city: TripDayCity) {
            id = city.id; tripDayID = city.tripDayID; countryCode = city.countryCode; countryName = city.countryName
            cityName = city.cityName; cityIdentifier = city.cityIdentifier; latitude = city.latitude
            longitude = city.longitude; timeZoneIdentifier = city.timeZoneIdentifier; orderIndex = city.orderIndex
            notes = city.notes; isUserEdited = city.isUserEdited
        }

        func restore(into city: TripDayCity) {
            city.tripDayID = tripDayID; city.countryCode = countryCode; city.countryName = countryName
            city.cityName = cityName; city.cityIdentifier = cityIdentifier; city.latitude = latitude
            city.longitude = longitude; city.timeZoneIdentifier = timeZoneIdentifier; city.orderIndex = orderIndex
            city.notes = notes; city.isUserEdited = isUserEdited
        }
    }

    let dayIDs: Set<UUID>
    let items: [Item]
    let cities: [City]
}

extension TripEditorView {
    fileprivate var showsAIPlannerButton: Bool {
        editsPlan && mode == .itinerary
    }

    fileprivate var aiPlannerButton: some View {
        Button(action: requestAIPlanner) {
            Label("智能优化行程", systemImage: "sparkles")
                .font(.headline)
                .padding(.horizontal, 28)
        }
        .dfkPrimaryActionButtonStyle()
        .buttonBorderShape(.capsule)
        .tint(Color.dfkAccent)
        .disabled(isSaving || draggedItemID != nil)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func requestAIPlanner() {
        guard isAiAssistantEnabled else {
            showingAINotEnabledAlert = true
            return
        }
        presentAIPlanner()
    }

    fileprivate func presentAIPlanner() {
        aiPlannerSession = TripAIPlannerSession(
            tripID: trip.id,
            rowsProvider: { aiItineraryRows() },
            applier: { messageID, plan in await applyAIPlan(plan, messageID: messageID) }
        )
    }

    // MARK: Draft reads

    /// The query results lag behind inserts made in the same pass, so AI
    /// planning reads the draft context directly.
    private func draftTripDays() -> [TripDay] {
        let tripID = trip.id
        let descriptor = FetchDescriptor<TripDay>(predicate: #Predicate { $0.tripID == tripID })
        return ((try? context.fetch(descriptor)) ?? []).sorted { $0.day < $1.day }
    }

    private func draftItems(dayIDs: [UUID]) -> [TripItem] {
        let descriptor = FetchDescriptor<TripItem>(predicate: #Predicate { dayIDs.contains($0.tripDayID) })
        return (try? context.fetch(descriptor)) ?? []
    }

    private func draftCities(dayIDs: [UUID]) -> [TripDayCity] {
        let descriptor = FetchDescriptor<TripDayCity>(predicate: #Predicate { dayIDs.contains($0.tripDayID) })
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Flat copies only; grouping and sorting happen off the main actor.
    private func aiItineraryRows() -> TripAIItineraryRows {
        let planDays = Array(draftTripDays().prefix(requestedPlanDayCount))
        let dayIDs = planDays.map(\.id)
        let calendar = Calendar.autoupdatingCurrent
        return TripAIItineraryRows(
            tripID: trip.id,
            title: trip.title,
            notes: trip.notes,
            activityName: trip.activityTypeValue.flatMap { value in
                activityStyles.first { $0.id == value || $0.name == value }?.name
            },
            homeCityName: homeCities.first?.cityName,
            homeLatitude: homeCities.first?.latitude,
            homeLongitude: homeCities.first?.longitude,
            isActive: trip.state == .active,
            days: planDays.enumerated().map { index, day in
                TripAIItineraryRows.Day(
                    id: day.id,
                    day: day.day,
                    displayDate: hasPlannedDates ? calendar.date(byAdding: .day, value: index, to: startDay) : nil
                )
            },
            items: draftItems(dayIDs: dayIDs).map {
                TripAIItineraryRows.Item(
                    id: $0.id,
                    tripDayID: $0.tripDayID,
                    kindRaw: $0.kindRaw,
                    orderIndex: $0.orderIndex,
                    placeName: $0.placeName,
                    address: $0.address,
                    cityName: $0.cityName,
                    latitude: $0.latitude,
                    longitude: $0.longitude,
                    transportTypeRaw: $0.transportTypeRaw,
                    startTime: $0.startTime,
                    notes: $0.notes,
                    planStatusRaw: $0.planStatusRaw
                )
            },
            cities: draftCities(dayIDs: dayIDs).map {
                TripAIItineraryRows.City(
                    tripDayID: $0.tripDayID,
                    orderIndex: $0.orderIndex,
                    name: $0.cityName,
                    countryName: $0.countryName,
                    latitude: $0.latitude,
                    longitude: $0.longitude
                )
            }
        )
    }

    // MARK: Apply

    /// Applies a resolved AI plan to the editor's draft, using the same city
    /// bookkeeping as manual edits. Nothing is saved until the editor's 保存.
    private func applyAIPlan(_ plan: TripAIResolvedPlan, messageID: UUID) async -> TripAIApplyOutcome {
        var outcome = TripAIApplyOutcome()
        let tripDays = draftTripDays()
        let dayByID = Dictionary(tripDays.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allDayIDs = tripDays.map(\.id)

        // 1. Find every new place before touching the draft, so a failed
        // search never leaves a half-applied itinerary behind.
        var newPlaces: [String: TripPlaceSelection] = [:]
        // A "new" place that turns out to be a stop already in the trip uses
        // that stop; when the plan already keeps that stop it is dropped.
        var existingForNewEntry: [String: UUID] = [:]
        var droppedNewEntries = Set<String>()
        let planReferencedIDs = Set(plan.days.flatMap(\.entries).compactMap(\.existingItemID))
        var claimedIDs = planReferencedIDs
        let search = PlacePickerViewModel()
        let referenceCities = draftCities(dayIDs: allDayIDs)
        let referenceItems = draftItems(dayIDs: allDayIDs)
        let referenceStops = referenceItems.filter { $0.kindRaw == TripItemKind.stop.rawValue }
        for (dayOffset, planDay) in plan.days.enumerated() {
            for (entryOffset, entry) in planDay.entries.enumerated() where entry.existingItemID == nil {
                let key = "\(dayOffset)-\(entryOffset)"
                guard let selection = await findAIPlace(
                    entry,
                    in: planDay,
                    search: search,
                    cities: referenceCities,
                    items: referenceItems
                ) else {
                    outcome.unresolvedNames.append(entry.name)
                    continue
                }
                if let duplicate = existingAIStop(matching: selection, aiName: entry.name, among: referenceStops) {
                    outcome.existingNames[entry.name] = itemTitle(duplicate)
                    if claimedIDs.insert(duplicate.id).inserted {
                        existingForNewEntry[key] = duplicate.id
                        outcome.keptItemIDs.insert(duplicate.id)
                    } else {
                        droppedNewEntries.insert(key)
                    }
                } else {
                    newPlaces[key] = selection
                    outcome.addedNames[entry.name] = selection.name
                }
            }
        }

        // A replay must never silently become a partial itinerary.
        guard outcome.unresolvedNames.isEmpty else {
            outcome.errorMessage = "未能恢复「\(outcome.unresolvedNames.joined(separator: "」「"))」，本次未应用任何调整。"
            return outcome
        }

        // 2. Keep the itinerary as it is now, for undo or a failed save.
        let backup = makeAIBackup(dayIDs: allDayIDs)

        // 3. Rebuild the listed days.
        let calendar = Calendar.autoupdatingCurrent
        let stopKind = TripItemKind.stop.rawValue
        let existingItems = draftItems(dayIDs: allDayIDs)
        let itemByID = Dictionary(existingItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stopKeysBefore = Dictionary(grouping: existingItems.filter { $0.kindRaw == stopKind }, by: \.tripDayID)
            .mapValues { Set($0.map { tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) }) }
        let referencedIDs = planReferencedIDs.union(existingForNewEntry.values)
        var deletedIDs = Set<UUID>()
        var insertedItems: [TripItem] = []
        var affectedDayIDs = Set<UUID>()
        var newPlaceByItemID: [UUID: TripPlaceSelection] = [:]
        /// Transport the plan set, with the value it replaced.
        var transportChanges: [UUID: String?] = [:]

        for id in plan.removedItemIDs {
            guard let item = itemByID[id], item.planStatusRaw != "completed", !referencedIDs.contains(id) else { continue }
            affectedDayIDs.insert(item.tripDayID)
            deletedIDs.insert(id)
            context.delete(item)
        }

        for (dayOffset, planDay) in plan.days.enumerated() {
            guard let day = dayByID[planDay.dayID] else { continue }
            affectedDayIDs.insert(day.id)
            let currentStops = existingItems
                .filter { $0.tripDayID == day.id && $0.kindRaw == stopKind && !deletedIDs.contains($0.id) }
                .sorted { $0.orderIndex < $1.orderIndex }
            // Visited stops the plan left out stay where they were.
            var ordered = currentStops.filter { $0.planStatusRaw == "completed" && !referencedIDs.contains($0.id) }

            for (entryOffset, entry) in planDay.entries.enumerated() {
                let entryKey = "\(dayOffset)-\(entryOffset)"
                if droppedNewEntries.contains(entryKey) { continue }
                let item: TripItem
                if let id = entry.existingItemID ?? existingForNewEntry[entryKey] {
                    guard let existing = itemByID[id], !deletedIDs.contains(id) else { continue }
                    if existing.tripDayID != day.id {
                        affectedDayIDs.insert(existing.tripDayID)
                        existing.tripDayID = day.id
                    }
                    item = existing
                } else {
                    guard let selection = newPlaces[entryKey] else { continue }
                    item = TripItem(tripDayID: day.id, kind: .stop)
                    item.placeName = selection.name; item.address = selection.address
                    item.latitude = selection.latitude; item.longitude = selection.longitude
                    item.countryCode = selection.countryCode; item.countryName = selection.countryName
                    item.cityName = selection.cityName; item.cityIdentifier = selection.cityIdentifier
                    context.insert(item)
                    insertedItems.append(item)
                    newPlaceByItemID[item.id] = selection
                }

                switch entry.transport {
                case .set(let raw):
                    if item.transportTypeRaw != raw {
                        // updateValue keeps a nil previous value, which assignment would drop.
                        transportChanges.updateValue(item.transportTypeRaw, forKey: item.id)
                    }
                    item.transportTypeRaw = raw
                case .clear:
                    item.transportTypeRaw = nil
                case .keep:
                    break
                }
                switch entry.arrivalMinutes {
                case .set(let minutes):
                    item.startTime = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day.day)
                    item.endTime = nil
                case .clear:
                    item.startTime = nil
                    item.endTime = nil
                case .keep:
                    break
                }
                switch entry.notes {
                case .set(let text): item.notes = text
                case .clear: item.notes = ""
                case .keep: break
                }
                ordered.append(item)
            }

            // Never drop a stop silently: anything still on this day that the
            // plan neither kept, moved nor removed stays at the end.
            let orderedIDs = Set(ordered.map(\.id))
            // Stops a later day of the plan takes over are moved there instead.
            ordered += currentStops.filter {
                !orderedIDs.contains($0.id) && !referencedIDs.contains($0.id) && $0.tripDayID == day.id
            }
            normalize(ordered)
        }

        // Days that only lost stops keep their remaining order.
        let listedDayIDs = Set(plan.days.map(\.dayID))
        let liveItems = existingItems.filter { !deletedIDs.contains($0.id) } + insertedItems
        for dayID in affectedDayIDs.subtracting(listedDayIDs) {
            normalize(liveItems.filter { $0.tripDayID == dayID && $0.kindRaw == stopKind }.sorted { $0.orderIndex < $1.orderIndex })
        }

        // A self-powered leg the AI set must fit the real distance from the
        // previous stop (or the home city for the first stop), which is only
        // known once new places are found.
        outcome.adjustmentNotes = revertImplausibleTransports(
            transportChanges,
            orderedDays: tripDays,
            items: liveItems.filter { $0.kindRaw == stopKind }
        )

        // 4. Day cities follow the stops, as manual edits do: add cities that
        // gained a stop, drop cities whose last stop left. Cities planned
        // without stops are left alone.
        var knownCities = draftCities(dayIDs: allDayIDs)
        for dayID in affectedDayIDs {
            guard let day = dayByID[dayID] else { continue }
            let stops = liveItems.filter { $0.tripDayID == dayID && $0.kindRaw == stopKind }.sorted { $0.orderIndex < $1.orderIndex }
            for stop in stops {
                let inserted = newPlaceByItemID[stop.id].flatMap { ensureCity(for: $0, day: day, among: knownCities) }
                    ?? ensureCity(for: stop, day: day, among: knownCities)
                if let inserted { knownCities.append(inserted) }
            }
            let keysNow = Set(stops.map { tripCityIdentityKey(identifier: $0.cityIdentifier, countryCode: $0.countryCode, cityName: $0.cityName) })
            let keysLost = (stopKeysBefore[dayID] ?? []).subtracting(keysNow)
            for city in knownCities where city.tripDayID == dayID
                && keysLost.contains(tripCityIdentityKey(identifier: city.cityIdentifier, countryCode: city.countryCode, cityName: city.cityName)) {
                context.delete(city)
            }
        }

        // 5. The change stays in the editor's draft like a manual edit: the
        // editor's 保存 commits it and 取消 discards it.
        markEdited()
        pendingAIAppliedMessageIDs.insert(messageID)
        outcome.undo = {
            guard restoreAIBackup(backup) else { return false }
            pendingAIAppliedMessageIDs.remove(messageID)
            return true
        }
        return outcome
    }

    /// Searches for a place the AI named, near the stops around it or the
    /// city it belongs to, through the same search and resolution as manual
    /// adds. Only a result whose name matches is accepted: a different place
    /// that merely ranks first must not end up in the trip.
    private func findAIPlace(
        _ entry: TripAIResolvedPlan.Entry,
        in planDay: TripAIResolvedPlan.Day,
        search: PlacePickerViewModel,
        cities: [TripDayCity],
        items: [TripItem]
    ) async -> TripPlaceSelection? {
        if let original = entry.restoredStop,
           let latitude = original.latitude, let longitude = original.longitude {
            return await TripPlaceSelection.resolve(PlaceSearchResult(
                name: original.name, address: original.address ?? "",
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            ))
        }
        let cityStem: (String) -> String = { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.hasSuffix("市") ? String(trimmed.dropLast()) : trimmed
        }
        var reference: CLLocationCoordinate2D?
        // The nearest existing stop before this place in the plan, then after it.
        if let index = planDay.entries.firstIndex(where: { $0.existingItemID == nil && $0.name == entry.name }) {
            let before = planDay.entries[..<index].reversed()
            let after = planDay.entries[planDay.entries.index(after: index)...]
            for neighbor in Array(before) + Array(after) {
                guard let id = neighbor.existingItemID,
                      let item = items.first(where: { $0.id == id }),
                      let latitude = item.latitude, let longitude = item.longitude else { continue }
                reference = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                break
            }
        }
        if reference == nil,
           let cityName = entry.cityName.map(cityStem), !cityName.isEmpty,
           let city = cities.first(where: { cityStem($0.cityName) == cityName && $0.latitude != nil && $0.longitude != nil }),
           let latitude = city.latitude, let longitude = city.longitude {
            reference = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }

        let city = cities.first { cityStem($0.cityName) == cityStem(entry.cityName ?? "") }
        let scope = city.map {
            PlaceSearchScope(cityName: $0.cityName, countryCode: $0.countryCode, countryName: $0.countryName, latitude: $0.latitude, longitude: $0.longitude)
        }
        let candidates = await search.candidates(for: entry.name, near: reference, scope: scope)
        let wantedKey = normalizedPlaceSearchKey(entry.name)
        let maxDistance = AppConfig.shared.tripAIPlaceMatchMaxDistanceKm * 1000
        let match = candidates.first { candidate in
            let key = normalizedPlaceSearchKey(candidate.name)
            guard !key.isEmpty, !wantedKey.isEmpty, key.contains(wantedKey) || wantedKey.contains(key) else { return false }
            guard let reference, maxDistance > 0 else { return true }
            let distance = CLLocation(latitude: candidate.coordinate.latitude, longitude: candidate.coordinate.longitude)
                .distance(from: CLLocation(latitude: reference.latitude, longitude: reference.longitude))
            return distance <= maxDistance
        }
        guard let match else { return nil }
        return await TripPlaceSelection.resolve(match)
    }

    /// The stop already in the trip that a found place is: same name once
    /// generic endings are ignored, or close enough that arriving at one
    /// means arriving at the other.
    private func existingAIStop(matching selection: TripPlaceSelection, aiName: String, among stops: [TripItem]) -> TripItem? {
        let location = CLLocation(latitude: selection.latitude, longitude: selection.longitude)
        let radius = AppConfig.shared.tripPlanArrivalRadiusMeters
        return stops.first { stop in
            let title = itemTitle(stop)
            if TripAIPlanner.placeNamesMatch(selection.name, title) || TripAIPlanner.placeNamesMatch(aiName, title) {
                return true
            }
            guard radius > 0, let latitude = stop.latitude, let longitude = stop.longitude else { return false }
            return CLLocation(latitude: latitude, longitude: longitude).distance(from: location) <= radius
        }
    }

    /// Restores the previous transport of any leg the plan set to walking or
    /// cycling when the real distance exceeds the configured limit for it.
    private func revertImplausibleTransports(
        _ changes: [UUID: String?],
        orderedDays: [TripDay],
        items: [TripItem]
    ) -> [String] {
        guard !changes.isEmpty else { return [] }
        let dayOrder = Dictionary(orderedDays.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let sequence = items.filter { dayOrder[$0.tripDayID] != nil }.sorted {
            let left = dayOrder[$0.tripDayID] ?? .max
            let right = dayOrder[$1.tripDayID] ?? .max
            return left == right ? $0.orderIndex < $1.orderIndex : left < right
        }
        let home: CLLocation? = homeCities.first.flatMap { home in
            guard let latitude = home.latitude, let longitude = home.longitude else { return nil }
            return CLLocation(latitude: latitude, longitude: longitude)
        }
        let config = AppConfig.shared
        func legKm(to index: Int) -> Double? {
            let item = sequence[index]
            guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
            let origin: CLLocation?
            if index > 0 {
                let previous = sequence[index - 1]
                origin = previous.latitude.flatMap { latitude in
                    previous.longitude.map { CLLocation(latitude: latitude, longitude: $0) }
                }
            } else {
                origin = home
            }
            return origin.map { CLLocation(latitude: latitude, longitude: longitude).distance(from: $0) / 1000 }
        }
        func fits(_ raw: String?, km: Double) -> Bool {
            guard let raw, let type = TransportType(rawValue: raw), let limit = config.tripAIMaxLegKm(for: type) else { return true }
            return km <= limit
        }

        var notes: [String] = []
        for (index, item) in sequence.enumerated() {
            guard let previousValue = changes[item.id],
                  let raw = item.transportTypeRaw,
                  let km = legKm(to: index),
                  !fits(raw, km: km) else { continue }
            let typeName = TransportType(rawValue: raw)?.localizedName ?? raw
            let restored = fits(previousValue, km: km) ? previousValue : nil
            item.transportTypeRaw = restored
            let name = itemTitle(item)
            let distance = String(format: "%.1f", km)
            notes.append(restored == nil
                ? "前往「\(name)」约 \(distance) 公里，不适合\(typeName)，未设置交通方式"
                : "前往「\(name)」约 \(distance) 公里，不适合\(typeName)，保留原来的交通方式")
        }
        return notes
    }

    // MARK: Undo

    private func makeAIBackup(dayIDs: [UUID]) -> TripAIDraftBackup {
        TripAIDraftBackup(
            dayIDs: Set(dayIDs),
            items: draftItems(dayIDs: dayIDs).map(TripAIDraftBackup.Item.init),
            cities: draftCities(dayIDs: dayIDs).map(TripAIDraftBackup.City.init)
        )
    }

    /// Puts every row of the backed-up days back as it was, keeping IDs.
    private func restoreAIBackup(_ backup: TripAIDraftBackup) -> Bool {
        let dayIDs = Array(backup.dayIDs)
        let liveItems = draftItems(dayIDs: dayIDs)
        let liveCities = draftCities(dayIDs: dayIDs)
        let itemIDs = Set(backup.items.map(\.id))
        let cityIDs = Set(backup.cities.map(\.id))
        let liveItemByID = Dictionary(liveItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let liveCityByID = Dictionary(liveCities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        liveItems.filter { !itemIDs.contains($0.id) }.forEach(context.delete)
        liveCities.filter { !cityIDs.contains($0.id) }.forEach(context.delete)
        for saved in backup.items {
            if let item = liveItemByID[saved.id] {
                saved.restore(into: item)
            } else {
                let item = TripItem(id: saved.id, tripDayID: saved.tripDayID, kind: TripItemKind(rawValue: saved.kindRaw) ?? .stop)
                saved.restore(into: item)
                context.insert(item)
            }
        }
        for saved in backup.cities {
            if let city = liveCityByID[saved.id] {
                saved.restore(into: city)
            } else {
                let city = TripDayCity(id: saved.id, tripDayID: saved.tripDayID, cityName: saved.cityName)
                saved.restore(into: city)
                context.insert(city)
            }
        }
        return true
    }
}

private struct TripSwipeDeleteContainer<Content: View>: View {
    let deleteLabel: String
    let swipeEnabled: Bool
    let onSwipeStateChanged: (Bool) -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: (Bool) -> Content
    @State private var horizontalOffset: CGFloat = 0
    @State private var isHorizontalDrag = false
    @State private var suppressSelection = false
    @State private var dragStartOffset: CGFloat = 0

    private let deleteActionWidth: CGFloat = 78

    var body: some View {
        ZStack(alignment: .trailing) {
            content(!suppressSelection && !isHorizontalDrag && horizontalOffset == 0)
                .offset(x: horizontalOffset)
                .allowsHitTesting(horizontalOffset == 0 && !isHorizontalDrag)

            if horizontalOffset < 0, !isHorizontalDrag {
                Color.clear
                    .contentShape(Rectangle())
                    .padding(.trailing, deleteActionWidth)
                    .onTapGesture { close() }
            }

            Button(role: .destructive, action: delete) {
                VStack(spacing: 5) {
                    Image(systemName: "trash.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 58, height: 46)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    Text("删除")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(width: deleteActionWidth)
                .frame(maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(deleteLabel)
            .opacity(horizontalOffset < 0 && !isHorizontalDrag ? 1 : 0)
            .allowsHitTesting(horizontalOffset < 0 && !isHorizontalDrag)
        }
        .background {
            TripHorizontalSwipeRecognizer(
                isEnabled: swipeEnabled,
                currentOffset: horizontalOffset,
                onBegan: beginHorizontalSwipe,
                onChanged: updateHorizontalSwipe,
                onEnded: finishHorizontalSwipe
            )
        }
        .accessibilityAction(named: deleteLabel, onDelete)
    }

    private func beginHorizontalSwipe() {
        guard swipeEnabled else { return }
        isHorizontalDrag = true
        suppressSelection = true
        dragStartOffset = horizontalOffset
        onSwipeStateChanged(true)
    }

    private func updateHorizontalSwipe(translationX: CGFloat) {
        guard isHorizontalDrag else { return }
        horizontalOffset = min(0, max(-deleteActionWidth, dragStartOffset + translationX))
    }

    private func finishHorizontalSwipe(translationX: CGFloat, velocityX: CGFloat) {
        guard isHorizontalDrag else { return }
        isHorizontalDrag = false
        let projectedOffset = min(
            0,
            max(-deleteActionWidth, dragStartOffset + translationX + velocityX * 0.12)
        )
        let staysOpen = projectedOffset < -(deleteActionWidth / 2)
        withAnimation(.snappy(duration: 0.2)) {
            horizontalOffset = staysOpen ? -deleteActionWidth : 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if !staysOpen {
                suppressSelection = false
                onSwipeStateChanged(false)
            }
        }
    }

    private func close() {
        withAnimation(.snappy(duration: 0.2)) {
            horizontalOffset = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            suppressSelection = false
            onSwipeStateChanged(false)
        }
    }

    private func delete() {
        onSwipeStateChanged(false)
        onDelete()
    }
}

private struct TripItemDropDelegate: DropDelegate {
    let dayID: UUID
    let beforeItemID: UUID?
    let onTarget: (UUID, UUID?) -> Void
    let onDrop: (UUID, UUID?) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [UTType.text])
    }

    func dropEntered(info: DropInfo) {
        onTarget(dayID, beforeItemID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onDrop(dayID, beforeItemID)
    }
}

private struct TripReorderDragSource: UIViewRepresentable {
    let isEnabled: Bool
    let isActive: Bool
    let itemID: UUID
    let previewFrame: CGRect
    let onBegan: () -> Bool
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            isActive: isActive,
            itemID: itemID,
            previewFrame: previewFrame,
            onBegan: onBegan,
            onEnded: onEnded
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        view.addInteraction(UIDragInteraction(delegate: context.coordinator))
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.updateActiveState(isActive)
        context.coordinator.itemID = itemID
        context.coordinator.previewFrame = previewFrame
        context.coordinator.onBegan = onBegan
        context.coordinator.onEnded = onEnded
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.viewWasDismantled()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UIView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UIDragInteractionDelegate {
        var isEnabled: Bool
        var isActive: Bool
        var itemID: UUID
        var previewFrame: CGRect
        var onBegan: () -> Bool
        var onEnded: () -> Void
        private var pendingPreview: UIView?
        private weak var previewWindow: UIWindow?
        private var floatingPreview: UIView?
        private var previewCenterOffset: CGPoint = .zero
        private var ownsDragState = false

        init(
            isEnabled: Bool,
            isActive: Bool,
            itemID: UUID,
            previewFrame: CGRect,
            onBegan: @escaping () -> Bool,
            onEnded: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.isActive = isActive
            self.itemID = itemID
            self.previewFrame = previewFrame
            self.onBegan = onBegan
            self.onEnded = onEnded
        }

        func dragInteraction(
            _ interaction: UIDragInteraction,
            itemsForBeginning session: UIDragSession
        ) -> [UIDragItem] {
            guard isEnabled else { return [] }

            // Capture the complete rendered stop before SwiftUI hides the source row.
            pendingPreview = interaction.view.flatMap(makeFullCardPreview(from:))
            let provider = NSItemProvider(object: itemID.uuidString as NSString)
            let dragItem = UIDragItem(itemProvider: provider)
            dragItem.localObject = itemID
            dragItem.previewProvider = Self.invisibleSystemPreview
            // A recognized long press enters reorder mode immediately, even
            // before the finger starts moving.
            guard beginOwnedDrag(interaction: interaction, session: session) else { return [] }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.9)
            return [dragItem]
        }

        func dragInteraction(
            _ interaction: UIDragInteraction,
            willAnimateLiftWith animator: UIDragAnimating,
            session: UIDragSession
        ) {
            animator.addCompletion { [weak self, weak interaction] position in
                guard let self else { return }
                if position == .end, let interaction {
                    _ = self.beginOwnedDrag(interaction: interaction, session: session)
                } else {
                    // UIKit may abandon the lift before starting a drag
                    // session when the finger is released without moving.
                    self.finishOwnedDrag()
                }
            }
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) {
            _ = beginOwnedDrag(interaction: interaction, session: session)
        }

        @discardableResult
        private func beginOwnedDrag(interaction: UIDragInteraction, session: UIDragSession) -> Bool {
            if ownsDragState { return true }
            guard !ownsDragState, onBegan() else {
                pendingPreview = nil
                return false
            }
            ownsDragState = true
            let window = interaction.view?.window
            let preview = pendingPreview
            let initialLocation = window.map { session.location(in: $0) }
            pendingPreview = nil
            // Give SwiftUI one update pass to replace the source card with its
            // placeholder before placing the full-size floating copy on top.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self,
                      self.ownsDragState,
                      let window,
                      let preview,
                      let initialLocation else { return }
                let liftOffsetY: CGFloat = -6
                self.previewCenterOffset = CGPoint(
                    x: preview.center.x - initialLocation.x,
                    y: preview.center.y - initialLocation.y + liftOffsetY
                )
                preview.layer.shadowColor = UIColor.black.cgColor
                preview.layer.shadowOpacity = 0.12
                preview.layer.shadowRadius = 4
                preview.layer.shadowOffset = CGSize(width: 0, height: 2)
                preview.alpha = 0.9
                preview.transform = CGAffineTransform(scaleX: 0.985, y: 0.985)
                preview.isUserInteractionEnabled = false
                window.addSubview(preview)
                self.previewWindow = window
                self.floatingPreview = preview
                UIView.animate(
                    withDuration: 0.2,
                    delay: 0,
                    usingSpringWithDamping: 0.78,
                    initialSpringVelocity: 0.5,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    preview.center.y += liftOffsetY
                    preview.alpha = 1
                    preview.transform = .identity
                    preview.layer.shadowOpacity = 0.38
                    preview.layer.shadowRadius = 18
                    preview.layer.shadowOffset = CGSize(width: 0, height: 10)
                }
            }
            return true
        }

        func dragInteraction(
            _ interaction: UIDragInteraction,
            prefersFullSizePreviewsFor session: UIDragSession
        ) -> Bool {
            true
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionDidMove session: UIDragSession) {
            guard let window = previewWindow, let preview = floatingPreview else { return }
            let location = session.location(in: window)
            preview.center = CGPoint(
                x: location.x + previewCenterOffset.x,
                y: location.y + previewCenterOffset.y
            )
        }

        func dragInteraction(
            _ interaction: UIDragInteraction,
            session: UIDragSession,
            willEndWith operation: UIDropOperation
        ) {
            if operation == .cancel || operation == .forbidden {
                finishOwnedDrag()
            }
        }

        func dragInteraction(
            _ interaction: UIDragInteraction,
            session: UIDragSession,
            didEndWith operation: UIDropOperation
        ) {
            finishOwnedDrag()
        }

        private func makeFullCardPreview(from sourceView: UIView) -> UIView? {
            guard let window = sourceView.window,
                  previewFrame.width > 1,
                  previewFrame.height > 1 else { return nil }
            let frameInWindow = window.convert(previewFrame, from: window.screen.coordinateSpace)
            guard let preview = window.resizableSnapshotView(
                from: frameInWindow,
                afterScreenUpdates: false,
                withCapInsets: .zero
            ) else { return nil }
            let container = UIView(frame: frameInWindow)
            container.backgroundColor = .clear
            preview.frame = container.bounds
            preview.layer.cornerRadius = 16
            preview.layer.cornerCurve = .continuous
            preview.layer.masksToBounds = true
            container.addSubview(preview)
            return container
        }

        private func removeFloatingPreview() {
            pendingPreview = nil
            floatingPreview?.removeFromSuperview()
            floatingPreview = nil
            previewWindow = nil
            previewCenterOffset = .zero
        }

        func updateActiveState(_ isActive: Bool) {
            self.isActive = isActive
            guard ownsDragState, !isActive else { return }
            // A successful drop clears the SwiftUI state before UIKit always
            // delivers didEnd. Remove the owned overlay immediately so the
            // source card and a stale floating copy can never coexist.
            removeFloatingPreview()
            ownsDragState = false
        }

        func viewWasDismantled() {
            let shouldEnd = ownsDragState
            removeFloatingPreview()
            ownsDragState = false
            guard shouldEnd else { return }
            let onEnded = onEnded
            DispatchQueue.main.async {
                onEnded()
            }
        }

        private func finishOwnedDrag() {
            removeFloatingPreview()
            guard ownsDragState else { return }
            ownsDragState = false
            onEnded()
        }

        private static func invisibleSystemPreview() -> UIDragPreview? {
            let view = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            view.backgroundColor = .clear
            let parameters = UIDragPreviewParameters()
            parameters.visiblePath = UIBezierPath()
            return UIDragPreview(view: view, parameters: parameters)
        }
    }
}

private struct TripHorizontalSwipeRecognizer: UIViewRepresentable {
    let isEnabled: Bool
    let currentOffset: CGFloat
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            currentOffset: currentOffset,
            onBegan: onBegan,
            onChanged: onChanged,
            onEnded: onEnded
        )
    }

    func makeUIView(context: Context) -> GestureAttachmentView {
        let view = GestureAttachmentView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: GestureAttachmentView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.currentOffset = currentOffset
        context.coordinator.onBegan = onBegan
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        uiView.installIfNeeded()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: GestureAttachmentView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleUIView(_ uiView: GestureAttachmentView, coordinator: Coordinator) {
        uiView.uninstall()
    }

    final class GestureAttachmentView: UIView {
        weak var coordinator: Coordinator?
        weak var installedView: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                self?.installIfNeeded()
            }
        }

        func installIfNeeded() {
            guard let coordinator else { return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) {
                ancestor = view.superview
            }
            guard let scrollView = ancestor as? UIScrollView,
                  installedView !== scrollView else { return }
            uninstall()
            coordinator.attachmentView = self
            scrollView.addGestureRecognizer(coordinator.panGestureRecognizer)
            installedView = scrollView
        }

        func uninstall() {
            guard let coordinator else { return }
            installedView?.removeGestureRecognizer(coordinator.panGestureRecognizer)
            installedView = nil
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var currentOffset: CGFloat
        var onBegan: () -> Void
        var onChanged: (CGFloat) -> Void
        var onEnded: (CGFloat, CGFloat) -> Void
        weak var attachmentView: UIView?
        lazy var panGestureRecognizer: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = true
            recognizer.delaysTouchesBegan = false
            recognizer.maximumNumberOfTouches = 1
            return recognizer
        }()

        init(
            isEnabled: Bool,
            currentOffset: CGFloat,
            onBegan: @escaping () -> Void,
            onChanged: @escaping (CGFloat) -> Void,
            onEnded: @escaping (CGFloat, CGFloat) -> Void
        ) {
            self.isEnabled = isEnabled
            self.currentOffset = currentOffset
            self.onBegan = onBegan
            self.onChanged = onChanged
            self.onEnded = onEnded
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view,
                  let attachmentView else { return false }
            let location = pan.location(in: attachmentView)
            guard attachmentView.bounds.insetBy(dx: -2, dy: -2).contains(location) else { return false }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) * 1.15 else { return false }
            return currentOffset < 0 || velocity.x < 0
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let translationX = recognizer.translation(in: view).x
            switch recognizer.state {
            case .began:
                onBegan()
            case .changed:
                onChanged(translationX)
            case .ended:
                onEnded(translationX, recognizer.velocity(in: view).x)
            case .cancelled, .failed:
                onEnded(translationX, 0)
            default:
                break
            }
        }
    }
}

private struct TripTimelineRow: View {
    let item: TripItem
    let activityStyle: TripActivityStyle?
    let transportDistance: Double?
    let travelsWest: Bool
    let photoAssetIDs: [String]
    let onSelect: () -> Void
    let onShowAllPhotos: () -> Void
    @State private var selectedPhotoID: IdentifiableString?

    private var isTransport: Bool { item.kindRaw == TripItemKind.transport.rawValue }
    private var transportType: TransportType? { TransportType(rawValue: item.transportTypeRaw ?? "") }
    private var icon: String { isTransport ? (transportType?.icon ?? "arrow.triangle.swap") : (activityStyle?.icon ?? FootprintIconDefaults.card) }
    private var tint: Color { activityStyle.flatMap { Color(hex: $0.colorHex) } ?? .gray }

    var body: some View {
        HStack(alignment: .top, spacing: ContinuousTimelineLayout.markerSpacing) {
            Text(item.startTime?.formatted(date: .omitted, time: .shortened) ?? "")
                .font(.caption.monospacedDigit())
                .foregroundStyle(isTransport ? .secondary : .primary)
                .lineLimit(1)
                .frame(width: ContinuousTimelineLayout.timeColumnWidth, alignment: .leading)
                .padding(.top, 4)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)

            VStack(spacing: 0) {
                marker
                Rectangle()
                    .fill(ContinuousTimelineLayout.lineColor)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: ContinuousTimelineLayout.markerSize)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)

            Group {
                if isTransport {
                    Text(transportSummary)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.top, 5)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onSelect)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.placeName ?? item.address ?? item.cityName ?? "未知地点")
                                .font(.body.weight(.bold))
                                .lineLimit(2)
                            Text(stopDetail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !item.notes.isEmpty {
                                Text(item.notes)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .lineLimit(5)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onSelect)

                        if !photoAssetIDs.isEmpty {
                            TimelinePhotoGrid(
                                assetIDs: photoAssetIDs,
                                onPhotoTap: { assetID in
                                    selectedPhotoID = IdentifiableString(value: assetID)
                                },
                                onOverflowTap: onShowAllPhotos
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, bottomSpacing)
        }
        .frame(minHeight: 52, alignment: .top)
        .fullScreenCover(item: $selectedPhotoID) { selectedPhoto in
            let index = photoAssetIDs.firstIndex(of: selectedPhoto.value) ?? 0
            PhotoFullscreenView(assetIDs: photoAssetIDs, currentIndex: index)
        }
    }

    @ViewBuilder
    private var marker: some View {
        if isTransport {
            TimelineTransportMarker(icon: icon, travelsWest: travelsWest)
        } else {
            TimelineFootprintMarker(icon: icon, tint: tint)
        }
    }

    private var stopDetail: String {
        let activity = activityStyle?.name
        let duration = durationText
        return [activity, duration].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var transportSummary: String {
        return [transportDistance.map(formatTimelineDistance), durationText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func formatTimelineDistance(_ distance: Double) -> String {
        distance >= 1_000 ? String(format: "%.1f 公里", distance / 1_000) : "\(Int(distance.rounded())) 米"
    }

    private var durationText: String? {
        guard let start = item.startTime, let end = item.endTime else { return nil }
        return end.timeIntervalSince(start).formattedTimelineDuration
    }

    private var bottomSpacing: CGFloat {
        ContinuousTimelineLayout.minItemSpacing
    }

}
