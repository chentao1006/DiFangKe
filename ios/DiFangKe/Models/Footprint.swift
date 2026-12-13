import Foundation
import SwiftData
import CoreLocation

// We use Enum to represent Footprint status
enum FootprintStatus: String, Codable {
    case candidate
    case confirmed
    case ignored
    case manual // 人工修改或添加
}

// 照片元数据，用于跨设备找回照片（Cloud Identifier 方案）
struct PhotoMetadata: Codable, Equatable {
    var localIdentifier: String
    var cloudIdentifier: String?
}

/// Decoded, derived coordinate data for one footprint. Immutable once built.
final class FootprintGeometry: @unchecked Sendable {
    let latitudeData: Data
    let longitudeData: Data
    let latitudes: [Double]
    let longitudes: [Double]
    let coordinates: [CLLocationCoordinate2D]
    let meanLatitude: Double
    let meanLongitude: Double

    init(latitudeData: Data, longitudeData: Data, latitudes: [Double], longitudes: [Double]) {
        self.latitudeData = latitudeData
        self.longitudeData = longitudeData
        self.latitudes = latitudes
        self.longitudes = longitudes
        self.coordinates = zip(latitudes, longitudes).map { CLLocationCoordinate2D(latitude: $0, longitude: $1) }
        self.meanLatitude = latitudes.isEmpty ? 0 : latitudes.reduce(0, +) / Double(latitudes.count)
        self.meanLongitude = longitudes.isEmpty ? 0 : longitudes.reduce(0, +) / Double(longitudes.count)
    }

    convenience init(latitudeData: Data, longitudeData: Data) {
        self.init(
            latitudeData: latitudeData,
            longitudeData: longitudeData,
            latitudes: (try? JSONDecoder().decode([Double].self, from: latitudeData)) ?? [],
            longitudes: (try? JSONDecoder().decode([Double].self, from: longitudeData)) ?? []
        )
    }
}

/// Process-wide, thread-safe memo of decoded footprint geometry. Entries are
/// keyed by footprintID and only served while the stored Data still matches,
/// so another context's edits or a sync refresh never return stale geometry.
/// Never persisted; NSCache evicts under memory pressure.
final class FootprintGeometryCache: @unchecked Sendable {
    static let shared = FootprintGeometryCache()

    private let cache = NSCache<NSUUID, FootprintGeometry>()

    func geometry(for id: UUID, latitudeData: Data, longitudeData: Data) -> FootprintGeometry {
        let key = id as NSUUID
        if let cached = cache.object(forKey: key),
           cached.latitudeData == latitudeData,
           cached.longitudeData == longitudeData {
            return cached
        }
        let built = FootprintGeometry(latitudeData: latitudeData, longitudeData: longitudeData)
        cache.setObject(built, forKey: key)
        return built
    }

    /// Setter path: reuse the already-known values instead of decoding again.
    func updateLatitudes(for id: UUID, latitudeData: Data, latitudes: [Double], longitudeData: Data) {
        let key = id as NSUUID
        guard let cached = cache.object(forKey: key), cached.longitudeData == longitudeData else {
            cache.removeObject(forKey: key)
            return
        }
        cache.setObject(FootprintGeometry(latitudeData: latitudeData, longitudeData: longitudeData,
                                          latitudes: latitudes, longitudes: cached.longitudes), forKey: key)
    }

    func updateLongitudes(for id: UUID, longitudeData: Data, longitudes: [Double], latitudeData: Data) {
        let key = id as NSUUID
        guard let cached = cache.object(forKey: key), cached.latitudeData == latitudeData else {
            cache.removeObject(forKey: key)
            return
        }
        cache.setObject(FootprintGeometry(latitudeData: latitudeData, longitudeData: longitudeData,
                                          latitudes: cached.latitudes, longitudes: longitudes), forKey: key)
    }
}

@Model
final class Footprint {
    var footprintID: UUID = UUID()
    var date: Date = Date()
    var startTime: Date = Date()
    var endTime: Date = Date()
    
    var latitudeData: Data = Data()
    var longitudeData: Data = Data()
    
    var locationHash: String = ""
    // Computed property for duration ensures synchronization with startTime and endTime
    // Marking as non-stored to avoid data drift
    var duration: TimeInterval {
        get { max(0, endTime.timeIntervalSince(startTime)) }
        set { /* No-op: duration is derived from start/end times */ }
    }
    var reason: String?
    var statusValue: String = "candidate"
    var aiScore: Float = 0.0
    var placeID: UUID?
    
    var photoAssetIDsData: Data = Data()
    var photoMetadataData: Data = Data() // 存储云端同步元数据
    var address: String?
    // Canonical hierarchy from reverse geocoding. Keep these separate from
    // display address/place name so statistics never infer geography from POI text.
    var countryCode: String?
    var countryName: String?
    var cityName: String?
    
    var isHighlight: Bool?
    var isPlaceSuggestionIgnored: Bool = false
    var aiAnalyzed: Bool = false
    var isAddressEditedByHand: Bool = false
    var activityTypeValue: String?
    var allowsAutomaticDurationExtension: Bool = false
    
    // Health metrics
    var stepCount: Int?
    var walkingDistance: Double?
    var floorsAscended: Int?
    
    var status: FootprintStatus {
        get { FootprintStatus(rawValue: statusValue) ?? .candidate }
        set { statusValue = newValue.rawValue }
    }

    var isUserModifiedForDailySummary: Bool {
        if status == .manual || status == .confirmed {
            return true
        }

        if isAddressEditedByHand || isHighlight == true || !photoAssetIDs.isEmpty {
            return true
        }

        if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }

        return false
    }
    
    func getActivityType(from allActivities: [ActivityType]) -> ActivityType? {
        guard let val = activityTypeValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !val.isEmpty else { return nil }
        return allActivities.first { $0.id.uuidString == val || $0.name == val }
    }
    
    // Decoded geometry is memoized outside the model (see FootprintGeometryCache)
    // and validated against the stored Data, so repeated reads from sort
    // comparators, filters and view bodies are O(1) without schema changes.
    private var geometry: FootprintGeometry {
        FootprintGeometryCache.shared.geometry(
            for: footprintID, latitudeData: latitudeData, longitudeData: longitudeData
        )
    }

    // Computed property to reconstruct CLLocationCoordinate2D
    var coordinates: [CLLocationCoordinate2D] {
        geometry.coordinates
    }
    
    var latitude: Double {
        geometry.meanLatitude
    }
    
    var longitude: Double {
        geometry.meanLongitude
    }
    
    @Transient private var _cachedPhotoIDs: [String]?
 
    var latitudeArray: [Double] {
        get { geometry.latitudes }
        set { 
            let encoded = (try? JSONEncoder().encode(newValue)) ?? Data()
            latitudeData = encoded
            FootprintGeometryCache.shared.updateLatitudes(
                for: footprintID, latitudeData: encoded, latitudes: newValue, longitudeData: longitudeData
            )
        }
    }
 
    var longitudeArray: [Double] {
        get { geometry.longitudes }
        set { 
            let encoded = (try? JSONEncoder().encode(newValue)) ?? Data()
            longitudeData = encoded
            FootprintGeometryCache.shared.updateLongitudes(
                for: footprintID, longitudeData: encoded, longitudes: newValue, latitudeData: latitudeData
            )
        }
    }
 
    @Transient private var _cachedPhotoMetadata: [PhotoMetadata]?
 
     var photoAssetIDs: [String] {
         get { 
             if let cached = _cachedPhotoIDs { return cached }
             let decoded = (try? JSONDecoder().decode([String].self, from: photoAssetIDsData)) ?? []
             _cachedPhotoIDs = decoded
             return decoded
         }
         set { 
             _cachedPhotoIDs = newValue
             photoAssetIDsData = (try? JSONEncoder().encode(newValue)) ?? Data() 
         }
     }
  
    var photoMetadata: [PhotoMetadata] {
        get {
            if let cached = _cachedPhotoMetadata { return cached }
            let decoded = (try? JSONDecoder().decode([PhotoMetadata].self, from: photoMetadataData)) ?? []
            _cachedPhotoMetadata = decoded
            return decoded
        }
        set {
            _cachedPhotoMetadata = newValue
            photoMetadataData = (try? JSONEncoder().encode(newValue)) ?? Data()
        }
    }
 
    
    var footprintLocations: [CLLocationCoordinate2D] {
        get {
            geometry.coordinates
        }
        set {
            self.latitudeArray = newValue.map { $0.latitude }
            self.longitudeArray = newValue.map { $0.longitude }
        }
    }
    
    init(footprintID: UUID = UUID(),
         date: Date,
         startTime: Date,
         endTime: Date,
         footprintLocations: [CLLocationCoordinate2D],
         locationHash: String,
         duration: TimeInterval,
         reason: String? = nil,
         status: FootprintStatus = .candidate,
         aiScore: Float = 0.0,
         isHighlight: Bool? = nil,
         placeID: UUID? = nil,
         photoAssetIDs: [String] = [],
         address: String? = nil,
         isPlaceSuggestionIgnored: Bool = false,
         aiAnalyzed: Bool = false,
         isAddressEditedByHand: Bool = false,
         activityType: ActivityType? = nil,
         activityTypeValue: String? = nil,
         stepCount: Int? = nil,
         walkingDistance: Double? = nil,
         floorsAscended: Int? = nil) {
        
        self.footprintID = footprintID
        self.date = date
        self.startTime = startTime
        self.endTime = endTime
        self.locationHash = locationHash
        self.duration = duration
        self.reason = reason
        self.statusValue = status.rawValue
        self.aiScore = aiScore
        self.isHighlight = isHighlight
        self.placeID = placeID
        self.address = address
        self.isPlaceSuggestionIgnored = isPlaceSuggestionIgnored
        self.aiAnalyzed = aiAnalyzed
        self.isAddressEditedByHand = isAddressEditedByHand
        self.activityTypeValue = activityTypeValue ?? activityType?.id.uuidString
        self.stepCount = stepCount
        self.walkingDistance = walkingDistance
        self.floorsAscended = floorsAscended
        
        // Use setters for computed properties
        self.latitudeArray = footprintLocations.map { $0.latitude }
        self.longitudeArray = footprintLocations.map { $0.longitude }
        self.photoAssetIDs = photoAssetIDs
    }
    
    func markManualMetadataEdit() {
        // Metadata edits preserve automatic duration growth; time edits and
        // splits already marked manual retain their explicit boundary.
        if status != .manual { allowsAutomaticDurationExtension = true }
        status = .manual
    }

    func setManualActivityType(_ value: String?) {
        markManualMetadataEdit()
        let trimmedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        activityTypeValue = trimmedValue?.isEmpty == true ? nil : trimmedValue
    }

    /// Extend only a continuous, observed stay. Never cross a transport or a
    /// separately persisted stay (especially either side of a manual split).
    /// Main-actor tracking state that `extendActivityEditedStay` depends on.
    struct CurrentStayLiveState: @unchecked Sendable {
        let anchor: CLLocation?
        let isMoving: Bool
    }

    #if !WIDGET_EXTENSION
    @MainActor
    static var currentStayLiveState: CurrentStayLiveState {
        CurrentStayLiveState(anchor: LocationManager.shared.potentialStopStartLocation,
                             isMoving: LocationManager.shared.uiIsMoving)
    }
    #endif

    @MainActor
    static func extendActivityEditedStay(start: Date, end: Date, coordinate: CLLocationCoordinate2D,
                                        context: ModelContext) -> Bool {
        #if !WIDGET_EXTENSION
        let liveState = currentStayLiveState
        #else
        let liveState = CurrentStayLiveState(anchor: nil, isMoving: true)
        #endif
        return extendActivityEditedStay(start: start, end: end, coordinate: coordinate,
                                        liveState: liveState, context: context)
    }

    /// Background-safe variant: the caller captures live tracking state on main.
    static func extendActivityEditedStay(start: Date, end: Date, coordinate: CLLocationCoordinate2D,
                                        liveState: CurrentStayLiveState,
                                        context: ModelContext) -> Bool {
        guard end > start else { return false }
        // Successive GPS batches do not share a timestamp. Allow a short
        // sampling gap while still checking every intervening persisted boundary.
        #if !WIDGET_EXTENSION
        let anchor = liveState.anchor
        let activeCurrentStay = Calendar.current.isDateInToday(end) &&
            !liveState.isMoving &&
            anchor.map { $0.timestamp <= start &&
                $0.distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) < AppConfig.shared.stayDistanceThreshold
            } == true
        let earliestPreviousEnd = activeCurrentStay
            ? Calendar.current.startOfDay(for: start)
            : start.addingTimeInterval(-60)
        #else
        // No LocationManager in the widget extension, so there is never an active current stay to extend from today's start.
        let activeCurrentStay = false
        let earliestPreviousEnd = start.addingTimeInterval(-60)
        #endif
        let descriptor: FetchDescriptor<Footprint>
        if activeCurrentStay {
            descriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
                $0.statusValue == "manual" && $0.startTime <= end &&
                $0.endTime >= earliestPreviousEnd && $0.endTime < end
            }, sortBy: [SortDescriptor(\.startTime, order: .reverse)])
        } else {
            descriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
                $0.statusValue == "manual" && $0.allowsAutomaticDurationExtension &&
                $0.startTime <= start && $0.endTime >= earliestPreviousEnd && $0.endTime < end
            }, sortBy: [SortDescriptor(\.startTime, order: .reverse)])
        }
        guard let existing = (try? context.fetch(descriptor))?.first,
              Calendar.current.isDate(existing.startTime, inSameDayAs: end.addingTimeInterval(-0.001)),
              !existing.footprintLocations.isEmpty,
              CLLocation(latitude: existing.latitude, longitude: existing.longitude)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) < AppConfig.shared.stayDistanceThreshold else { return false }
        #if !WIDGET_EXTENSION
        if activeCurrentStay, let anchor,
           anchor.timestamp > existing.endTime { return false }
        #endif
        let extensionStart = existing.endTime
        let ownID = existing.footprintID
        let otherStays = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.footprintID != ownID && $0.statusValue != "ignored" &&
            $0.startTime < end && $0.endTime > extensionStart
        })
        let transports = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.statusRaw != "ignored" && $0.startTime < end && $0.endTime > extensionStart
        })
        guard let stays = try? context.fetch(otherStays), stays.isEmpty,
              let trips = try? context.fetch(transports), trips.isEmpty else { return false }
        existing.endTime = end
        #if !WIDGET_EXTENSION
        if activeCurrentStay { existing.allowsAutomaticDurationExtension = true }
        #endif
        return true
    }

    /// A user merge of the active stay fixes its past boundaries but still
    /// permits future observations at that place to extend the merged record.
    #if !WIDGET_EXTENSION
    @MainActor
    static func resumeMergedCurrentStay(_ merged: Footprint, context: ModelContext) {
        guard Calendar.current.isDateInToday(merged.endTime),
              let anchor = LocationManager.shared.potentialStopStartLocation,
              let current = LocationManager.shared.lastLocation,
              anchor.timestamp <= merged.endTime,
              (current.timestamp >= merged.startTime ||
               LocationManager.shared.isHoldingStationaryStay),
              (Date().timeIntervalSince(current.timestamp) < 30 * 60 ||
               LocationManager.shared.isHoldingStationaryStay),
              !merged.footprintLocations.isEmpty else { return }
        let center = CLLocation(latitude: merged.latitude, longitude: merged.longitude)
        let radius = AppConfig.shared.stayDistanceThreshold
        guard center.distance(from: anchor) < radius,
              center.distance(from: current) < radius else { return }
        // Count only matching rows instead of loading every footprint/trip.
        let mergedID = merged.footprintID
        let mergedEnd = merged.endTime
        let manualWindowStart = mergedEnd.addingTimeInterval(-5 * 60)
        let now = Date()
        let otherManual = (try? context.fetchCount(FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.footprintID != mergedID && $0.statusValue == "manual" &&
            $0.startTime >= manualWindowStart && $0.startTime <= now
        }))).map { $0 > 0 } ?? true
        let interveningTrip = (try? context.fetchCount(FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.statusRaw != "ignored" && $0.startTime < now && $0.endTime > mergedEnd
        }))).map { $0 > 0 } ?? true
        guard !otherManual, !interveningTrip else { return }
        merged.allowsAutomaticDurationExtension = true
        if LocationManager.shared.isHoldingStationaryStay {
            let heldCurrent = CLLocation(latitude: current.coordinate.latitude,
                                         longitude: current.coordinate.longitude)
            continueCurrentEditedStay(merged, anchor: anchor, current: heldCurrent,
                                      rawPoints: [], context: context, holdingStationaryStay: true)
        }
    }
    #endif

    /// Automatic and edited stays share the same continuity and boundary checks.
    /// Continue automatic and edited stays through the same boundary checks.
    /// The current stay anchor must overlap the record being extended.
    /// Absorb an automatic same-place fragment created after that edit while
    /// preserving the manual record's start, activity, address and identity.
    @discardableResult
    static func continueCurrentEditedStay(
        _ manual: Footprint,
        anchor: CLLocation,
        current: CLLocation,
        rawPoints: [CLLocation],
        context: ModelContext,
        holdingStationaryStay: Bool = false,
        now: Date = Date()
    ) -> Bool {
        guard manual.status != .ignored,
              Calendar.current.isDateInToday(manual.endTime),
              anchor.timestamp <= manual.endTime,
              current.timestamp >= manual.endTime,
              !manual.footprintLocations.isEmpty else { return false }
        let mayExtendHeldStay = manual.status != .manual || manual.allowsAutomaticDurationExtension
        let center = CLLocation(latitude: manual.latitude, longitude: manual.longitude)
        let radius = AppConfig.shared.stayDistanceThreshold
        guard center.distance(from: anchor) < radius,
              center.distance(from: current) < radius else { return false }

        // Every check below only concerns stays ending at/after
        // min(start, end) - 5 min or starting at/after end - 5 min, and trips
        // ending after the (only ever growing) manual end. Fetch just those.
        let initialEnd = manual.endTime
        defer {
            if manual.endTime != initialEnd {
                manual.duration = manual.endTime.timeIntervalSince(manual.startTime)
            }
        }
        let stayStart = manual.startTime
        let stayEndLowerBound = min(manual.startTime, initialEnd).addingTimeInterval(-5 * 60)
        let stayStartLowerBound = initialEnd.addingTimeInterval(-5 * 60)
        let allStays = (try? context.fetch(FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.endTime >= stayEndLowerBound || $0.startTime >= stayStartLowerBound
        }))) ?? []
        let allTransports = (try? context.fetch(FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.statusRaw != "ignored" && $0.endTime > stayStart
        }))) ?? []
        guard !allTransports.contains(where: {
            $0.startTime > stayStart && $0.endTime <= initialEnd
        }) else { return false }
        let ownID = manual.footprintID
        // A later manual stay is an explicit split/visit boundary.
        guard !allStays.contains(where: {
            $0.footprintID != ownID && $0.status == .manual &&
            $0.startTime >= manual.endTime.addingTimeInterval(-5 * 60) &&
            $0.startTime <= current.timestamp
        }) else { return false }
        guard !allStays.contains(where: {
            $0.footprintID != ownID && $0.status == .manual &&
            abs($0.endTime.timeIntervalSince(manual.startTime)) <= 5 * 60 &&
            center.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) < radius
        }) else { return false }

        var changed = false
        let continuation = rawPoints.filter {
            $0.timestamp >= manual.endTime && $0.timestamp <= current.timestamp &&
            $0.horizontalAccuracy > 0 &&
            $0.horizontalAccuracy < AppConfig.shared.habitAnalysisAccuracyThreshold
        }
        let nearbyCount = continuation.filter { center.distance(from: $0) < radius }.count
        let observedContinuation = continuation.count >= 2 &&
            nearbyCount * 5 >= continuation.count * 4 &&
            continuation.allSatisfy({ center.distance(from: $0) < max(500, radius * 2) })
        let successorGap = max(5 * 60, current.timestamp.timeIntervalSince(manual.endTime))
        let adjacentAutomaticStay = allStays.contains {
            $0.footprintID != ownID && $0.status != .manual && $0.status != .ignored &&
            $0.startTime >= manual.endTime.addingTimeInterval(-60) &&
            $0.startTime <= manual.endTime.addingTimeInterval(successorGap) &&
            center.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) < radius
        }
        guard observedContinuation || adjacentAutomaticStay ||
              (holdingStationaryStay && mayExtendHeldStay) else { return false }

        var absorbedIDs = Set<UUID>()
        while let next = allStays.filter({
            $0.footprintID != ownID && !absorbedIDs.contains($0.footprintID) &&
            $0.status != .manual && $0.status != .ignored &&
            $0.startTime >= manual.endTime.addingTimeInterval(-60) &&
            $0.startTime <= manual.endTime.addingTimeInterval(successorGap)
        }).min(by: { $0.startTime < $1.startTime }) {
            guard next.endTime <= min(now, current.timestamp.addingTimeInterval(60)),
                  center.distance(from: CLLocation(latitude: next.latitude, longitude: next.longitude)) < radius,
                  !allStays.contains(where: {
                      $0.footprintID != ownID && $0.footprintID != next.footprintID &&
                      !absorbedIDs.contains($0.footprintID) && $0.status != .ignored &&
                      $0.startTime < next.startTime && $0.endTime > manual.endTime
                  }),
                  !allTransports.contains(where: {
                      $0.statusRaw != "ignored" && $0.startTime < next.endTime && $0.endTime > manual.endTime
                  }) else { break }
            manual.endTime = max(manual.endTime, next.endTime)
            manual.footprintLocations.append(contentsOf: next.footprintLocations)
            var photos = manual.photoAssetIDs
            for id in next.photoAssetIDs where !photos.contains(id) { photos.append(id) }
            manual.photoAssetIDs = photos
            var metadata = manual.photoMetadata
            for item in next.photoMetadata where !metadata.contains(where: { $0.localIdentifier == item.localIdentifier }) {
                metadata.append(item)
            }
            manual.photoMetadata = metadata
            absorbedIDs.insert(next.footprintID)
            context.delete(next)
            changed = true
        }

        guard let latest = continuation.last(where: { center.distance(from: $0) < radius })?.timestamp else {
            let wasExtendable = manual.allowsAutomaticDurationExtension
            manual.allowsAutomaticDurationExtension = true
            if holdingStationaryStay && !allStays.contains(where: {
                $0.footprintID != ownID && !absorbedIDs.contains($0.footprintID) &&
                $0.status != .ignored && $0.startTime < now && $0.endTime > manual.endTime
            }) && !allTransports.contains(where: {
                $0.statusRaw != "ignored" && $0.startTime < now && $0.endTime > manual.endTime
            }) && now > manual.endTime {
                manual.endTime = now
                changed = true
            }
            return changed || !wasExtendable
        }
        let remainingStay = allStays.contains {
            $0.footprintID != ownID && !absorbedIDs.contains($0.footprintID) &&
            $0.status != .ignored && $0.startTime < latest && $0.endTime > manual.endTime
        }
        guard !remainingStay else { return changed }
        if latest > manual.endTime && !allTransports.contains(where: {
            $0.statusRaw != "ignored" && $0.startTime < latest && $0.endTime > manual.endTime
        }) {
            manual.endTime = latest
            changed = true
        }
        if holdingStationaryStay && mayExtendHeldStay &&
            !allStays.contains(where: {
                $0.footprintID != ownID && !absorbedIDs.contains($0.footprintID) &&
                $0.status != .ignored && $0.startTime < now && $0.endTime > manual.endTime
            }) && !allTransports.contains(where: {
                $0.statusRaw != "ignored" && $0.startTime < now && $0.endTime > manual.endTime
            }) && now > manual.endTime {
            manual.endTime = now
            changed = true
        }
        let wasExtendable = manual.allowsAutomaticDurationExtension
        manual.allowsAutomaticDurationExtension = true
        return changed || !wasExtendable
    }

    /// Repair a near-contiguous automatic fragment beside a manually kept stay.
    /// The user's manual record keeps its identity and edited fields; a second
    /// manual stay or a trip remains an explicit boundary.
    static func absorbAdjacentAutomaticContinuations(
        _ footprints: [Footprint], transports: [TransportRecord], context: ModelContext
    ) -> Bool {
        var ordered = footprints.filter { $0.status != .ignored }
            .sorted { $0.startTime < $1.startTime }
        var changed = false
        var index = 0
        while index + 1 < ordered.count {
            let keeper = ordered[index]
            let next = ordered[index + 1]
            let gap = next.startTime.timeIntervalSince(keeper.endTime)
            let radius = AppConfig.shared.stayDistanceThreshold
            let samePlace = keeper.placeID != nil && keeper.placeID == next.placeID ||
                CLLocation(latitude: keeper.latitude, longitude: keeper.longitude)
                    .distance(from: CLLocation(latitude: next.latitude, longitude: next.longitude)) < radius
            let tripBetween = transports.contains {
                $0.statusRaw != "ignored" && $0.startTime < next.endTime &&
                $0.endTime > keeper.endTime
            }
            let manualBoundary = ordered.contains {
                $0.footprintID != keeper.footprintID && $0.footprintID != next.footprintID &&
                $0.status == .manual && $0.startTime >= keeper.endTime &&
                $0.startTime <= next.endTime
            }
            guard keeper.status == .manual, next.status != .manual,
                  Calendar.current.isDate(keeper.startTime, inSameDayAs: next.startTime),
                  gap >= -60, gap <= 5 * 60, samePlace,
                  !tripBetween, !manualBoundary else {
                index += 1
                continue
            }
            keeper.endTime = max(keeper.endTime, next.endTime)
            keeper.footprintLocations.append(contentsOf: next.footprintLocations)
            var photos = keeper.photoAssetIDs
            for id in next.photoAssetIDs where !photos.contains(id) { photos.append(id) }
            keeper.photoAssetIDs = photos
            var metadata = keeper.photoMetadata
            for item in next.photoMetadata where !metadata.contains(where: { $0.localIdentifier == item.localIdentifier }) {
                metadata.append(item)
            }
            keeper.photoMetadata = metadata
            keeper.allowsAutomaticDurationExtension = true
            context.delete(next)
            ordered.remove(at: index + 1)
            changed = true
        }
        return changed
    }

    @discardableResult
    static func removeAutomaticFootprintsOwnedByManual(_ footprints: [Footprint], context: ModelContext) -> Set<UUID> {
        let manuals = footprints.filter { $0.status == .manual }
        var removed = Set<UUID>()
        for footprint in footprints where footprint.status != .manual && footprint.status != .ignored && footprint.endTime > footprint.startTime {
            guard Footprint.automaticStayIntervals(start: footprint.startTime, end: footprint.endTime, manuals: manuals).isEmpty else { continue }
            // Preserve the manual record verbatim, including intentionally cleared fields.
            removed.insert(footprint.footprintID)
            context.delete(footprint)
        }
        return removed
    }

    /// Manual edits own their time ranges, independently of the selected activity.
    /// A replay with near-identical endpoints is the same stay, including a short
    /// departure tail; adjacent visits and explicit split records remain separate.
    static func automaticStayIntervals(start: Date, end: Date, manuals: [Footprint]) -> [(start: Date, end: Date)] {
        guard end > start else { return [] }
        let overlapping = manuals.filter {
            $0.status == .manual && $0.startTime < end && $0.endTime > start
        }
        if overlapping.contains(where: {
            abs($0.startTime.timeIntervalSince(start)) <= 300 &&
            abs($0.endTime.timeIntervalSince(end)) <= 300
        }) { return [] }

        var intervals = [(start: start, end: end)]
        for manual in overlapping {
            intervals = intervals.flatMap { interval -> [(start: Date, end: Date)] in
                guard manual.startTime < interval.end, manual.endTime > interval.start else { return [interval] }
                var remaining: [(start: Date, end: Date)] = []
                if interval.start < manual.startTime { remaining.append((interval.start, manual.startTime)) }
                if manual.endTime < interval.end { remaining.append((manual.endTime, interval.end)) }
                return remaining
            }
        }
        return intervals
    }

    static func automaticStayIntervals(start: Date, end: Date, context: ModelContext) -> [(start: Date, end: Date)] {
        let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.statusValue == "manual" && $0.startTime < end && $0.endTime > start
        })
        // Fail closed: a failed fetch must not produce an unprotected duplicate.
        guard let manuals = try? context.fetch(descriptor) else { return [] }
        return automaticStayIntervals(start: start, end: end, manuals: manuals)
    }

    func updateActivityType(to newValue: String?, in context: ModelContext) {
        let target: Footprint
        let myID = self.footprintID
        let selfDescriptor = FetchDescriptor<Footprint>(
            predicate: #Predicate<Footprint> { $0.footprintID == myID }
        )
        if let stored = (try? context.fetch(selfDescriptor))?.first {
            target = stored
        } else {
            target = self
            if target.modelContext == nil {
                context.insert(target)
            }
        }

        // 自动把当天相同地点且无活动类型的足迹都改成同样活动。用户选择“无”时只改当前足迹，
        // 并标记为 manual，避免后台习惯识别再次补回活动类型。
        let currentAddress = self.address ?? ""
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: self.startTime)
        if let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) {
            let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
                $0.startTime >= startOfDay && $0.startTime < endOfDay
            })
            
            if let footprints = try? context.fetch(descriptor) {
                for fp in footprints {
                    if fp.footprintID == myID {
                        // 实际在 ModelContext 中被管理的“自己”
                        fp.setManualActivityType(newValue)
                    } else if newValue != nil, fp.status != .manual, fp.status != .ignored,
                              !currentAddress.isEmpty, fp.activityTypeValue == nil, fp.address == currentAddress {
                        // 自动更新同地点且无活动类型的其他足迹
                        fp.activityTypeValue = newValue
                    }
                }
            }
        }
        
        // 最后修改自己的值，防止 UI 绑定的（可能是未被 Context 管理的快照对象）未能及时刷新
        target.setManualActivityType(newValue)
        self.activityTypeValue = newValue
        self.status = .manual
        self.allowsAutomaticDurationExtension = target.allowsAutomaticDurationExtension
        NotificationCenter.default.post(
            name: NSNotification.Name("FootprintDataChanged"), object: nil,
            userInfo: ["date": Calendar.current.startOfDay(for: target.startTime)]
        )
    }
}
