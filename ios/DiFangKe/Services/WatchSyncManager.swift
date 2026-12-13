import Foundation
import SwiftData
import WatchConnectivity
import CoreLocation

struct WatchActivityOption: Codable, Hashable {
    let id: String
    let name: String
    let icon: String
    let colorHex: String
}

struct WatchSnapshot: Codable {
    let currentFootprintID: String?
    let currentLatitude: Double?
    let currentLongitude: Double?
    let placeName: String
    let address: String?
    let startedAt: Date?
    let isTracking: Bool
    let currentActivityID: String?
    let currentTransportType: String?
    let currentTransportStartedAt: Date?
    let currentAverageSpeed: Double?
    let todayFootprintCount: Int
    let todayDistance: Double
    let activities: [WatchActivityOption]
    let todayTimeline: [WatchTimelineItem]
    let recentDays: [WatchDaySnapshot]
    let statistics: WatchStatisticsSnapshot
}

struct WatchCoordinate: Codable {
    let lat: Double
    let lon: Double
}

struct WatchTimelineItem: Codable {
    let id: String
    let startTime: Date
    let endTime: Date
    let title: String
    let icon: String
    let colorHex: String?
    /// Kept optional so a Watch with a previously persisted snapshot can still
    /// decode it while the iPhone is updating the shared complication data.
    let isTransport: Bool?
    /// Footprint location; nil for transport items, which carry `routeCoordinates` instead.
    let latitude: Double?
    let longitude: Double?
    /// Downsampled transport route, kept short so the payload stays small over WatchConnectivity.
    let routeCoordinates: [WatchCoordinate]?
    /// Footprint activity name; nil for transport items.
    let activityName: String?
    /// Transport distance in meters; nil for footprint items.
    let distance: Double?
}

struct WatchDaySnapshot: Codable {
    let date: Date
    let timeline: [WatchTimelineItem]
    let distance: Double
}

/// Compact statistics for the Watch. Keep this separate from recentDays so
/// expanding a statistics range never requires sending full historical routes.
struct WatchStatisticsSnapshot: Codable {
    let summaries: [WatchStatisticsSummary]
    let availableYears: [Int]
}

struct WatchStatisticsSummary: Codable {
    let id: String
    let footprintCount: Int
    let transportCount: Int
    let frequentPlaces: [WatchStatisticsRankItem]
    let activities: [WatchStatisticsRankItem]
}

struct WatchStatisticsRankItem: Codable {
    let name: String
    let icon: String?
    let colorHex: String?
    let duration: TimeInterval
    let count: Int
}

/// Keep the complication transport independent from the full Watch-home payload.
/// The latter contains history, route points, and statistics and can grow beyond
/// WatchConnectivity's transfer limit. The complication only renders these fields.
private struct WatchComplicationSnapshot: Codable {
    let currentFootprintID: String?
    let currentLatitude: Double?
    let currentLongitude: Double?
    let placeName: String
    let address: String?
    let startedAt: Date?
    let isTracking: Bool
    let currentActivityID: String?
    let currentTransportType: String?
    let currentTransportStartedAt: Date?
    let currentAverageSpeed: Double?
    let todayFootprintCount: Int
    let todayDistance: Double
    let activities: [WatchActivityOption]
    let todayTimeline: [WatchComplicationTimelineItem]

    init(snapshot: WatchSnapshot) {
        currentFootprintID = snapshot.currentFootprintID
        currentLatitude = snapshot.currentLatitude
        currentLongitude = snapshot.currentLongitude
        placeName = snapshot.placeName
        address = snapshot.address
        startedAt = snapshot.startedAt
        isTracking = snapshot.isTracking
        currentActivityID = snapshot.currentActivityID
        currentTransportType = snapshot.currentTransportType
        currentTransportStartedAt = snapshot.currentTransportStartedAt
        currentAverageSpeed = snapshot.currentAverageSpeed
        todayFootprintCount = snapshot.todayFootprintCount
        todayDistance = snapshot.todayDistance
        activities = snapshot.activities
        todayTimeline = snapshot.todayTimeline.map(WatchComplicationTimelineItem.init)
    }
}

/// Only fields that can change the complication's status icon belong here.
/// Ongoing timestamps, distance, place text, and timeline geometry must not
/// spend the high-priority complication transfer budget.
private struct ComplicationBudgetFingerprint: Codable {
    let currentFootprintID: String?
    let isTracking: Bool
    let currentActivityID: String?
    let currentActivityIcon: String?
    let currentActivityColorHex: String?
    let currentTransportType: String?
    let todayFootprintCount: Int
    let timelineItemIDs: [String]

    init(_ snapshot: WatchComplicationSnapshot) {
        currentFootprintID = snapshot.currentFootprintID
        isTracking = snapshot.isTracking
        currentActivityID = snapshot.currentActivityID
        let activity = snapshot.activities.first { $0.id == snapshot.currentActivityID }
        currentActivityIcon = activity?.icon
        currentActivityColorHex = activity?.colorHex
        currentTransportType = snapshot.currentTransportType
        todayFootprintCount = snapshot.todayFootprintCount
        timelineItemIDs = snapshot.todayTimeline.map(\.id)
    }
}

private struct WatchComplicationTimelineItem: Codable {
    let id: String
    let startTime: Date
    let endTime: Date
    let colorHex: String?
    let isTransport: Bool?

    init(_ item: WatchTimelineItem) {
        id = item.id
        startTime = item.startTime
        endTime = item.endTime
        colorHex = item.colorHex
        isTransport = item.isTransport
    }
}

// WCSessionDelegate is not @MainActor-isolated: WatchConnectivity invokes its
// methods on an arbitrary background queue, and every method below already
// hops to main itself (DispatchQueue.main.async) before touching @MainActor
// state. @preconcurrency tells the compiler to trust that existing contract
// instead of treating the whole conformance as isolated to this actor.
@MainActor
final class WatchSyncManager: NSObject, @preconcurrency WCSessionDelegate {
    static let shared = WatchSyncManager()
    nonisolated static let provisionalMovingType = "moving"
    private var modelContext: ModelContext?
    private let pendingActivityFootprintKey = "pendingWatchActivityFootprintID"
    private let pendingActivityIDKey = "pendingWatchActivityID"
    private let pendingActivityStayStartKey = "pendingWatchActivityStayStartedAt"
    private let lastHourlySyncKey = "lastWatchHourlySyncTimestamp"
    private let complicationFingerprintKey = "lastWatchComplicationStatusFingerprint"
    private var footprintDataChangedObserver: NSObjectProtocol?
    private var pendingSnapshotSync: Task<Void, Never>?
    private var lastMovingAverageSpeedSyncAt: Date = .distantPast
    private var pendingBackgroundSnapshotTransfer: WCSessionUserInfoTransfer?
    private var cachedStatistics: WatchStatisticsSnapshot?
    private var statisticsCacheDay: Date?
    private var needsStatisticsRefresh = true
    /// `updateApplicationContext` does not launch a suspended Watch app. Keep the
    /// last payload we sent through the complication channel so actual status
    /// changes can use that high-priority path without spending its budget on
    /// repeated location callbacks that produce the same snapshot.
    private var lastComplicationFingerprint = UserDefaults.standard.data(forKey: "lastWatchComplicationStatusFingerprint")

    func start(context: ModelContext) {
        modelContext = context
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        applyPendingActivityChangeIfNeeded()
        if footprintDataChangedObserver == nil {
            footprintDataChangedObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name("FootprintDataChanged"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.needsStatisticsRefresh = true
                    self?.scheduleImmediateSnapshotSync()
                }
            }
        }
        syncSnapshot()
    }

    /// Timeline reconstruction may emit several changes for one location update.
    /// Coalesce them briefly, then publish the final activity/transport state to Watch.
    private func scheduleImmediateSnapshotSync() {
        pendingSnapshotSync?.cancel()
        pendingSnapshotSync = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.syncSnapshot()
        }
    }

    /// Live LocationManager state copied on the main actor so the snapshot
    /// itself can be built on a background context.
    private struct WatchLiveState: @unchecked Sendable {
        let isCurrentlyMoving: Bool
        let isTracking: Bool
        let movingStartedAt: Date?
        let potentialStopStartLocation: CLLocation?
        let lastLocation: CLLocation?
        let liveStayStart: Date?
        let livePlaceName: String?
        let matchedPlaceID: UUID?
        let hasUserDefinedPlaces: Bool
        let allTodayPoints: [CLLocation]
    }

    private struct WatchBuiltSnapshot: @unchecked Sendable {
        let snapshot: WatchSnapshot
        let statistics: WatchStatisticsSnapshot?
        let complicationData: Data?
        let fingerprint: Data?
        let fullData: Data?
    }

    private var snapshotPublishTask: Task<Void, Never>?
    private var snapshotRequestGeneration = 0

    private func makeLiveState() -> WatchLiveState {
        let locationManager = LocationManager.shared
        let liveStayStart = locationManager.isCurrentlyMoving ? nil : locationManager.currentStatusStartedAt
        let hasUserDefinedPlaces = locationManager.allPlaces.contains { $0.isUserDefined && !$0.isIgnored }
        let livePlaceName: String? = {
            guard liveStayStart != nil else { return nil }
            if let place = locationManager.matchedPlace,
               place.isUserDefined,
               !place.isIgnored,
               let name = Self.displayableOngoingPlaceName(place.name) { return name }
            if hasUserDefinedPlaces,
               let title = Self.displayableOngoingPlaceName(locationManager.ongoingTitle) { return title }
            if let address = Self.displayableOngoingPlaceName(locationManager.currentAddress) { return address }
            return "正在停留"
        }()
        return WatchLiveState(
            isCurrentlyMoving: locationManager.isCurrentlyMoving,
            isTracking: locationManager.isTracking,
            movingStartedAt: locationManager.uiMovingStartedAt,
            potentialStopStartLocation: locationManager.potentialStopStartLocation,
            lastLocation: locationManager.lastLocation,
            liveStayStart: liveStayStart,
            livePlaceName: livePlaceName,
            matchedPlaceID: locationManager.matchedPlace?.placeID,
            hasUserDefinedPlaces: hasUserDefinedPlaces,
            allTodayPoints: locationManager.allTodayPoints
        )
    }

    nonisolated private static func displayableOngoingPlaceName(_ value: String?) -> String? {
        let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let unresolvedValues: Set<String> = ["", "未知位置", "未知地点", "地点记录", "正在解析位置...", "此处"]
        return (unresolvedValues.contains(value) || value.hasPrefix("正在解析位置")) ? nil : value
    }

    /// Builds (fetch, decode, statistics, JSON encode) on a detached background
    /// context; only the statistics cache bookkeeping touches main state.
    private func buildSnapshotOffMain(context: ModelContext) async -> WatchBuiltSnapshot {
        let container = context.container
        let live = makeLiveState()
        let now = Date()
        let refreshStatistics = needsStatisticsRefresh
            || cachedStatistics == nil
            || statisticsCacheDay.map { !Calendar.current.isDate($0, inSameDayAs: now) } == true
        // Cleared before the build: an invalidation arriving meanwhile sets it
        // again so the next sync recomputes.
        if refreshStatistics { needsStatisticsRefresh = false }
        let cached = cachedStatistics
        let built = await Task.detached(priority: .utility) {
            let backgroundContext = ModelContext(container)
            let snapshot = Self.makeSnapshot(
                context: backgroundContext,
                live: live,
                now: now,
                refreshStatistics: refreshStatistics,
                cachedStatistics: cached
            )
            let complicationSnapshot = WatchComplicationSnapshot(snapshot: snapshot)
            let complicationData = try? JSONEncoder().encode(complicationSnapshot)
            let fingerprint = try? JSONEncoder().encode(ComplicationBudgetFingerprint(complicationSnapshot))
            return WatchBuiltSnapshot(
                snapshot: snapshot,
                statistics: refreshStatistics ? snapshot.statistics : nil,
                complicationData: complicationData,
                fingerprint: fingerprint,
                fullData: try? JSONEncoder().encode(snapshot)
            )
        }.value
        if refreshStatistics, let statistics = built.statistics {
            cachedStatistics = statistics
            statisticsCacheDay = now
        }
        return built
    }

    /// Fire-and-forget publish used by timeline/location callers.
    func syncSnapshot(forceCurrentStateDelivery: Bool = false) {
        Task { @MainActor [weak self] in
            _ = await self?.publishSnapshot(forceCurrentStateDelivery: forceCurrentStateDelivery)
        }
    }

    /// Returns the compact current-state payload that was published, if any.
    /// Requests are serialized so payloads reach the Watch in order; a queued
    /// non-forced request is skipped when a newer one will publish fresher state.
    @discardableResult
    func publishSnapshot(forceCurrentStateDelivery: Bool = false) async -> [String: Any]? {
        snapshotRequestGeneration += 1
        let generation = snapshotRequestGeneration
        let previous = snapshotPublishTask
        let task = Task { @MainActor [weak self] () -> WatchPayloadBox in
            await previous?.value
            guard let self else { return WatchPayloadBox(payload: nil) }
            if !forceCurrentStateDelivery && generation != self.snapshotRequestGeneration {
                return WatchPayloadBox(payload: nil)
            }
            return WatchPayloadBox(payload: await self.publishSnapshotNow(forceCurrentStateDelivery: forceCurrentStateDelivery))
        }
        snapshotPublishTask = Task { _ = await task.value }
        return await task.value.payload
    }

    private struct WatchPayloadBox: @unchecked Sendable {
        let payload: [String: Any]?
    }

    private func publishSnapshotNow(forceCurrentStateDelivery: Bool) async -> [String: Any]? {
        guard let context = modelContext,
              WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled else { return nil }
        let built = await buildSnapshotOffMain(context: context)
        let snapshot = built.snapshot
        if snapshot.currentTransportType != nil, snapshot.currentAverageSpeed != nil {
            lastMovingAverageSpeedSyncAt = Date()
        }
        guard let complicationData = built.complicationData else { return nil }
        guard let fingerprint = built.fingerprint else { return nil }
        let stateChanged = fingerprint != lastComplicationFingerprint
        let generatedAt = Date().timeIntervalSince1970
        let complicationPayload: [String: Any] = ["complicationSnapshot": complicationData, "generatedAt": generatedAt]
        // updateApplicationContext always runs so the watch has the latest state whenever
        // it next wakes (background refresh or manual open). sendMessage is a best-effort
        // fast path: it only succeeds while the watch app is reachable, but when it does,
        // the complication updates instantly instead of waiting for the next wake.
        let session = WCSession.default
        // A Watch-initiated refresh must receive the current value even when it
        // matches the phone's last-sent fingerprint. The previous state may
        // have changed while the Watch was unreachable and never arrived.
        if (stateChanged || forceCurrentStateDelivery), session.isReachable {
            session.sendMessage(complicationPayload, replyHandler: nil, errorHandler: nil)
        }

        // The complete payload is for the Watch app UI only; it is never sent through
        // the budgeted complication channel below because it includes historical routes.
        if let fullData = built.fullData {
            // updateApplicationContext is a latest-value cache: it reaches the Watch
            // process the moment it is next running, but never wakes a suspended one.
            try? session.updateApplicationContext(["snapshot": fullData, "generatedAt": generatedAt])
        }

        // This is the delivery-guaranteed fallback for the budgeted complication
        // channel below, and also the only channel that reliably wakes a suspended
        // Watch app: unlike application context, user-info transfers remain queued
        // for background delivery via WKWatchConnectivityRefreshBackgroundTask.
        // Keep this wake-up payload compact. The complete snapshot contains routes
        // and history and can exceed WatchConnectivity's payload limit; attaching
        // it here can prevent the current state from being delivered at all.
        // Keep at most one snapshot in the queue: the Watch only needs the newest
        // state, and an old footprint must never arrive after a newer transport.
        if stateChanged {
            pendingBackgroundSnapshotTransfer?.cancel()
            pendingBackgroundSnapshotTransfer = session.transferUserInfo(complicationPayload)
        }

        // Application context is deliberately a latest-value cache and will not
        // wake a terminated Watch app. A complication update needs to arrive when
        // a new footprint or transport is saved, not only at the next opportunistic
        // Watch background refresh. This is the dedicated, high-priority transfer
        // Apple provides for that job. It is budgeted (a fixed number of transfers
        // per day) — gate it on the fields that actually change the displayed
        // status icon. Spending the scarce budget on timestamps and distance was
        // exhausting it hours into the day, after which updates silently fell back
        // to the slow queue until the phone app was next opened.
        if stateChanged,
           session.remainingComplicationUserInfoTransfers > 0 {
            // `isComplicationEnabled` is not a reliable gate for WidgetKit
            // accessories. It can remain false even while this complication is
            // present, which previously skipped the only priority wake-up and
            // then persisted the fingerprint as though delivery had happened.
            // Let WatchConnectivity decide eligibility when enqueueing instead;
            // the compact regular user-info transfer above remains the fallback.
            session.transferCurrentComplicationUserInfo(complicationPayload)
        }
        // Every state transition has now been placed on the durable user-info
        // queue even when the separate high-priority complication budget is empty.
        lastComplicationFingerprint = fingerprint
        UserDefaults.standard.set(fingerprint, forKey: complicationFingerprintKey)
        return complicationPayload
    }

    /// While the Watch app is open, publish the same route-average speed used by
    /// the iPhone transport UI without waiting for a full timeline rebuild.
    func syncMovingAverageSpeedIfNeeded(now: Date = Date()) {
        guard let context = modelContext,
              LocationManager.shared.isCurrentlyMoving,
              now.timeIntervalSince(lastMovingAverageSpeedSyncAt)
                >= AppConfig.shared.watchMovingSpeedSyncInterval,
              WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled,
              WCSession.default.isReachable else { return }
        // The record lookup and the route filter/sort run on a background
        // context over a copied point array.
        let container = context.container
        let locations = LocationManager.shared.allTodayPoints
        let movingStartedAt = LocationManager.shared.uiMovingStartedAt
        Task { @MainActor [weak self] in
            let hasSpeed = await Task.detached(priority: .utility) { () -> Bool in
                let backgroundContext = ModelContext(container)
                return Self.currentMovementAverageSpeed(
                    persistedAverageSpeed: Self.currentTransportRecord(
                        in: backgroundContext,
                        now: now,
                        isCurrentlyMoving: true,
                        movingStartedAt: movingStartedAt
                    )?.averageSpeed,
                    locations: locations,
                    movingStartedAt: movingStartedAt,
                    now: now,
                    isCurrentlyMoving: true
                ) != nil
            }.value
            guard hasSpeed, let self,
                  LocationManager.shared.isCurrentlyMoving,
                  now.timeIntervalSince(self.lastMovingAverageSpeedSyncAt)
                    >= AppConfig.shared.watchMovingSpeedSyncInterval else { return }
            self.syncSnapshot()
        }
    }

    /// A best-effort hourly catch-up for the installed companion app. Location-triggered
    /// sync remains immediate; this covers changes that otherwise have no location event.
    func syncHourlyIfNeeded(now: Date = Date()) {
        guard WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled,
              now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: lastHourlySyncKey) >= 60 * 60 else { return }
        syncSnapshot()
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: lastHourlySyncKey)
    }

    func requestActivityPicker(for footprintID: String) {
        guard let context = modelContext,
              WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              WCSession.default.isWatchAppInstalled else { return }
        Task { @MainActor [weak self] in
            guard let self, let data = await self.buildSnapshotOffMain(context: context).fullData else { return }
            try? WCSession.default.updateApplicationContext([
                "snapshot": data,
                "activityPickerFootprintID": footprintID,
                "generatedAt": Date().timeIntervalSince1970
            ])
        }
    }

    nonisolated private static func makeSnapshot(
        context: ModelContext,
        live: WatchLiveState,
        now: Date,
        refreshStatistics: Bool,
        cachedStatistics: WatchStatisticsSnapshot?
    ) -> WatchSnapshot {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? now
        let historyStart = calendar.date(byAdding: .day, value: -13, to: todayStart) ?? todayStart
        let footprints = (try? context.fetch(FetchDescriptor<Footprint>(
            predicate: #Predicate { $0.startTime >= todayStart && $0.startTime < todayEnd },
            sortBy: [SortDescriptor(\.endTime, order: .reverse)]
        ))) ?? []
        let activityTypes = (try? context.fetch(FetchDescriptor<ActivityType>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let activities = activityTypes.map { WatchActivityOption(id: $0.id.uuidString, name: $0.name, icon: $0.icon, colorHex: $0.colorHex) }
        // A recently persisted transport may still end within the five-minute
        // lookup window after the user has explicitly arrived. Live stay state
        // is authoritative for whether Watch should continue showing "moving".
        let liveStayAnchor = live.potentialStopStartLocation
        let movingStartedAt = live.movingStartedAt
        let currentTransport = Self.currentTransportRecord(
            in: context,
            now: now,
            isCurrentlyMoving: live.isCurrentlyMoving,
            movingStartedAt: movingStartedAt
        )
        let currentTransportPresentation = Self.currentTransportPresentation(
            persistedType: currentTransport.map { $0.manualTypeRaw ?? $0.typeRaw },
            persistedStartedAt: currentTransport?.startTime,
            isCurrentlyMoving: live.isCurrentlyMoving,
            provisionalType: Self.provisionalMovingType,
            provisionalStartedAt: movingStartedAt
                ?? live.lastLocation?.timestamp
        )
        let currentAverageSpeed = Self.currentMovementAverageSpeed(
            persistedAverageSpeed: currentTransport?.averageSpeed,
            locations: live.allTodayPoints,
            movingStartedAt: movingStartedAt,
            now: now,
            isCurrentlyMoving: live.isCurrentlyMoving
        )
        let todayTransports = (try? context.fetch(FetchDescriptor<TransportRecord>(
            predicate: #Predicate { $0.statusRaw != "ignored" && $0.startTime < todayEnd && $0.endTime >= todayStart },
            sortBy: [SortDescriptor(\.startTime)]
        ))) ?? []
        let activityByValue = activities.reduce(into: [String: WatchActivityOption]()) { result, activity in
            result[activity.id] = activity
            result[activity.name] = activity
        }
        let recentFootprints = (try? context.fetch(FetchDescriptor<Footprint>(
            predicate: #Predicate { $0.startTime >= historyStart && $0.startTime < todayEnd },
            sortBy: [SortDescriptor(\.startTime)]
        ))) ?? []
        let recentTransports = (try? context.fetch(FetchDescriptor<TransportRecord>(
            predicate: #Predicate { $0.statusRaw != "ignored" && $0.startTime < todayEnd && $0.endTime >= historyStart },
            sortBy: [SortDescriptor(\.startTime)]
        ))) ?? []
        let statisticsFootprints = refreshStatistics
            ? ((try? context.fetch(FetchDescriptor<Footprint>(sortBy: [SortDescriptor(\.startTime)]))) ?? [])
            : []
        let statisticsTransports = refreshStatistics
            ? ((try? context.fetch(FetchDescriptor<TransportRecord>(
                predicate: #Predicate { $0.statusRaw != "ignored" },
                sortBy: [SortDescriptor(\.startTime)]
            ))) ?? [])
            : []
        func timeline(footprints: [Footprint], transports: [TransportRecord]) -> [WatchTimelineItem] {
            (footprints.map { footprint in
                let activity = footprint.activityTypeValue.flatMap { activityByValue[$0] }
                return WatchTimelineItem(
                    id: footprint.footprintID.uuidString,
                    startTime: footprint.startTime,
                    endTime: footprint.endTime,
                    title: footprint.address?.isEmpty == false ? footprint.address! : "未知地点",
                    icon: activity?.icon ?? FootprintIconDefaults.card,
                    colorHex: activity?.colorHex,
                    isTransport: false,
                    latitude: footprint.latitude,
                    longitude: footprint.longitude,
                    routeCoordinates: nil,
                    activityName: activity?.name,
                    distance: nil
                )
            }
            + transports.map { transport in
                let type = TransportType(rawValue: transport.manualTypeRaw ?? transport.typeRaw)
                return WatchTimelineItem(
                    id: transport.recordID.uuidString,
                    startTime: transport.startTime,
                    endTime: transport.endTime,
                    title: type?.localizedName ?? "出行",
                    icon: type?.sfSymbol ?? "arrow.triangle.swap",
                    colorHex: nil,
                    isTransport: true,
                    latitude: nil,
                    longitude: nil,
                    routeCoordinates: Self.downsampledRoute(from: transport.pointsData),
                    activityName: nil,
                    distance: transport.distance
                )
            }
            ).sorted { $0.startTime < $1.startTime }
        }
        let recentDays = (0..<14).compactMap { offset -> WatchDaySnapshot? in
            guard let dayStart = calendar.date(byAdding: .day, value: -offset, to: todayStart),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
            let dayFootprints = recentFootprints.filter { $0.startTime >= dayStart && $0.startTime < dayEnd }
            return WatchDaySnapshot(
                date: dayStart,
                timeline: timeline(
                    footprints: dayFootprints,
                    transports: recentTransports.filter { $0.startTime < dayEnd && $0.endTime >= dayStart }
                ),
                distance: dayFootprints.compactMap(\.walkingDistance).reduce(0, +)
            )
        }
        func statisticsSummary(id: String, includes: (Date) -> Bool) -> WatchStatisticsSummary {
            let footprintsInRange = statisticsFootprints.filter { includes($0.startTime) }
            let transportsInRange = statisticsTransports.filter { includes($0.startTime) }

            var places: [String: (duration: TimeInterval, count: Int)] = [:]
            var activityTotals: [String: (icon: String?, colorHex: String?, duration: TimeInterval, count: Int)] = [:]
            for footprint in footprintsInRange {
                let placeName = footprint.address?.isEmpty == false ? footprint.address! : "未知地点"
                let duration = max(0, footprint.endTime.timeIntervalSince(footprint.startTime))
                var place = places[placeName, default: (0, 0)]
                place.duration += duration
                place.count += 1
                places[placeName] = place

                if let activity = footprint.activityTypeValue.flatMap({ activityByValue[$0] }) {
                    var total = activityTotals[activity.name, default: (activity.icon, activity.colorHex, 0, 0)]
                    total.duration += duration
                    total.count += 1
                    activityTotals[activity.name] = total
                }
            }
            var frequentPlaces = [WatchStatisticsRankItem]()
            frequentPlaces.reserveCapacity(places.count)
            for (name, total) in places {
                frequentPlaces.append(
                    WatchStatisticsRankItem(
                        name: name,
                        icon: nil,
                        colorHex: nil,
                        duration: total.duration,
                        count: total.count
                    )
                )
            }
            frequentPlaces.sort { lhs, rhs in
                lhs.duration == rhs.duration ? lhs.count > rhs.count : lhs.duration > rhs.duration
            }

            var activities = [WatchStatisticsRankItem]()
            activities.reserveCapacity(activityTotals.count)
            for (name, total) in activityTotals {
                activities.append(
                    WatchStatisticsRankItem(
                        name: name,
                        icon: total.icon,
                        colorHex: total.colorHex,
                        duration: total.duration,
                        count: total.count
                    )
                )
            }
            activities.sort { lhs, rhs in
                lhs.duration == rhs.duration ? lhs.count > rhs.count : lhs.duration > rhs.duration
            }

            return WatchStatisticsSummary(
                id: id,
                footprintCount: footprintsInRange.count,
                transportCount: transportsInRange.count,
                frequentPlaces: Array(frequentPlaces.prefix(3)),
                activities: Array(activities.prefix(3))
            )
        }
        let rollingStatisticsRanges: [(id: String, days: Int)] = [
            ("last7Days", 7),
            ("last30Days", 30),
            ("last90Days", 90),
            ("lastYear", 365)
        ]
        var statisticsSummaries = rollingStatisticsRanges.compactMap { range -> WatchStatisticsSummary? in
            guard let cutoff = calendar.date(byAdding: .day, value: -range.days, to: now) else { return nil }
            return statisticsSummary(id: range.id) { $0 >= cutoff }
        }
        let statisticsYears = Set(statisticsFootprints.map { calendar.component(.year, from: $0.startTime) }).sorted(by: >)
        statisticsSummaries += statisticsYears.map { year in
            statisticsSummary(id: "year-\(year)") {
                calendar.component(.year, from: $0) == year
            }
        }
        // The cache bookkeeping happens on the main actor after this returns.
        let statistics: WatchStatisticsSnapshot
        if refreshStatistics {
            statistics = WatchStatisticsSnapshot(summaries: statisticsSummaries, availableYears: statisticsYears)
        } else if let cachedStatistics {
            statistics = cachedStatistics
        } else {
            statistics = WatchStatisticsSnapshot(summaries: statisticsSummaries, availableYears: statisticsYears)
        }
        // Same selection as LocationManager.currentStayFootprint(in:now:),
        // evaluated with the live values copied on the main actor.
        let currentFootprint: Footprint? = {
            guard live.isTracking, !live.isCurrentlyMoving, let anchor = live.potentialStopStartLocation else { return nil }
            return Self.currentStayFootprint(
                in: context, anchor: anchor, placeID: live.matchedPlaceID,
                now: now, distanceThreshold: AppConfig.shared.stayDistanceThreshold
            )
        }()
        let currentLocation = live.lastLocation
            ?? live.potentialStopStartLocation
        let liveStayStart = live.liveStayStart
        let livePlaceName = live.livePlaceName

        return WatchSnapshot(
            currentFootprintID: currentFootprint?.footprintID.uuidString
                ?? (live.isTracking ? liveStayAnchor.map { "ongoing-\($0.timestamp.timeIntervalSince1970)" } : nil),
            currentLatitude: currentLocation?.coordinate.latitude,
            currentLongitude: currentLocation?.coordinate.longitude,
            placeName: livePlaceName ?? "正在定位",
            address: currentFootprint?.reason,
            startedAt: liveStayStart,
            isTracking: live.isTracking,
            currentActivityID: currentFootprint?.getActivityType(from: activityTypes)?.id.uuidString,
            currentTransportType: currentTransportPresentation.type,
            currentTransportStartedAt: currentTransportPresentation.startedAt,
            currentAverageSpeed: currentAverageSpeed,
            todayFootprintCount: footprints.count,
            todayDistance: footprints.compactMap(\.walkingDistance).reduce(0, +),
            activities: activities,
            todayTimeline: timeline(footprints: footprints, transports: todayTransports),
            recentDays: recentDays,
            statistics: statistics
        )
    }

    nonisolated static func currentTransportPresentation(
        persistedType: String?,
        persistedStartedAt: Date?,
        isCurrentlyMoving: Bool,
        provisionalType: String,
        provisionalStartedAt: Date?
    ) -> (type: String?, startedAt: Date?) {
        if let persistedType {
            return (persistedType, persistedStartedAt)
        }
        guard isCurrentlyMoving else { return (nil, nil) }
        return (provisionalType, provisionalStartedAt)
    }

    /// Matches the iPhone transport model: accumulated route distance divided
    /// by elapsed route time. A persisted TransportRecord is authoritative;
    /// before one exists, calculate the same formula from the current route.
    nonisolated static func currentMovementAverageSpeed(
        persistedAverageSpeed: Double?,
        locations: [CLLocation],
        movingStartedAt: Date?,
        now: Date,
        isCurrentlyMoving: Bool
    ) -> Double? {
        guard isCurrentlyMoving, let movingStartedAt else { return nil }
        let route = locations
            .filter { location in
                location.timestamp <= now
                    && location.timestamp >= movingStartedAt
                    && location.horizontalAccuracy > 0
                    && location.horizontalAccuracy <= AppConfig.shared.habitAnalysisAccuracyThreshold
                    && CLLocationCoordinate2DIsValid(location.coordinate)
            }
            .sorted { $0.timestamp < $1.timestamp }
        guard let first = route.first,
              let last = route.last,
              route.count >= 2,
              now.timeIntervalSince(last.timestamp) < AppConfig.shared.currentLocationFreshnessThreshold,
              last.speed < 0 || last.speed >= AppConfig.shared.stationaryDwellSpeed else { return nil }
        if let persistedAverageSpeed,
           persistedAverageSpeed.isFinite,
           persistedAverageSpeed > 0 {
            return persistedAverageSpeed
        }

        let duration = last.timestamp.timeIntervalSince(first.timestamp)
        guard duration > 0 else { return nil }
        let speed = TimelineBuilder.calculateDistance(route) / duration
        return speed.isFinite && speed > 0 ? speed : nil
    }

    /// Single source of truth for the current persisted trip. Both Watch and
    /// Live Activity must select the same record; otherwise one surface can
    /// retain the previous trip while another independently classifies the new one.
    nonisolated static func currentTransportRecord(
        in context: ModelContext,
        now: Date,
        isCurrentlyMoving: Bool,
        movingStartedAt: Date?
    ) -> TransportRecord? {
        guard isCurrentlyMoving else { return nil }
        let recentThreshold = now.addingTimeInterval(-AppConfig.shared.currentTransportLookback)
        let descriptor = FetchDescriptor<TransportRecord>(
            predicate: #Predicate {
                $0.statusRaw == "active" && $0.startTime <= now && $0.endTime >= recentThreshold
            },
            sortBy: [SortDescriptor(\.endTime, order: .reverse)]
        )
        return ((try? context.fetch(descriptor)) ?? []).first { transport in
            guard let movingStartedAt else { return true }
            return transport.endTime >= movingStartedAt
        }
    }

    nonisolated static func currentStayFootprint(
        in context: ModelContext,
        anchor: CLLocation,
        placeID: UUID?,
        now: Date,
        distanceThreshold: Double,
        continuationTolerance: TimeInterval = AppConfig.shared.activityContinuationTolerance
    ) -> Footprint? {
        let stayStart = anchor.timestamp
        let lookupStart = stayStart.addingTimeInterval(-continuationTolerance)
        let interruptionEnd = latestStayInterruptionEnd(in: context, after: lookupStart, now: now)
        // A continuing stay can be split at midnight; select its latest segment.
        let descriptor = FetchDescriptor<Footprint>(
            predicate: #Predicate {
                $0.statusValue != "ignored" && $0.endTime >= lookupStart && $0.startTime <= now
            },
            sortBy: [SortDescriptor(\.startTime, order: .reverse), SortDescriptor(\.endTime, order: .reverse)]
        )
        let matches = ((try? context.fetch(descriptor)) ?? []).filter { candidate in
            // A return to the same place is a new visit. An old live anchor
            // must not select an earlier edited stay across a recorded trip.
            if let interruptionEnd, candidate.startTime < interruptionEnd {
                // Arrival fixes can belong to both the transport's tail and
                // the new stay. Allow that existing sampling seam, but never
                // revive a visit which ended before the return trip completed.
                guard candidate.endTime > interruptionEnd,
                      candidate.startTime >= interruptionEnd.addingTimeInterval(-continuationTolerance)
                else { return false }
            }
            // Once the current stay has a recognized place, that identity is
            // authoritative. A nearby place inside the same distance threshold
            // must not lend its activity type to this visit.
            if let placeID { return candidate.placeID == placeID }
            return CLLocation(latitude: candidate.latitude, longitude: candidate.longitude)
                .distance(from: anchor) < distanceThreshold
        }

        // Activity-only edits deliberately keep the current stay extendable. The
        // live processor may advance its provisional anchor a few seconds beyond
        // the persisted footprint end; retain that edited record across this
        // sampling seam instead of briefly falling back to an unknown activity.
        // Preserve edits within the selected visit, not ahead of a newer visit.
        return matches.first(where: {
            $0.endTime >= stayStart ||
            (($0.status != .manual || $0.allowsAutomaticDurationExtension) && $0.endTime >= lookupStart)
        })
    }

    nonisolated static func latestStayInterruptionEnd(in context: ModelContext, after start: Date, now: Date) -> Date? {
        var descriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.statusRaw != "ignored" && $0.endTime > start && $0.endTime <= now
        }, sortBy: [SortDescriptor(\.endTime, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.endTime
    }

    /// A persisted footprint that overlaps the provisional anchor is the same
    /// ongoing stay. Prefer its earlier start so an in-memory anchor recovery
    /// cannot reset the duration shown by iPhone, Watch, or Live Activity.
    nonisolated static func continuousStayStart(
        anchorStart: Date,
        persistedStart: Date?,
        persistedEnd: Date?,
        interruptionEnd: Date? = nil,
        continuationTolerance: TimeInterval = 0
    ) -> Date {
        if let interruptionEnd, interruptionEnd > anchorStart {
            return max(interruptionEnd, persistedStart ?? interruptionEnd)
        }
        guard let persistedStart,
              let persistedEnd,
              persistedEnd.addingTimeInterval(continuationTolerance) >= anchorStart else { return anchorStart }
        return min(anchorStart, persistedStart)
    }

    func applyActivityChange(footprintID: String, activityID: String?, stayStartedAt: Date? = nil) {
        guard let context = modelContext else {
            UserDefaults.standard.set(footprintID, forKey: pendingActivityFootprintKey)
            UserDefaults.standard.set(activityID ?? "", forKey: pendingActivityIDKey)
            if let stayStartedAt {
                UserDefaults.standard.set(stayStartedAt.timeIntervalSince1970, forKey: pendingActivityStayStartKey)
            } else {
                UserDefaults.standard.removeObject(forKey: pendingActivityStayStartKey)
            }
            return
        }

        // The Watch snapshot ID can be stale for the same visit: an `ongoing-*`
        // placeholder may have become a persisted Footprint, or a timeline
        // rebuild may have replaced the record. The stay start the Watch saw is
        // validated against the live anchor by `updateCurrentStayActivity`, so a
        // delayed request from an earlier visit can never relabel the current one.
        if let stayStartedAt,
           let anchor = LocationManager.shared.potentialStopStartLocation,
           LocationManager.shared.isTracking,
           !LocationManager.shared.isCurrentlyMoving,
           anchor.timestamp.timeIntervalSince1970 == stayStartedAt.timeIntervalSince1970 {
            LocationManager.shared.updateCurrentStayActivity(
                to: activityID, expectedStart: stayStartedAt, in: context
            )
            return
        }
        if footprintID.hasPrefix("ongoing-"),
           let timestamp = Double(footprintID.dropFirst("ongoing-".count)) {
            LocationManager.shared.updateCurrentStayActivity(
                to: activityID, expectedStart: Date(timeIntervalSince1970: timestamp), in: context
            )
            syncSnapshot()
            return
        }
        guard let id = UUID(uuidString: footprintID) else { return }
        let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate { $0.footprintID == id })
        guard let footprint = try? context.fetch(descriptor).first else { return }
        footprint.updateActivityType(to: activityID, in: context)
        try? context.save()
        needsStatisticsRefresh = true
        syncSnapshot()
        NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
    }

    /// Watch map routes only need to convey the shape of a trip on a tiny screen, so the
    /// full GPS trace is thinned to a fixed point budget to keep the WatchConnectivity payload small.
    nonisolated private static func downsampledRoute(from pointsData: Data, maxCount: Int = 40) -> [WatchCoordinate]? {
        guard let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: pointsData), decoded.count >= 2 else { return nil }
        guard decoded.count > maxCount else {
            return decoded.map { WatchCoordinate(lat: $0.lat, lon: $0.lon) }
        }
        let step = Double(decoded.count - 1) / Double(maxCount - 1)
        return (0..<maxCount).map { i in
            let index = min(Int((Double(i) * step).rounded()), decoded.count - 1)
            let point = decoded[index]
            return WatchCoordinate(lat: point.lat, lon: point.lon)
        }
    }

    private func applyPendingActivityChangeIfNeeded() {
        guard let footprintID = UserDefaults.standard.string(forKey: pendingActivityFootprintKey),
              let activityID = UserDefaults.standard.string(forKey: pendingActivityIDKey) else { return }
        let stayStartedAt = UserDefaults.standard.object(forKey: pendingActivityStayStartKey) as? Double
        UserDefaults.standard.removeObject(forKey: pendingActivityFootprintKey)
        UserDefaults.standard.removeObject(forKey: pendingActivityIDKey)
        UserDefaults.standard.removeObject(forKey: pendingActivityStayStartKey)
        applyActivityChange(
            footprintID: footprintID,
            activityID: activityID.isEmpty ? nil : activityID,
            stayStartedAt: stayStartedAt.map(Date.init(timeIntervalSince1970:))
        )
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.syncSnapshot() }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if message["requestSnapshot"] as? Bool == true {
            DispatchQueue.main.async { self.syncSnapshot(forceCurrentStateDelivery: true) }
            return
        }
        if message["confirmArrival"] as? Bool == true {
            DispatchQueue.main.async {
                Task { @MainActor in
                    await LocationManager.shared.confirmArrival()
                }
            }
            return
        }
        guard let footprintID = message["footprintID"] as? String else { return }
        let activityID = (message["activityID"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let stayStartedAt = (message["stayStartedAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        DispatchQueue.main.async {
            self.applyActivityChange(footprintID: footprintID, activityID: activityID, stayStartedAt: stayStartedAt)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if message["requestSnapshot"] as? Bool == true {
            DispatchQueue.main.async {
                // Return the compact current state on the request's own reply
                // channel so opening the Watch app always has a direct payload
                // to persist and reload the complication. The complete snapshot
                // can exceed the message size limit; it still arrives through
                // the application context updated by the same call.
                Task { @MainActor in
                    replyHandler(await self.publishSnapshot(forceCurrentStateDelivery: true) ?? [:])
                }
            }
            return
        }
        if message["confirmArrival"] as? Bool == true {
            DispatchQueue.main.async {
                Task { @MainActor in
                    let succeeded = await LocationManager.shared.confirmArrival()
                    replyHandler(["success": succeeded])
                }
            }
            return
        }
        self.session(session, didReceiveMessage: message)
        replyHandler(["accepted": true])
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        self.session(session, didReceiveMessage: userInfo)
    }
}
