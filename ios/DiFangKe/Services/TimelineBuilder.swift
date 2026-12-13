import Foundation
import CoreLocation
import SwiftData
import MapKit
import Photos

enum FootprintIconDefaults {
    static let map = "mappin"
    static let card = "questionmark.circle.dashed"
    static let mapSnapshotVersion = "footprint-map-pin-v14"
}

// Add TimelineItem enum
enum TimelineItem: Identifiable {
    case footprint(Footprint)
    case transport(Transport)
    
    var id: String {
        switch self {
        case .footprint(let f): return f.footprintID.uuidString
        case .transport(let t): return t.id.uuidString
        }
    }
    
    var startTime: Date {
        switch self {
        case .footprint(let f): return f.startTime
        case .transport(let t): return t.startTime
        }
    }
    
    var endTime: Date {
        switch self {
        case .footprint(let f): return f.endTime
        case .transport(let t): return t.endTime
        }
    }
    
    // Use for UI sorting consistency if needed
    var sortingTime: Date {
        switch self {
        case .footprint(let f): return f.startTime
        case .transport(let t): return t.endTime
        }
    }
    
    var icon: String {
        switch self {
        case .footprint(let f):
            // Note: In a real app, this should resolve the activity type icon
            return f.activityTypeValue ?? FootprintIconDefaults.card
        case .transport(let t):
            return t.currentType.icon
        }
    }
    
    // Helper to resolve icon with activity list
    func getIcon(allActivityTypes: [ActivityType]) -> String {
        switch self {
        case .footprint(let f):
            return f.getActivityType(from: allActivityTypes)?.icon ?? FootprintIconDefaults.card
        case .transport(let t):
            return t.currentType.icon
        }
    }
    
    func getColor(allActivityTypes: [ActivityType]) -> String {
        switch self {
        case .footprint(let f):
            return f.getActivityType(from: allActivityTypes)?.colorHex ?? ""
        case .transport:
            return "#8E8E93"
        }
    }
    
    var isTransport: Bool {
        if case .transport = self { return true }
        return false
    }
    
    var isHighlight: Bool {
        if case .footprint(let f) = self { return f.isHighlight == true }
        return false
    }

    mutating func updateStartTime(_ newStart: Date) {
        switch self {
        case .footprint(let f):
            f.startTime = newStart
        case .transport(let t):
            self = .transport(t.updatingTimes(start: newStart, end: t.endTime))
        }
    }

    mutating func updateEndTime(_ newEnd: Date) {
        switch self {
        case .footprint(let f):
            f.endTime = newEnd
        case .transport(let t):
            self = .transport(t.updatingTimes(start: t.startTime, end: newEnd))
        }
    }
}

// Lite versions for thread-safe background building
struct FootprintLite: Sendable {
    let startTime: Date
    let endTime: Date
    let latitude: Double
    let longitude: Double
    let footprintID: UUID
    let placeID: UUID?
    let address: String?
    let status: FootprintStatus
    let footprintLocations: [CLLocationCoordinate2D]
    let isAddressEditedByHand: Bool
    let date: Date
    let duration: TimeInterval
    let photoAssetIDs: [String]
    let reason: String?
    let isHighlight: Bool?
    let maxDiameter: Double
    let aiAnalyzed: Bool
    let activityTypeValue: String?
    var allowsAutomaticDurationExtension: Bool = false
}

struct PlaceLite: Sendable {
    let placeID: UUID
    let name: String
    let latitude: Double
    let longitude: Double
    let radius: Int
    let isIgnored: Bool
    let isUserDefined: Bool
    let isPriority: Bool
    let address: String?
    let category: String?
}

struct OverrideLite: Sendable {
    let startTime: Date
    let endTime: Date
    let isDeleted: Bool
    let vehicleType: String
    let startLocationOverride: String?
    let endLocationOverride: String?
}

struct ActivityTypeLite: Sendable {
    let id: UUID
    let name: String
    let icon: String
    let colorHex: String
    let sortOrder: Int
}

class TimelineBuilder {
    // MARK: - Lite Conversion Helpers (Non-isolated to be used in background tasks)
    static func convertToFootprintLite(_ fp: Footprint) -> FootprintLite {
        FootprintLite(
            startTime: fp.startTime,
            endTime: fp.endTime,
            latitude: fp.latitude,
            longitude: fp.longitude,
            footprintID: fp.footprintID,
            placeID: fp.placeID,
            address: fp.address,
            status: fp.status,
            footprintLocations: fp.footprintLocations,
            isAddressEditedByHand: fp.isAddressEditedByHand,
            date: fp.date,
            duration: fp.duration,
            photoAssetIDs: fp.photoAssetIDs,
            reason: fp.reason,
            isHighlight: fp.isHighlight,
            maxDiameter: calculateMaxDiameter(fp.footprintLocations.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }), // Added for better merging
            aiAnalyzed: fp.aiAnalyzed,
            activityTypeValue: fp.activityTypeValue,
            allowsAutomaticDurationExtension: fp.allowsAutomaticDurationExtension
        )
    }

    static func convertToPlaceLite(_ p: Place) -> PlaceLite {
        PlaceLite(
            placeID: p.placeID,
            name: p.name,
            latitude: p.latitude,
            longitude: p.longitude,
            radius: Int(p.radius),
            isIgnored: p.isIgnored,
            isUserDefined: p.isUserDefined,
            isPriority: p.isPriority,
            address: p.address,
            category: p.category
        )
    }

    static func convertToOverrideLite(_ o: TransportManualSelection) -> OverrideLite {
        OverrideLite(
            startTime: o.startTime,
            endTime: o.endTime,
            isDeleted: o.isDeleted,
            vehicleType: o.vehicleType,
            startLocationOverride: o.startLocationOverride,
            endLocationOverride: o.endLocationOverride
        )
    }

    /// Cache to prevent UI flickering when switching back to previously viewed dates
    @MainActor static var timelineCache: [Date: [TimelineItem]] = [:]
    
    static func buildTimeline(for date: Date, footprints: [FootprintLite], allRawPoints: [CLLocation], allPlaces: [PlaceLite] = [], overrides: [OverrideLite] = []) -> [TimelineItem] {
        let isRawDataAvailable = allRawPoints.contains { $0.horizontalAccuracy > 0 && $0.horizontalAccuracy < AppConfig.shared.habitAnalysisAccuracyThreshold }
        var items: [TimelineItem] = []
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        let now = Date()
        
        // Calculate the actual end of available data for this day
        let lastRawTimestamp = allRawPoints.last?.timestamp
        let lastFootprintEndTime = footprints.map { $0.endTime }.max()
        let lastOverrideEndTime = overrides.map { $0.endTime }.max()
        let latestDataTime = [lastRawTimestamp, lastFootprintEndTime, lastOverrideEndTime]
            .compactMap { $0 }
            .max()
        
        let dayLimit: Date
        if calendar.isDateInToday(date) {
            dayLimit = min(endOfDay, now)
        } else {
            // 足迹的时间范围要限制在0点到次日0点：对于历史日期，如果存在任何轨迹或记录，则强制补齐到 24:00
            dayLimit = latestDataTime != nil ? endOfDay : startOfDay
        }
        
        let sortedFootprints = footprints
            .sorted { $0.startTime < $1.startTime }
            // 核心逻辑：使用配置调整的时间限制。但如果有照片，则视为原始事实保留且不作为垃圾过滤
            .filter { $0.duration >= AppConfig.shared.stayDurationThreshold || !$0.photoAssetIDs.isEmpty }
        
        // 用户要求：彻底去掉 UI 层的强行合并逻辑，后台生成什么就显示什么。
        // 将原先的 UI-level merging 注释掉/直接使用原始足迹集合。
        let finalizedSortedFootprints: [FootprintLite] = sortedFootprints
        
        var currentTime = startOfDay
        
        // --- Process Footprints and Gaps ---
        for (index, fp) in finalizedSortedFootprints.enumerated() {
            // Gap before current footprint
            if fp.startTime > currentTime {
                let gapPoints = TimelineBuilder.extractPoints(from: allRawPoints, start: currentTime, end: fp.startTime)
                fillGap(from: currentTime, to: fp.startTime, items: &items, gapPoints: gapPoints, sortedFootprints: finalizedSortedFootprints, currentIndex: index, allPlaces: allPlaces, overrides: overrides, isRawDataAvailable: isRawDataAvailable)
            }
            
            if fp.status != .ignored {
                // Add Footprint (Convert back to real Footprint internally if needed, or keep it Lite)
                // For UI, we convert Lite back to temporary Footprint models
                let model = Footprint(
                    footprintID: fp.footprintID,
                    date: fp.date,
                    startTime: fp.startTime,
                    endTime: fp.endTime,
                    footprintLocations: fp.footprintLocations,
                    locationHash: "UI_LITE",
                    duration: fp.duration,
                    reason: fp.reason,
                    status: fp.status,
                    isHighlight: fp.isHighlight,
                    photoAssetIDs: fp.photoAssetIDs,
                    address: fp.address,
                    aiAnalyzed: fp.aiAnalyzed,
                    activityTypeValue: fp.activityTypeValue
                )
                model.allowsAutomaticDurationExtension = fp.allowsAutomaticDurationExtension
                model.placeID = fp.placeID
                model.isAddressEditedByHand = fp.isAddressEditedByHand
                
                // --- 衔接修复：防止足迹与其前面的交通/足迹重叠 ---
                if model.startTime < currentTime {
                    model.startTime = currentTime
                    if model.endTime < model.startTime { model.endTime = model.startTime.addingTimeInterval(AppConfig.shared.minStayDurationCorrection) }
                }
                
                items.append(.footprint(model))
            }
            
            currentTime = max(currentTime, fp.endTime)
        }
        
        // Final gap until now/end of day
        if dayLimit > currentTime {
            let gapPoints = TimelineBuilder.extractPoints(from: allRawPoints, start: currentTime, end: dayLimit)
            fillGap(from: currentTime, to: dayLimit, items: &items, gapPoints: gapPoints, sortedFootprints: finalizedSortedFootprints, currentIndex: finalizedSortedFootprints.count, allPlaces: allPlaces, overrides: overrides, isRawDataAvailable: isRawDataAvailable)
        }
        
        // Post-processing: Resolve overlaps to ensure continuous and non-overlapping timeline
        let resolvedItems = resolveTimelineOverlaps(items)
        
        // Final merge of adjacent stationary items if any were created during resolution
        // 用户要求：彻底去掉 UI 层的强行合并逻辑
        let mergedItems = resolvedItems // mergeAdjacentItems(resolvedItems)
        
        // --- 衔接优化：将交通的起止点名称与坐标对齐到前后足迹 ---
        let alignedItems = alignTransportLocations(mergedItems, allPlaces: allPlaces)
        
        return alignedItems.reversed()
    }

    private static func resolveTimelineOverlaps(_ items: [TimelineItem]) -> [TimelineItem] {
        guard !items.isEmpty else { return [] }
        
        // 首先按开始时间升序排列
        let sorted = items.sorted { $0.startTime < $1.startTime }
        var resolved: [TimelineItem] = []
        
        for i in 0..<sorted.count {
            var current = sorted[i]
            
            if let last = resolved.last {
                // 如果当前项的开始时间早于上一项的结束时间 -> 存在重叠
                if current.startTime < last.endTime {
                    // 足迹优先原则：如果上一项是足迹，当前项起始点推后
                    // 但通常为了保持连续性，直接将起始点对齐到上一项的结束点
                    current.updateStartTime(last.endTime)
                    
                    // 如果对齐后，当前项的持续时间变成了负数或极短，则跳过此项
                    if current.endTime <= current.startTime.addingTimeInterval(AppConfig.shared.tinyStayThreshold) {
                        continue
                    }
                }
            }
            resolved.append(current)
        }
        
        return resolved
    }

    /// 核心优化：遍历时间轴，将所有交通段的起点设置为上一个足迹点，终点设置为下一个足迹点
    static func alignTransportLocations(_ items: [TimelineItem], allPlaces: [PlaceLite]) -> [TimelineItem] {
        var result = items
        for i in 0..<result.count {
            guard case .transport(let t) = result[i] else { continue }
            
            var updatedT = t
            
            // 向前寻找最近的足迹点作为起点
            var prevFp: Footprint?
            for j in (0..<i).reversed() {
                if case .footprint(let fp) = result[j] {
                    // 核心修复：只有时间上足够接近，才认为是衔接关系
                    // 避免中间的足迹被删除后，前后的交通直接对跳衔接
                    if abs(t.startTime.timeIntervalSince(fp.endTime)) < AppConfig.shared.transportAlignmentThreshold {
                        prevFp = fp
                    }
                    break
                }
            }
            
            if let fp = prevFp,
               t.points.first.map({ endpoint in
                   shouldAttachTransportEndpoint(
                       pathEndpoint: CodableCoordinate(lat: endpoint.latitude, lon: endpoint.longitude),
                       footprint: CodableCoordinate(lat: fp.latitude, lon: fp.longitude)
                   )
               }) ?? true {
                // 优先使用地点名称，其次是足迹自身的地址
                let matchedPlace = allPlaces.first(where: { $0.placeID == fp.placeID && $0.isUserDefined })
                let startName = matchedPlace?.name ?? fp.address ?? "未知地点"
                updatedT = updatedT.updatingStart(startName)
                
                // 强制对齐坐标
                var newPoints = updatedT.points
                var newPathPoints = updatedT.pathPoints
                let startCoord = CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
                let startTimestamp = fp.endTime
                if newPoints.isEmpty {
                    newPoints = [startCoord]
                    newPathPoints = [TransportPathPoint(coordinate: startCoord, timestamp: startTimestamp, isSyntheticPadding: true)]
                } else {
                    newPoints[0] = startCoord
                    if !newPathPoints.isEmpty {
                        newPathPoints[0] = TransportPathPoint(coordinate: startCoord, timestamp: newPathPoints[0].timestamp ?? startTimestamp, isSyntheticPadding: true)
                    }
                }
                updatedT = updatedT.updatingPoints(newPoints, newPathPoints: newPathPoints)
            }
            
            // 向后寻找最近的足迹点作为终点
            var nextFp: Footprint?
            for j in (i+1)..<result.count {
                if case .footprint(let fp) = result[j] {
                    // 核心修复：只有时间上足够接近，才认为是衔接关系
                    if abs(fp.startTime.timeIntervalSince(t.endTime)) < AppConfig.shared.transportAlignmentThreshold {
                        nextFp = fp
                    }
                    break
                }
            }
            
            if let fp = nextFp,
               updatedT.points.last.map({ endpoint in
                   shouldAttachTransportEndpoint(
                       pathEndpoint: CodableCoordinate(lat: endpoint.latitude, lon: endpoint.longitude),
                       footprint: CodableCoordinate(lat: fp.latitude, lon: fp.longitude)
                   )
               }) ?? true {
                // 优先使用地点名称，其次是足迹自身的地址
                let matchedPlace = allPlaces.first(where: { $0.placeID == fp.placeID && $0.isUserDefined })
                let endName = matchedPlace?.name ?? fp.address ?? "未知地点"
                updatedT = updatedT.updatingEnd(endName)
                
                // 强制对齐坐标
                var newPoints = updatedT.points
                var newPathPoints = updatedT.pathPoints
                let endCoord = CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
                let endTimestamp = fp.startTime
                if newPoints.isEmpty {
                    newPoints.append(endCoord)
                    newPathPoints.append(TransportPathPoint(coordinate: endCoord, timestamp: endTimestamp, isSyntheticPadding: true))
                } else if newPoints.count == 1 {
                    newPoints.append(endCoord)
                    newPathPoints.append(TransportPathPoint(coordinate: endCoord, timestamp: endTimestamp, isSyntheticPadding: true))
                } else {
                    newPoints[newPoints.count - 1] = endCoord
                    if !newPathPoints.isEmpty {
                        newPathPoints[newPathPoints.count - 1] = TransportPathPoint(coordinate: endCoord, timestamp: newPathPoints[newPathPoints.count - 1].timestamp ?? endTimestamp, isSyntheticPadding: true)
                    }
                }
                updatedT = updatedT.updatingPoints(newPoints, newPathPoints: newPathPoints)
            }
            
            result[i] = .transport(updatedT)
        }
        return result
    }

    private static func shouldPerformUiMerge(_ f1: FootprintLite, _ f2: FootprintLite) -> Bool {
        guard f1.status != .manual, f2.status != .manual else { return false }
        return checkMergeCondition(
            start1: f1.startTime, end1: f1.endTime, lat1: f1.latitude, lon1: f1.longitude, addr1: f1.address, place1: f1.placeID, activity1: f1.activityTypeValue,
            start2: f2.startTime, end2: f2.endTime, lat2: f2.latitude, lon2: f2.longitude, addr2: f2.address, place2: f2.placeID, activity2: f2.activityTypeValue
        )
    }

    private static func shouldPerformUiMerge(_ f1: Footprint, _ f2: Footprint) -> Bool {
        guard f1.status != .manual, f2.status != .manual else { return false }
        return checkMergeCondition(
            start1: f1.startTime, end1: f1.endTime, lat1: f1.latitude, lon1: f1.longitude, addr1: f1.address, place1: f1.placeID, activity1: f1.activityTypeValue,
            start2: f2.startTime, end2: f2.endTime, lat2: f2.latitude, lon2: f2.longitude, addr2: f2.address, place2: f2.placeID, activity2: f2.activityTypeValue
        )
    }

    private static func checkMergeCondition(
        start1: Date, end1: Date, lat1: Double, lon1: Double, addr1: String?, place1: UUID?, activity1: String?,
        start2: Date, end2: Date, lat2: Double, lon2: Double, addr2: String?, place2: UUID?, activity2: String?
    ) -> Bool {
        // 1. 时间间隔检查
        if start2.timeIntervalSince(end1) > AppConfig.shared.stayMergeGapThreshold { return false }
        
        // 2. 核心合并逻辑：如果有相同的 PlaceID，且活动类型一致，则无视距离和地址强制合并
        if let p1 = place1, let p2 = place2, p1 == p2 && activity1 == activity2 { return true }
        
        // 3. 距离与地址检查
        let loc1 = CLLocation(latitude: lat1, longitude: lon1)
        let loc2 = CLLocation(latitude: lat2, longitude: lon2)
        let distance = loc1.distance(from: loc2)
        
        // 核心优化：如果距离非常近（小于合并阈值），即使地址文字有细微差别（比如门牌号变了），只要活动类型一致，就认为是在同一个地方
        if distance < AppConfig.shared.mergeDistanceThreshold && activity1 == activity2 {
            return true
        }
        
        // 4. 降级逻辑：如果距离略远但地址完全一致，也可以合并，但距离不能超过 stayDistanceThreshold * 0.6 (约120米)
        if distance < AppConfig.shared.stayDistanceThreshold * 0.6 && addr1 == addr2 && activity1 == activity2 {
            return true
        }
        
        return false
    }

    private static func mergeAdjacentItems(_ items: [TimelineItem]) -> [TimelineItem] {
        var merged: [TimelineItem] = []
        for item in items {
            if let last = merged.last {
                switch (last, item) {
                case (.footprint(let f1), .footprint(let f2)):
                    guard f1.status != .manual, f2.status != .manual else {
                        merged.append(item)
                        continue
                    }
                    let loc1 = CLLocation(latitude: f1.latitude, longitude: f1.longitude)
                    let loc2 = CLLocation(latitude: f2.latitude, longitude: f2.longitude)
                    let isSamePlace = (f1.placeID != nil && f1.placeID == f2.placeID)
                    
                    if isSamePlace || loc1.distance(from: loc2) < AppConfig.shared.mergeDistanceThreshold {
                        let combined = Footprint(
                            date: f1.date,
                            startTime: f1.startTime,
                            endTime: max(f1.endTime, f2.endTime),
                            footprintLocations: f1.footprintLocations + f2.footprintLocations,
                            locationHash: "UI_MERGE_FINAL",
                            duration: max(f1.endTime, f2.endTime).timeIntervalSince(f1.startTime),
                            status: (f1.status == .confirmed || f2.status == .confirmed) ? .confirmed : f1.status,
                            address: (f1.placeID != nil || f1.isAddressEditedByHand) ? f1.address : ((f2.placeID != nil || f2.isAddressEditedByHand) ? f2.address : f1.address),
                            activityTypeValue: (f1.status == .manual && f1.activityTypeValue == nil) || (f2.status == .manual && f2.activityTypeValue == nil) ? nil : (f1.activityTypeValue ?? f2.activityTypeValue)
                        )
                        combined.isAddressEditedByHand = f1.isAddressEditedByHand || f2.isAddressEditedByHand
                        combined.placeID = f1.placeID ?? f2.placeID
                        merged[merged.count - 1] = .footprint(combined)
                    } else {
                        merged.append(item)
                    }
                default:
                    merged.append(item)
                }
            } else {
                merged.append(item)
            }
        }
        return merged
    }
    
    private static func fillGap(from start: Date, to end: Date, items: inout [TimelineItem], gapPoints: [CLLocation], sortedFootprints: [FootprintLite], currentIndex: Int, allPlaces: [PlaceLite], overrides: [OverrideLite], isRawDataAvailable: Bool) {
        let duration = end.timeIntervalSince(start)
        guard duration > 60 else { return } // Ignore gaps < 1 min
        
        if gapPoints.isEmpty {
            let isToday = Calendar.current.isDateInToday(start)
            // 核心防护：如果是历史日期且没有原始轨迹，不执行任何自动填充逻辑，保持真实空白
            guard isRawDataAvailable || isToday else { return }
            
            // Check for "Phantom Transports"
            handlePhantomTransports(from: start, to: end, items: &items, sortedFootprints: sortedFootprints, currentIndex: currentIndex, allPlaces: allPlaces, overrides: overrides)
            
            // 如果处理完“虚空交通”后，这段时间依然有幅空白，则执行强制桥接
            let lastItemEnd = items.last?.endTime ?? start
            if end.timeIntervalSince(lastItemEnd) > AppConfig.shared.stayDurationThreshold && !isOverrideDeleted(start: lastItemEnd, end: end, overrides: overrides) {
                bridgeDataGap(from: lastItemEnd, to: end, items: &items, sortedFootprints: sortedFootprints, currentIndex: currentIndex, allPlaces: allPlaces, isRawDataAvailable: isRawDataAvailable)
            }
            return
        }
        
        let transports = extractTransports(gapPoints)
        let isTodayView = Calendar.current.isDateInToday(start)
        let now = Date()

        var lastProcessedTime = start
        
        if !transports.isEmpty {
            for i in 0..<transports.count {
                var t = transports[i]
                
                // --- 核心修复：确保交通与前序项衔接 ---
                let gapBefore = t.startTime.timeIntervalSince(lastProcessedTime)
                if gapBefore >= AppConfig.shared.stayDurationThreshold {
                    let preStayCount = items.count
                    addStationaryStay(from: lastProcessedTime, to: t.startTime, gapPoints: gapPoints, items: &items, allPlaces: allPlaces)
                    
                    if items.count == preStayCount && !isOverrideDeleted(start: lastProcessedTime, end: t.startTime, overrides: overrides) {
                        // 尝试合成为长途交通（如无点飞机/高铁）
                        let subPoints = extractPoints(from: gapPoints, start: lastProcessedTime, end: t.startTime)
                        let filteredSubPoints = subPoints.filter { $0.horizontalAccuracy > 0 && $0.horizontalAccuracy < AppConfig.shared.habitAnalysisAccuracyThreshold }
                        
                        var l1: CLLocationCoordinate2D? = filteredSubPoints.first?.coordinate
                        if l1 == nil {
                            if let lastItem = items.last {
                                switch lastItem {
                                case .footprint(let fp): l1 = fp.footprintLocations.first
                                case .transport(let tr): l1 = tr.points.last
                                }
                            } else if currentIndex > 0 {
                                let fp = sortedFootprints[currentIndex - 1]
                                l1 = CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
                            }
                        }
                        
                        let l2: CLLocationCoordinate2D? = filteredSubPoints.last?.coordinate ?? t.points.first
                        
                        var handled = false
                        if let l1 = l1, let l2 = l2 {
                            let dist = CLLocation(latitude: l1.latitude, longitude: l1.longitude).distance(from: CLLocation(latitude: l2.latitude, longitude: l2.longitude))
                            let gapDuration = t.startTime.timeIntervalSince(lastProcessedTime)
                            if dist > max(AppConfig.shared.transportMinDistanceThreshold, AppConfig.shared.mergeDistanceThreshold)
                                && gapDuration >= AppConfig.shared.transportMinDurationThreshold {
                                addSynthesizedTransport(from: lastProcessedTime, to: t.startTime, l1: l1, l2: l2, items: &items)
                                handled = true
                            }
                        }
                        
                        if !handled {
                            addStationaryStay(from: lastProcessedTime, to: t.startTime, gapPoints: gapPoints, items: &items, allPlaces: allPlaces, ignoreDiameter: true, forceAdd: true)
                        }
                    }
                } else if gapBefore != 0 {
                    // 如果间隙很小，直接修正交通起点以保持衔接
                    t = t.updatingTimes(start: lastProcessedTime, end: t.endTime)
                }
                
                let startCoord = t.points.first
                let endCoord = t.points.last
                
                if i == 0 && currentIndex > 0 {
                    let prevFp = sortedFootprints[currentIndex-1]
                    let fpLoc = CLLocation(latitude: prevFp.latitude, longitude: prevFp.longitude)
                    if let startCoord = startCoord, CLLocation(latitude: startCoord.latitude, longitude: startCoord.longitude).distance(from: fpLoc) < 150 {
                        t = t.updatingStart(getLocationName(for: prevFp, allPlaces: allPlaces))
                    }
                } 
                
                if t.startLocation == "起点", let startCoord = startCoord {
                    if let place = getPlaceForCoordinate(startCoord, allPlaces: allPlaces) {
                        t = t.updatingStart(place.name)
                    }
                }
                
                if i == transports.count - 1 && currentIndex < sortedFootprints.count {
                    let nextFp = sortedFootprints[currentIndex]
                    let fpLoc = CLLocation(latitude: nextFp.latitude, longitude: nextFp.longitude)
                    if let endCoord = endCoord, CLLocation(latitude: endCoord.latitude, longitude: endCoord.longitude).distance(from: fpLoc) < 150 {
                        t = t.updatingEnd(getLocationName(for: nextFp, allPlaces: allPlaces))
                    }
                }
                
                if t.endLocation == "终点", let endCoord = endCoord {
                    if let place = getPlaceForCoordinate(endCoord, allPlaces: allPlaces) {
                        t = t.updatingEnd(place.name)
                    }
                }

                if t.startLocation == "起点" { t = t.updatingStart("正在获取位置...") }
                if t.endLocation == "终点" { t = t.updatingEnd("正在获取位置...") }

                if let ft = applyTransportOverrides(t, overrides: overrides) {
                    items.append(.transport(ft))
                    lastProcessedTime = ft.endTime
                }
            }
            
            // --- 核心修复：处理交通末尾与下一个足迹的衔接
            let isOngoing = isTodayView && end >= now.addingTimeInterval(-AppConfig.shared.ongoingStayGracePeriod)
            if !isOngoing && end.timeIntervalSince(lastProcessedTime) > 0 {
                let preStayCount = items.count
                addStationaryStay(from: lastProcessedTime, to: end, gapPoints: gapPoints, items: &items, allPlaces: allPlaces)
                if items.count == preStayCount {
                    let subPoints = extractPoints(from: gapPoints, start: lastProcessedTime, end: end)
                    let filteredSubPoints = subPoints.filter { $0.horizontalAccuracy > 0 && $0.horizontalAccuracy < AppConfig.shared.habitAnalysisAccuracyThreshold }
                    
                    var l1: CLLocationCoordinate2D? = filteredSubPoints.first?.coordinate
                    if l1 == nil {
                        if let lastItem = items.last {
                            switch lastItem {
                            case .footprint(let fp): l1 = fp.footprintLocations.first
                            case .transport(let tr): l1 = tr.points.last
                            }
                        }
                    }
                    
                    var l2: CLLocationCoordinate2D? = filteredSubPoints.last?.coordinate
                    if l2 == nil {
                        if currentIndex < sortedFootprints.count {
                            let fp = sortedFootprints[currentIndex]
                            l2 = CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
                        }
                    }
                    
                    var handled = false
                    if let l1 = l1, let l2 = l2 {
                        let dist = CLLocation(latitude: l1.latitude, longitude: l1.longitude).distance(from: CLLocation(latitude: l2.latitude, longitude: l2.longitude))
                        let gapDuration = end.timeIntervalSince(lastProcessedTime)
                        if dist > max(AppConfig.shared.transportMinDistanceThreshold, AppConfig.shared.mergeDistanceThreshold)
                            && gapDuration >= AppConfig.shared.transportMinDurationThreshold {
                            addSynthesizedTransport(from: lastProcessedTime, to: end, l1: l1, l2: l2, items: &items)
                            handled = true
                        }
                    }
                    
                    if !handled {
                        addStationaryStay(from: lastProcessedTime, to: end, gapPoints: gapPoints, items: &items, allPlaces: allPlaces, ignoreDiameter: true, forceAdd: true)
                    }
                }
            }
        } else {
            // No transports: fill the whole gap as a stay
            // --- 增强修复：如果虽然没识别出交通，但位移跨度很大，不应将其作为 Stay 填补，
            // 否则会造成前后的足迹被错误合并。此时应合成一段虚线交通。
            // 使用精度过滤后的点计算直径，防止 GPS 噪点干扰
            let filteredGapPoints = gapPoints.filter { $0.horizontalAccuracy > 0 && $0.horizontalAccuracy < AppConfig.shared.habitAnalysisAccuracyThreshold }
            let diameter = calculateMaxDiameter(filteredGapPoints)
            if diameter > max(AppConfig.shared.transportMinDistanceThreshold, AppConfig.shared.mergeDistanceThreshold) {
                if let startCoord = filteredGapPoints.first?.coordinate, let endCoord = filteredGapPoints.last?.coordinate {
                    addSynthesizedTransport(from: start, to: end, l1: startCoord, l2: endCoord, items: &items)
                }
            } else {
                addStationaryStay(from: lastProcessedTime, to: end, gapPoints: gapPoints, items: &items, allPlaces: allPlaces, forceAdd: true)
            }
        }
    }

    /// 当完全没有原始轨迹点时，根据位置变化逻辑桥接空白
    private static func bridgeDataGap(from start: Date, to end: Date, items: inout [TimelineItem], sortedFootprints: [FootprintLite], currentIndex: Int, allPlaces: [PlaceLite], isRawDataAvailable: Bool) {
        let duration = end.timeIntervalSince(start)
        let isToday = Calendar.current.isDateInToday(start)
        
        // 核心修复：如果是历史日期且完全没有原始轨迹点，则不应执行自动桥接（防止产生虚假记录）
        guard isRawDataAvailable || isToday else { return }
        
        // 只要时间超过交通门槛（通常为 60s），且有位移，就应考虑桥接
        guard duration >= AppConfig.shared.transportMinDurationThreshold else { return }
        
        let loc1: CLLocation? = {
            if currentIndex > 0 {
                let fp = sortedFootprints[currentIndex - 1]
                return CLLocation(latitude: fp.latitude, longitude: fp.longitude)
            }
            return nil
        }()
        
        let loc2: CLLocation? = {
            if currentIndex < sortedFootprints.count {
                let fp = sortedFootprints[currentIndex]
                return CLLocation(latitude: fp.latitude, longitude: fp.longitude)
            }
            return nil
        }()
        
        if let l1 = loc1, let l2 = loc2 {
            let distance = l1.distance(from: l2)
            if distance < AppConfig.shared.gapFillingMaxDistance {
                // 距离相近，认为是原地停留
                addStationaryStay(from: start, to: end, gapPoints: [], items: &items, allPlaces: allPlaces, coordinateOverride: l1.coordinate)
            } else if isRawDataAvailable {
                // 距离较远，且完全无点，合成一段虚线交通
                addSynthesizedTransport(from: start, to: end, l1: l1.coordinate, l2: l2.coordinate, items: &items)
            }
        } else if let l1 = loc1 {
            // 核心修复：如果是只有起点（由于是最后一段且后面没点）
            // 补全到当日结束（或实时状态）的停留
            addStationaryStay(from: start, to: end, gapPoints: [], items: &items, allPlaces: allPlaces, coordinateOverride: l1.coordinate)
        } else if let l2 = loc2 {
            // 核心修复：只有终点（由于是开头的一段且前面没点）
            // 补全从 0 点出发的停留
            addStationaryStay(from: start, to: end, gapPoints: [], items: &items, allPlaces: allPlaces, coordinateOverride: l2.coordinate)
        }
    }

    private static func addSynthesizedTransport(from start: Date, to end: Date, l1: CLLocationCoordinate2D, l2: CLLocationCoordinate2D, items: inout [TimelineItem]) {
        let loc1 = CLLocation(latitude: l1.latitude, longitude: l1.longitude)
        let loc2 = CLLocation(latitude: l2.latitude, longitude: l2.longitude)
        let distance = loc1.distance(from: loc2)
        let duration = end.timeIntervalSince(start)
        let speed = distance / max(1, duration)
        
        let t = Transport(
            startTime: start,
            endTime: end,
            startLocation: "接续起点",
            endLocation: "接续终点",
            type: TransportType.from(speed: speed, duration: duration, distanceMeters: distance, pointCount: 2),
            distance: distance,
            averageSpeed: speed,
            points: [l1, l2],
            // This route bridges a period with no raw location samples.  Keep
            // that provenance on both endpoints so the map never presents the
            // inferred straight connection as an observed solid route.
            pathPoints: [
                TransportPathPoint(coordinate: l1, timestamp: start, isSyntheticPadding: true),
                TransportPathPoint(coordinate: l2, timestamp: end, isSyntheticPadding: true)
            ]
        )
        items.append(.transport(t))
    }

    /// Handles overrides that exist for a period where raw trajectory data is missing.
    private static func handlePhantomTransports(from start: Date, to end: Date, items: inout [TimelineItem], sortedFootprints: [FootprintLite], currentIndex: Int, allPlaces: [PlaceLite], overrides: [OverrideLite]) {
        // Find overrides where the midpoint falls within our gap
        let rangeOverrides = overrides.filter { ov in
            if ov.isDeleted { return false }
            let mid = ov.startTime.addingTimeInterval(ov.endTime.timeIntervalSince(ov.startTime) / 2)
            return mid >= start && mid <= end
        }
        
        for ov in rangeOverrides {
            // Synthesize basics
            var path: [CLLocationCoordinate2D] = []
            var dist: Double = 0
            
            // Try to connect the previous and next footprints for a map line
            if currentIndex > 0 && currentIndex < sortedFootprints.count {
                let prev = sortedFootprints[currentIndex - 1]
                let next = sortedFootprints[currentIndex]
                path = [
                    CLLocationCoordinate2D(latitude: prev.latitude, longitude: prev.longitude),
                    CLLocationCoordinate2D(latitude: next.latitude, longitude: next.longitude)
                ]
                dist = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                         .distance(from: CLLocation(latitude: next.latitude, longitude: next.longitude))
            } else if currentIndex > 0 {
                let prev = sortedFootprints[currentIndex - 1]
                path = [CLLocationCoordinate2D(latitude: prev.latitude, longitude: prev.longitude)]
            } else if currentIndex < sortedFootprints.count {
                let next = sortedFootprints[currentIndex]
                path = [CLLocationCoordinate2D(latitude: next.latitude, longitude: next.longitude)]
            }
            
            let type = TransportType(rawValue: ov.vehicleType) ?? .car
            let t = Transport(
                startTime: ov.startTime,
                endTime: ov.endTime,
                startLocation: ov.startLocationOverride ?? "正在同步轨迹...",
                endLocation: ov.endLocationOverride ?? "正在同步轨迹...",
                type: type,
                distance: dist,
                averageSpeed: dist / max(1, ov.endTime.timeIntervalSince(ov.startTime)),
                points: path,
                manualType: type
            )
            items.append(.transport(t))
        }
    }

    private static func addStationaryStay(from start: Date, to end: Date, gapPoints: [CLLocation], items: inout [TimelineItem], allPlaces: [PlaceLite], coordinateOverride: CLLocationCoordinate2D? = nil, ignoreDiameter: Bool = false, forceAdd: Bool = false) {
        let duration = end.timeIntervalSince(start)
        if !forceAdd {
            guard duration >= AppConfig.shared.stayDurationThreshold else { return } // 使用配置的停留时长门槛
        }
        
        let subPoints = extractPoints(from: gapPoints, start: start, end: end)
        if subPoints.isEmpty && coordinateOverride == nil { return }
        
        if !ignoreDiameter && !subPoints.isEmpty {
            // --- 核心修复：增加最大跨度校验 ---
            // 为了对抗“大漂移”，采用鲁棒直径算法（忽略 10% 的离群点）
            let filteredSubPoints = subPoints.filter { $0.horizontalAccuracy > 0 && $0.horizontalAccuracy < 800 }
            let pointsForDiameter = filteredSubPoints.isEmpty ? subPoints : filteredSubPoints
            
            // 鲁棒直径比原始 bounding box 更有韧性
            let diameter = calculateRobustDiameter(pointsForDiameter)
            
            // 针对长时间停留（如 3 小时），漂移量可能非常大，因此阶梯式大幅增加阈值
            let threshold: Double = duration > 10800 ? 1500 : (duration > 3600 ? 1000 : (duration > 900 ? 500 : 250))
            
            if diameter > threshold { return }
        }
        
        // Use the geometric centroid as representative location
        let midpoint = coordinateOverride ?? {
            if subPoints.isEmpty { return CLLocationCoordinate2D(latitude: 0, longitude: 0) }
            let avgLat = subPoints.map { $0.coordinate.latitude }.reduce(0, +) / Double(subPoints.count)
            let avgLon = subPoints.map { $0.coordinate.longitude }.reduce(0, +) / Double(subPoints.count)
            return CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon)
        }()
        
        // Sample points to avoid too much data in Memory (for UI only)
        let sampledLocations = subPoints.enumerated()
            .filter { $0.offset % max(1, subPoints.count/20) == 0 }
            .map { $0.element.coordinate }
        
        let fp = Footprint(
            date: start,
            startTime: start,
            endTime: end,
            footprintLocations: sampledLocations.isEmpty ? [midpoint] : sampledLocations,
            locationHash: "GAP_STAY_\(Int(start.timeIntervalSince1970))",
            duration: duration,
            status: .candidate
        )
        
        if let place = getPlaceForCoordinate(midpoint, allPlaces: allPlaces) {
            fp.placeID = place.placeID
            fp.address = place.name
        }
        
        items.append(.footprint(fp))
    }

    
    /// 检查指定时间范围内是否存在用户手动删除的记录（Overrides）
    private static func isOverrideDeleted(start: Date, end: Date, overrides: [OverrideLite]) -> Bool {
        return overrides.contains { ov in
            guard ov.isDeleted else { return false }
            let intersectStart = max(start, ov.startTime)
            let intersectEnd = min(end, ov.endTime)
            let intersectDuration = intersectEnd.timeIntervalSince(intersectStart)
            if intersectDuration > 0 {
                let minDuration = min(end.timeIntervalSince(start), ov.endTime.timeIntervalSince(ov.startTime))
                return intersectDuration >= minDuration * 0.3
            }
            return false
        }
    }

    private static func applyTransportOverrides(_ t: Transport, overrides: [OverrideLite]) -> Transport? {
        if let override = overrides.first(where: { ov in
            let intersectStart = max(t.startTime, ov.startTime)
            let intersectEnd = min(t.endTime, ov.endTime)
            let intersectDuration = intersectEnd.timeIntervalSince(intersectStart)
            
            if intersectDuration > 0 {
                let minDuration = min(t.duration, ov.endTime.timeIntervalSince(ov.startTime))
                if intersectDuration >= minDuration * 0.3 { return true }
            }
            let midTime = t.startTime.addingTimeInterval(t.duration / 2)
            return (midTime >= ov.startTime.addingTimeInterval(-AppConfig.shared.ongoingStayGracePeriod) && midTime <= ov.endTime.addingTimeInterval(AppConfig.shared.ongoingStayGracePeriod))
        }) {
            if override.isDeleted { return nil }
            var updated = t
            if let type = TransportType(rawValue: override.vehicleType) { updated.manualType = type }
            if let startOverride = override.startLocationOverride { updated = updated.updatingStart(startOverride) }
            if let endOverride = override.endLocationOverride { updated = updated.updatingEnd(endOverride) }
            return updated
        }
        return t
    }
    
    private static func getLocationName(for footprint: FootprintLite, allPlaces: [PlaceLite]) -> String {
        let matchedPlace = allPlaces.first(where: { place in
            (place.placeID == footprint.placeID && place.isUserDefined) ||
            (place.isUserDefined && !footprint.isAddressEditedByHand && (place.name == footprint.address || place.address == footprint.address))
        })
        let displayText = matchedPlace?.name ?? footprint.address ?? "未知地点"
        return displayText
    }
    
    static func getPlaceForCoordinate(_ coordinate: CLLocationCoordinate2D, allPlaces: [PlaceLite]) -> PlaceLite? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        struct Match { let place: PlaceLite; let distance: Double }
        
        // 分两波匹配，第一波只看重要地点，且半径门槛稍微宽松一点以对抗 GPS 漂移
        let importantMatches: [Match] = allPlaces.compactMap { place in
            guard place.isUserDefined && !place.isIgnored else { return nil }
            let d = location.distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude))
            // 重要地点：只要在半径 + 150m 漂移补偿范围内就算
            if d <= Double(place.radius) + 150.0 { return Match(place: place, distance: d) }
            return nil
        }.sorted { $0.distance < $1.distance }
        
        if let bestImportant = importantMatches.first {
            return bestImportant.place
        }
        
        // 如果没有重要地点，再看普通地点，半径门槛从严 (radius + 50m)
        let otherMatches: [Match] = allPlaces.compactMap { place in
            guard !place.isUserDefined && !place.isIgnored else { return nil }
            let d = location.distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude))
            if d <= Double(place.radius) + 50.0 { return Match(place: place, distance: d) }
            return nil
        }.sorted { $0.distance < $1.distance }
        
        return otherMatches.first?.place
    }
    
    private static func extractTransports(_ points: [CLLocation]) -> [Transport] {
        // 先对原始点进行初步过滤，剔除精度极差（>300m）的噪点，避免大幅拉伸段跨度
        let filteredPoints = points.filter { $0.horizontalAccuracy > 0 && $0.horizontalAccuracy < AppConfig.shared.habitAnalysisAccuracyThreshold }
        guard filteredPoints.count >= 2 else { return [] }
        
        var transports: [Transport] = []
        var currentPoints: [CLLocation] = [filteredPoints[0]]
        var currentSegmentType: TransportType? = nil
        
        for i in 1..<filteredPoints.count {
            let p = filteredPoints[i]
            let prevP = filteredPoints[i-1]
            let timeGap = p.timestamp.timeIntervalSince(prevP.timestamp)
            
            // 只要时间点间隔超过配置的打断门槛，强行打断，进入下一段判断
            // 提高门槛是为了应对后台定位点变稀疏的情况，避免长距离移动被切碎抛弃
            if timeGap > AppConfig.shared.transportGapBreakThreshold {
                if let transport = finalizeTransport(currentPoints) { transports.append(transport) }
                currentPoints = [p]; currentSegmentType = nil; continue
            }

            // --- 增强：出发点静止识别 ---
            // 如果已经在当前段累积了一定时间，且之前一直处于静止状态，而当前点突然拉开了距离
            if currentPoints.count >= 2 {
                let segmentDuration = p.timestamp.timeIntervalSince(currentPoints.first!.timestamp)
                if segmentDuration > AppConfig.shared.transportDetectionSegmentDuration {
                    let diameter = calculateMaxDiameter(currentPoints)
                    let distFromStart = p.distance(from: currentPoints.first!)

                    // 允许更紧凑的停留范围和更短的跳出距离
                    if diameter < AppConfig.shared.stationaryDiameterThreshold && distFromStart > AppConfig.shared.stayExitDistanceThreshold {
                        if let transport = finalizeTransport(currentPoints) { transports.append(transport) }
                        // 只沿用上一点的坐标作为锚点，不沿用它的旧时间，避免长停留后起点时间被拉得过早
                        let anchoredStart = locationWithTimestamp(from: prevP, timestamp: p.timestamp)
                        currentPoints = [anchoredStart, p]; currentSegmentType = nil; continue
                    }
                }
            }

            // --- 增强：中途或终点静止识别 ---
            if currentPoints.count > 8 && i % 5 == 0 {
                let recentWindow = Array(currentPoints[max(0, currentPoints.count-20)...(currentPoints.count-1)])
                let windowDuration = p.timestamp.timeIntervalSince(recentWindow.first!.timestamp)
                if windowDuration > AppConfig.shared.stationaryDetectionDurationThreshold {
                    let diameter = calculateMaxDiameter(recentWindow + [p])
                    if diameter < AppConfig.shared.stationaryDetectionMaxDiameter { // 静止半径进一步收紧
                        if let transport = finalizeTransport(currentPoints) { transports.append(transport) }
                        // 将触发点 p 保留在下一段的起点
                        currentPoints = [p]; currentSegmentType = nil; continue
                    }
                }
            }
            
            if currentPoints.count >= 8 && i % 3 == 0 {
                if currentSegmentType == nil {
                    let d = calculateDistance(currentPoints)
                    let t = currentPoints.last!.timestamp.timeIntervalSince(currentPoints.first!.timestamp)
                    currentSegmentType = TransportType.from(speed: t > 0 ? d / t : 0, duration: t, distanceMeters: d, pointCount: currentPoints.count)
                }
                let window = Array(filteredPoints[max(0, i-10)...i])
                if window.count >= 6 {
                    let wd = calculateDistance(window)
                    let wt = window.last!.timestamp.timeIntervalSince(window.first!.timestamp)
                    let wType = TransportType.from(speed: wt > 0 ? wd / wt : 0, duration: wt, distanceMeters: wd, pointCount: window.count)
                    if let segType = currentSegmentType, isSignificantTypeChange(from: segType, to: wType) && wt > AppConfig.shared.transportTypeChangeDurationThreshold {
                        if let transport = finalizeTransport(currentPoints) { transports.append(transport) }
                        // 类型切换时同样只借用坐标，不继承旧时间
                        let anchoredStart = locationWithTimestamp(from: prevP, timestamp: p.timestamp)
                        currentPoints = [anchoredStart, p]; currentSegmentType = nil; continue
                    }
                }
            }
            currentPoints.append(p)
        }
        if let transport = finalizeTransport(currentPoints) { transports.append(transport) }
        let merged = mergeTransports(transports)
        
        // 最终过滤：等所有短小的交通记录尽可能合并成大段后，再把由于信号漂移产生的，且无法被融合的独立“毛刺”交通彻底剔除
        return merged.filter { meetsTransportMinimums(distance: $0.distance, duration: $0.duration) }
    }

    static func meetsTransportMinimums(distance: Double, duration: TimeInterval) -> Bool {
        distance >= AppConfig.shared.transportMinDistanceThreshold &&
            duration >= AppConfig.shared.transportMinDurationThreshold
    }

    static func meetsTransportSpan(_ diameter: Double) -> Bool {
        diameter >= AppConfig.shared.transportMinDistanceThreshold
    }

    private static func isSignificantTypeChange(from t1: TransportType, to t2: TransportType) -> Bool {
        func category(of type: TransportType) -> Int {
            switch type {
            case .slow, .running: return 1
            case .bicycle: return 2
            case .ebike, .motorcycle: return 3
            case .car, .bus, .subway: return 4
            case .train: return 5
            case .airplane: return 6
            case .ship: return 7
            }
        }
        return category(of: t1) != category(of: t2)
    }

    /// 复制一个点的空间信息，并将时间锚到新时刻，用于“只取地点不取时间”的交通起点修正
    static func locationWithTimestamp(from point: CLLocation, timestamp: Date) -> CLLocation {
        CLLocation(
            coordinate: point.coordinate,
            altitude: point.altitude,
            horizontalAccuracy: point.horizontalAccuracy,
            verticalAccuracy: point.verticalAccuracy,
            course: point.course,
            speed: point.speed,
            timestamp: timestamp
        )
    }
    
    private static func finalizeTransport(_ points: [CLLocation]) -> Transport? {
        let distance = calculateDistance(points)
        if points.count < 3 && distance < AppConfig.shared.transportFinalizeMinDistance { return nil }
        guard points.count >= 2 else { return nil }
        
        let startLoc = points.first!
        let endLoc = points.last!
        let start = startLoc.timestamp
        let end = endLoc.timestamp
        let duration = end.timeIntervalSince(start)
        
        // --- 核心增强：路径鲁棒性校验 (Ratio Check) ---
        let displacement = endLoc.distance(from: startLoc)
        let ratio = displacement > 0 ? distance / displacement : distance
        
        // 如果路径总长度是直线位移的 10 倍以上，且位移本身很小（< 500m），大概率中间有点位发生了剧烈跳变
        if displacement < 500 && ratio > 10 && distance > 1000 {
            // 这种情况下，极有可能是 GPS 尖峰。
            // 我们尝试使用鲁棒距离（即只计算那些没有发生剧烈跳变的段落，或者直接改用位移作为估算）
            // 这里我们选择直接放弃这段极其可疑的交通，或者后续通过更精细的逻辑处理。
            // 暂时策略：如果漂移太严重，判定为无效交通（可能是原地停留时的巨大跳变）
            return nil
        }

        let averageSpeed = duration > 0 ? distance / duration : 0
        let kmh = averageSpeed * 3.6
        
        // 最低位移是自动交通的硬门槛，不能由较长停留时间替代。
        guard distance >= AppConfig.shared.transportMinDistanceThreshold else { return nil }

        if duration < 60 && kmh < 3 { return nil } // 保持原有的极短距离高速过滤
        
        let maxDiameter = calculateMaxDiameter(points)
        guard meetsTransportSpan(maxDiameter) else { return nil }
        
        // 如果虽然时间超过几分钟，但位移还是极小（小于 15 米），大概率是 GPS 抖动
        if distance < 15 { return nil }
        
        // 移除原有的 0.4 km/h 强制门槛，以便捕捉极慢的动作
        if averageSpeed < (AppConfig.shared.speedThresholdStationary / 3.6) { return nil } // 只要在走动就能捕捉到
        
        return Transport(
            startTime: start,
            endTime: end,
            startLocation: "起点", 
            endLocation: "终点",
            type: TransportType.from(speed: averageSpeed, duration: duration, distanceMeters: distance, pointCount: points.count),
            distance: distance,
            averageSpeed: averageSpeed,
            points: points.map { $0.coordinate }
        )
    }
    
    private static func calculateRobustDiameter(_ points: [CLLocation]) -> Double {
        guard points.count > 1 else { return 0 }
        
        // 计算质心
        let latSum = points.reduce(0.0) { $0 + $1.coordinate.latitude }
        let lonSum = points.reduce(0.0) { $0 + $1.coordinate.longitude }
        let center = CLLocation(latitude: latSum / Double(points.count), longitude: lonSum / Double(points.count))
        
        // 计算所有点到质心的距离并排序
        let distances = points.map { $0.distance(from: center) }.sorted()
        
        // 取第 90 百分位距离作为半径参考，乘以 2 得到直径近似值
        // 这能大幅过滤掉少数离群的“大漂移”点
        let percentileIndex = Int(Double(distances.count) * 0.90)
        return distances[percentileIndex] * 2.0
    }
    
    private static func calculateMaxDiameter(_ points: [CLLocation]) -> Double {
        guard points.count > 1 else { return 0 }
        
        // Performance: Use O(N) bounding box diagonal as a fast upper-bound approximation for diameter
        // This is significantly faster than the O(N^2) sampling approach.
        var minLat = 90.0, maxLat = -90.0
        var minLon = 180.0, maxLon = -180.0
        
        for p in points {
            let c = p.coordinate
            if c.latitude < minLat { minLat = c.latitude }
            if c.latitude > maxLat { maxLat = c.latitude }
            if c.longitude < minLon { minLon = c.longitude }
            if c.longitude > maxLon { maxLon = c.longitude }
        }
        
        let p1 = CLLocation(latitude: minLat, longitude: minLon)
        let p2 = CLLocation(latitude: maxLat, longitude: maxLon)
        return p1.distance(from: p2)
    }
    
    static func calculateDistance(_ points: [CLLocation]) -> Double {
        var distance: Double = 0
        guard points.count >= 2 else { return 0 }
        for i in 0..<points.count - 1 {
            distance += points[i].distance(from: points[i+1])
        }
        return distance
    }
    
    private static func mergeTransports(_ transports: [Transport]) -> [Transport] {
        guard transports.count > 1 else { return transports }
        var list = transports; var changed = true; var passCount = 0
        while changed && passCount < 3 {
            changed = false; var merged: [Transport] = []; var i = 0
            while i < list.count {
                let curr = list[i]
                if i + 1 < list.count {
                    let next = list[i+1]; let d1 = curr.duration; let d2 = next.duration
                    let timeGap = next.startTime.timeIntervalSince(curr.endTime)
                    
                    // Only merge if they are temporally close (< 10 mins)
                    if timeGap < 600 && (curr.type == next.type || (isSimilarType(curr.type, next.type) && (d1 < 180 || d2 < 180))) {
                        list[i+1] = merge(curr, next); i += 1; changed = true; continue
                    }
                    if i + 2 < list.count {
                        let third = list[i+2]
                        let gapToThird = third.startTime.timeIntervalSince(next.endTime)
                        if gapToThird < 600 && isSimilarType(curr.type, third.type) && d2 < 600 {
                            list[i+2] = merge(merge(curr, next), third); i += 2; changed = true; continue
                        }
                    }
                }

                merged.append(curr); i += 1
            }
            list = merged; passCount += 1
        }
        return list
    }
    
    private static func isSimilarType(_ t1: TransportType, _ t2: TransportType) -> Bool {
        func cat(of type: TransportType) -> Int {
            switch type {
            case .slow, .running: return 1
            case .bicycle: return 2
            case .ebike, .motorcycle: return 3
            case .car, .bus, .subway: return 4
            case .train: return 5
            case .airplane: return 6
            case .ship: return 7
            }
        }
        return cat(of: t1) == cat(of: t2)
    }
    
    private static func merge(_ t1: Transport, _ t2: Transport) -> Transport {
        let totalTime = t1.duration + t2.duration
        let totalDist = t1.distance + t2.distance
        return Transport(
            startTime: t1.startTime, endTime: t2.endTime,
            startLocation: t1.startLocation, endLocation: t2.endLocation,
            type: t1.duration >= t2.duration ? t1.type : t2.type,
            distance: totalDist,
            averageSpeed: totalTime > 0 ? totalDist / totalTime : 0,
            points: t1.points + t2.points
        )
    }

    /// Optimized: Extract points using Binary Search to avoid O(N) filter calls
    static func extractPoints(from points: [CLLocation], start: Date, end: Date) -> [CLLocation] {
        guard !points.isEmpty else { return [] }
        
        // Find first index where timestamp >= start
        var low = 0
        var high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].timestamp < start {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let startIndex = low
        
        // Find first index where timestamp >= end
        low = startIndex
        high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].timestamp < end {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let endIndex = low
        
        if startIndex >= endIndex { return [] }
        return Array(points[startIndex..<endIndex])
    }

    static func calculateMaxDiameter(_ pts: [CLLocationCoordinate2D]) -> Double {
        if pts.isEmpty { return 0 }
        var minLat = pts[0].latitude, maxLat = pts[0].latitude
        var minLon = pts[0].longitude, maxLon = pts[0].longitude
        for p in pts {
            minLat = min(minLat, p.latitude)
            maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude)
            maxLon = max(maxLon, p.longitude)
        }
        let p1 = CLLocation(latitude: minLat, longitude: minLon)
        let p2 = CLLocation(latitude: maxLat, longitude: maxLon)
        return p1.distance(from: p2)
    }

    /// 核心判断逻辑：判断两个足迹中间是否发生了可以被视为交通的位移
    static func hasRawMovementBetween(_ first: Footprint, _ second: Footprint, points: [CLLocation]) -> Bool {
        guard first.endTime < second.startTime else { return false }
        let gapPoints = extractPoints(from: points, start: first.endTime, end: second.startTime)
        return hasSignificantMovement(
            between: convertToFootprintLite(first), and: convertToFootprintLite(second), points: gapPoints
        )
    }

    /// Sparse stationary fixes on both sides of a sampling pause still belong
    /// to one stay. Require observed anchors, rather than treating missing data
    /// or a shared place ID alone as evidence of continuity.
    static func hasStationaryContinuity(_ first: Footprint, _ second: Footprint, points: [CLLocation]) -> Bool {
        guard first.endTime < second.startTime else { return false }
        let config = AppConfig.shared
        let reliable = points.filter {
            $0.timestamp >= first.startTime && $0.timestamp <= second.endTime
                && $0.horizontalAccuracy > 0
                && $0.horizontalAccuracy <= config.habitAnalysisAccuracyThreshold
        }
        guard let before = reliable.last(where: { $0.timestamp <= first.endTime }),
              let after = reliable.first(where: { $0.timestamp >= second.startTime }) else { return false }
        let firstCenter = CLLocation(latitude: first.latitude, longitude: first.longitude)
        let secondCenter = CLLocation(latitude: second.latitude, longitude: second.longitude)
        return reliable.lazy.filter {
            $0.timestamp >= before.timestamp && $0.timestamp <= after.timestamp
        }.allSatisfy {
            $0.distance(from: firstCenter) < config.stayDistanceThreshold
                && $0.distance(from: secondCenter) < config.stayDistanceThreshold
        }
    }

    static func hasSignificantMovement(between f1: FootprintLite, and f2: FootprintLite, points: [CLLocation]) -> Bool {
        if points.isEmpty { return false }
        
        // 1. 检查鲁棒直径（判定大跨度位移，忽略 10% 的离群点防止噪点干扰）
        let diameter = calculateRobustDiameter(points)
        // 显著放宽合并时的位移容忍度，只有当直径明显超过“交通门槛”的两倍时，才认为中间发生了不可忽略的位移
        if diameter > AppConfig.shared.transportMinDistanceThreshold * 2.0 { return true }
        
        // 2. 检查是否有任何点位脱离了两者的核心停留区
        let loc1 = CLLocation(latitude: f1.latitude, longitude: f1.longitude)
        let loc2 = CLLocation(latitude: f2.latitude, longitude: f2.longitude)
        
        // 增加缓冲区，防止因室内定位漂移（通常在 200m 左右）导致的切断
        let bufferThreshold = AppConfig.shared.stayDistanceThreshold * 1.8
        
        var outlierCount = 0
        for p in points {
            let d1 = p.distance(from: loc1)
            let d2 = p.distance(from: loc2)
            
            // 如果点位距离两个足迹中心都超过了缓冲区，判定为潜在位移
            if d1 > bufferThreshold && d2 > bufferThreshold {
                outlierCount += 1
            }
        }
        
        // 只有当连续或多个点都偏离时，才判定为显著位移，防止单个跳点切断足迹
        return outlierCount > 2
    }

        static func resolveAddress(coordinate: CLLocationCoordinate2D, completion: @escaping (String) -> Void) {
        Task {
            do {
                let request = MKLocalSearch.Request()
                request.naturalLanguageQuery = "\(coordinate.latitude), \(coordinate.longitude)"
                let search = MKLocalSearch(request: request)
                let response = try await search.start()
                completion(response.mapItems.first?.name ?? "未知位置")
            } catch {
                completion("未知位置")
            }
        }
    }
    static func calculatePathDistance(_ points: [CodableCoordinate]) -> Double {
        var distance: Double = 0
        guard points.count >= 2 else { return 0 }
        for i in 0..<points.count - 1 {
            let p1 = CLLocation(latitude: points[i].lat, longitude: points[i].lon)
            let p2 = CLLocation(latitude: points[i+1].lat, longitude: points[i+1].lon)
            distance += p1.distance(from: p2)
        }
        return distance
    }
    
    static func shouldAttachTransportEndpoint(pathEndpoint: CodableCoordinate?, footprint: CodableCoordinate) -> Bool {
        guard let pathEndpoint else { return true }
        let pathLocation = CLLocation(latitude: pathEndpoint.lat, longitude: pathEndpoint.lon)
        let footprintLocation = CLLocation(latitude: footprint.lat, longitude: footprint.lon)
        let threshold = min(AppConfig.shared.stayDistanceThreshold, 120.0)
        return pathLocation.distance(from: footprintLocation) <= threshold
    }

    /// An automatic trip starts from the previous confirmed stay even when
    /// low-power tracking does not deliver another fix until the user has
    /// already moved far away. Keep the first observed fix as route
    /// evidence and prepend the stay as synthetic (dashed) geometry.
    static func anchoringAutomaticTransportStart(
        _ points: [CodableCoordinate],
        at footprint: CodableCoordinate
    ) -> [CodableCoordinate] {
        guard let first = points.first else { return [footprint] }
        guard first.lat != footprint.lat || first.lon != footprint.lon else { return points }
        return [footprint] + points
    }
}

struct CodableCoordinate: Codable {
    let lat: Double
    let lon: Double
    let timestamp: Date?
    var isSyntheticPadding: Bool?
    var isStableStayBoundary: Bool?

    init(
        lat: Double,
        lon: Double,
        timestamp: Date? = nil,
        isSyntheticPadding: Bool? = nil,
        isStableStayBoundary: Bool? = nil
    ) {
        self.lat = lat
        self.lon = lon
        self.timestamp = timestamp
        self.isSyntheticPadding = isSyntheticPadding
        self.isStableStayBoundary = isStableStayBoundary
    }

    func withTimestamp(_ timestamp: Date) -> CodableCoordinate {
        CodableCoordinate(
            lat: lat, lon: lon, timestamp: timestamp,
            isSyntheticPadding: isSyntheticPadding,
            isStableStayBoundary: isStableStayBoundary
        )
    }
}

/// Shared by the app and Widget timeline readers. Dashboard presentation and
/// weather fields are deliberately not required to decode an archived route.
enum DashboardRouteArchive {
    private struct Route: Decodable {
        let start, end: Date
        let points: [CodableCoordinate]
    }

    nonisolated static func directory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let url = base.appendingPathComponent("DashboardSummaries/v1", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    nonisolated static func matches(start: Date, end: Date) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: nil).filter { url in
            let parts = url.lastPathComponent.split(separator: "_")
            guard parts.count == 3, let first = Double(parts[0]), let last = Double(parts[1]) else { return false }
            return first < end.timeIntervalSince1970 && last > start.timeIntervalSince1970
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    nonisolated static func transportPoints(data: Data, start: Date, end: Date,
                                            boundedStart: Date, boundedEnd: Date) -> [CodableCoordinate] {
        var decoded = (try? JSONDecoder().decode([CodableCoordinate].self, from: data)) ?? []
        let extra = DashboardRouteArchive.routePoints(start: start, end: end).filter { point in
            guard let time = point.timestamp else { return false }
            return time >= boundedStart && time <= boundedEnd
        }
        if !extra.isEmpty {
            // Order untimed legacy transport vertices along their original interval.
            for index in decoded.indices where decoded[index].timestamp == nil {
                let fraction = Double(index) / Double(max(1, decoded.count - 1))
                decoded[index] = decoded[index].withTimestamp(start.addingTimeInterval(end.timeIntervalSince(start) * fraction))
            }
            var byTime: [Date: CodableCoordinate] = [:]
            for point in decoded + extra {
                if let time = point.timestamp { byTime[time] = point }
            }
            decoded = byTime.sorted { $0.key < $1.key }.map(\.value)
        }
        return clippedTransportPoints(decoded, start: start, end: end,
                                      boundedStart: boundedStart, boundedEnd: boundedEnd)
    }

    /// Synthetic stay anchors describe the missing route outside the observed
    /// trip interval. Retain them on the day containing that trip boundary;
    /// only observed samples and boundaries clipped by another day are removed.
    nonisolated static func clippedTransportPoints(
        _ points: [CodableCoordinate], start: Date, end: Date,
        boundedStart: Date, boundedEnd: Date
    ) -> [CodableCoordinate] {
        points.filter { point in
            guard let timestamp = point.timestamp else { return true }
            if point.isSyntheticPadding == true {
                if timestamp < start && boundedStart == start { return true }
                if timestamp > end && boundedEnd == end { return true }
            }
            return timestamp >= boundedStart && timestamp <= boundedEnd
        }
    }

    // Call from the existing background timeline/archive loading paths.
    nonisolated static func routePoints(start: Date, end: Date) -> [CodableCoordinate] {
        var points: [CodableCoordinate] = []
        for url in (try? matches(start: start, end: end)) ?? [] {
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(Route.self, from: data) else { continue }
            for (index, original) in record.points.enumerated() {
                var point = original
                // Only interpolate a complete legacy trip, so estimated times
                // cannot assign its points to another leg.
                if point.timestamp == nil, record.start >= start, record.end <= end {
                    let fraction = Double(index) / Double(max(1, record.points.count - 1))
                    point = point.withTimestamp(record.start.addingTimeInterval(record.end.timeIntervalSince(record.start) * fraction))
                }
                if let time = point.timestamp, time >= start, time <= end { points.append(point) }
            }
        }
        return points
    }
}

/// Splits an existing stored route without re-selecting either outer endpoint.
/// This helper is used by the timeline editor; it does not participate in
/// automatic stay/transport generation.
enum TransportSplitRouteBuilder {
    static func segments(
        points: [CodableCoordinate], startTime: Date, splitTime: Date, endTime: Date
    ) -> (first: [CodableCoordinate], second: [CodableCoordinate]) {
        guard !points.isEmpty else { return ([], []) }
        guard points.count > 1 else { return (points, points) }
        let duration = max(1, endTime.timeIntervalSince(startTime))
        let splitRatio = min(1, max(0, splitTime.timeIntervalSince(startTime) / duration))
        if let exactIndex = points.firstIndex(where: { $0.timestamp == splitTime }) {
            return (Array(points[...exactIndex]), Array(points[exactIndex...]))
        }
        let previousIndex = points.indices.last(where: {
            guard let timestamp = points[$0].timestamp else { return false }
            return timestamp < splitTime
        })
        let nextIndex = points.indices.first(where: {
            guard let timestamp = points[$0].timestamp else { return false }
            return timestamp > splitTime
        })
        if let previousIndex, let nextIndex,
           previousIndex < nextIndex,
           let previousTime = points[previousIndex].timestamp,
           let nextTime = points[nextIndex].timestamp {
            let span = nextTime.timeIntervalSince(previousTime)
            let ratio = span > 0 ? splitTime.timeIntervalSince(previousTime) / span : 0
            let cut = CodableCoordinate(
                lat: points[previousIndex].lat + (points[nextIndex].lat - points[previousIndex].lat) * ratio,
                lon: points[previousIndex].lon + (points[nextIndex].lon - points[previousIndex].lon) * ratio,
                timestamp: splitTime,
                isSyntheticPadding: true
            )
            let insertionIndex = min(nextIndex, max(previousIndex + 1,
                previousIndex + Int((Double(nextIndex - previousIndex) * ratio).rounded())))
            return (Array(points[..<insertionIndex]) + [cut], [cut] + Array(points[insertionIndex...]))
        }
        let cutIndex = min(max(0, Int((Double(points.count - 1) * splitRatio).rounded())), points.count - 1)
        return (Array(points[...cutIndex]), Array(points[cutIndex...]))
    }
}

class PersistentTimelineBuilder {
    // Day locks are owned by the main-actor syncDay entry; the work itself
    // runs on SyncDayWorker's background context.
    @MainActor
    private static var syncingDates: Set<Date> = []
    @MainActor
    private static var pendingSyncDates: Set<Date> = []
    @MainActor
    private static var pendingConsolidationDates: Set<Date> = []

    /// 根据同一地点已有足迹的活动类型历史进行推断：优先同一时间窗，其次总出现次数。
    /// 不根据地点名称作任何特殊或确定性判断。
    private static func frequentActivityTypeValue(
        for placeID: UUID,
        at time: Date,
        context: ModelContext,
        window: Int,
        threshold: Int
    ) -> String? {
        let descriptor = FetchDescriptor<Footprint>(
            predicate: #Predicate<Footprint> { $0.placeID == placeID && $0.activityTypeValue != nil }
        )
        guard let history = try? context.fetch(descriptor) else { return nil }

        let calendar = Calendar.current
        let targetMinutes = calendar.component(.hour, from: time) * 60 + calendar.component(.minute, from: time)
        var windowCounts: [String: Int] = [:]
        var totalCounts: [String: Int] = [:]

        for footprint in history {
            guard let type = footprint.activityTypeValue else { continue }
            totalCounts[type, default: 0] += 1
            let footprintMinutes = calendar.component(.hour, from: footprint.startTime) * 60 + calendar.component(.minute, from: footprint.startTime)
            let difference = abs(targetMinutes - footprintMinutes)
            if min(difference, 1440 - difference) <= window {
                windowCounts[type, default: 0] += 1
            }
        }

        if let bestInWindow = windowCounts.max(by: { $0.value < $1.value }) {
            return bestInWindow.key
        }
        if let bestOverall = totalCounts.max(by: { $0.value < $1.value }), bestOverall.value >= threshold {
            return bestOverall.key
        }
        return nil
    }
    
    /// 历史交通偏好统计使用近期加权而非纯计数：14 天半衰期让"最近常用电动车"
    /// 明显盖过几周前偶尔一次的公交/出租车，避免旧数据长期稀释近期习惯的变化。
    private static func transportPreferenceWeight(for recordStart: Date, relativeTo referenceDate: Date) -> Double {
        let daysAgo = max(0, referenceDate.timeIntervalSince(recordStart) / 86_400)
        let halfLifeDays = 14.0
        return pow(0.5, daysAgo / halfLifeDays)
    }

    /// 历史偏好统计所用的记录范围：排除目标日期当天"尚未确认"的自动识别记录，
    /// 防止用户正在修改当前数据时导致判定结果在"临界点"反复跳变；但当天已经
    /// 手动改过的记录属于确定的事实，不应被排除——否则当天已经纠正过的电动车
    /// 无法帮助同一天里后续行程的判断。
    private static func transportPreferenceDescriptor(excluding date: Date, fetchLimit: Int) -> FetchDescriptor<TransportRecord> {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        var descriptor = FetchDescriptor<TransportRecord>(
            predicate: #Predicate {
                $0.statusRaw != "ignored" &&
                ($0.startTime < startOfDay || $0.startTime >= endOfDay || $0.manualTypeRaw != nil)
            },
            sortBy: [SortDescriptor(\.startTime, order: .reverse)]
        )
        descriptor.fetchLimit = fetchLimit
        return descriptor
    }

    /// 分析历史数据，判断用户更习惯哪种车载/轨道方式（汽车、公交、摩托车、轨交）
    private static func getPreferredAutomotiveType(in context: ModelContext, excluding date: Date) -> TransportType {
        let descriptor = transportPreferenceDescriptor(excluding: date, fetchLimit: 150)
        let recent = (try? context.fetch(descriptor)) ?? []

        var counts: [TransportType: Double] = [.car: 0, .bus: 0, .motorcycle: 0, .subway: 0]
        for record in recent {
            let typeString = record.manualTypeRaw ?? record.typeRaw
            if let type = TransportType(rawValue: typeString), counts.keys.contains(type) {
                counts[type, default: 0] += transportPreferenceWeight(for: record.startTime, relativeTo: date)
            }
        }

        return counts.max(by: { $0.value < $1.value })?.key ?? .car
    }

    /// 分析历史数据，判断用户更习惯自行车还是电动车
    private static func getPreferredCyclingType(in context: ModelContext, excluding date: Date) -> TransportType {
        let descriptor = transportPreferenceDescriptor(excluding: date, fetchLimit: 150)
        let recent = (try? context.fetch(descriptor)) ?? []

        // 每条记录只按"最终生效的类型"计数一次：自动识别成自行车、后来手动
        // 改成电动车的记录，之前会同时匹配两个独立 filter 而被重复计数。
        var bikeWeight = 0.0
        var ebikeWeight = 0.0
        for record in recent {
            let typeString = record.manualTypeRaw ?? record.typeRaw
            guard let type = TransportType(rawValue: typeString) else { continue }
            let weight = transportPreferenceWeight(for: record.startTime, relativeTo: date)
            if type == .bicycle {
                bikeWeight += weight
            } else if type == .ebike {
                ebikeWeight += weight
            }
        }

        return bikeWeight >= ebikeWeight ? .bicycle : .ebike
    }

    /// 获取近期最常用的非步行交通方式，供没有明确传感器类型的路线做先验判断。
    /// 实际分配前仍会按当前速度和距离筛掉不可能的候选类型。
    private static func getPreferredRoadTransportType(in context: ModelContext, excluding date: Date) -> TransportType? {
        let descriptor = transportPreferenceDescriptor(excluding: date, fetchLimit: 300)
        let roadTypes = Set(TransportType.allCases).subtracting([.slow, .running])
        let records = (try? context.fetch(descriptor)) ?? []
        var counts: [TransportType: Double] = [:]
        for record in records {
            let rawType = record.manualTypeRaw ?? record.typeRaw
            guard let type = TransportType(rawValue: rawType), roadTypes.contains(type) else { continue }
            counts[type, default: 0] += transportPreferenceWeight(for: record.startTime, relativeTo: date)
        }
        guard let highestCount = counts.values.max() else { return nil }
        // CaseIterable provides a stable tie break, so a rebuild does not flip
        // between equally common modes merely because dictionary order changed.
        return TransportType.allCases.first { counts[$0] == highestCount }
    }

    /// 修正已落库、但与步行证据或车载均速约束冲突的自动交通记录。
    /// 手动选择过的记录属于用户事实，绝不能被自动纠正覆盖。
    private static func repairImpossibleAutomaticTransportTypes(
        _ transports: [TransportRecord],
        in context: ModelContext,
        preferredAuto: TransportType,
        preferredCycling: TransportType,
        preferredTransport: TransportType?
    ) -> Bool {
        var changed = false
        for transport in transports {
            guard transport.manualTypeRaw == nil,
                  let type = TransportType(rawValue: transport.typeRaw),
                  type.category <= 2 else { continue }

            // Nearby trips with similar distances may be a real walking
            // connection. Type repair must never delete their observations;
            // duplicate removal is owned by the shared route-aware cleanup.
            let duration = transport.endTime.timeIntervalSince(transport.startTime)
            guard duration > 0, transport.distance >= 1_000 else { continue }
            let kmh = transport.distance / duration * 3.6
            let stepCount = transport.stepCount ?? 0
            let minutes = duration / 60
            let stepsPerMinute = minutes > 0 ? Double(stepCount) / minutes : 0
            // 普通城市电动车行程常年被红灯/拥堵拉到 15km/h 以下，物理速度上界
            // 抓不住它们。这里额外用步数兜底：真实步行的步频远高于电动车骑行，
            // 步数明显低于正常步行水平时，即使均速不算"不可能"也当作误判处理。
            let hasImpossibleWalkingSpeed = kmh >= 15
            let hasImplausiblyFewSteps = transport.stepCount != nil && stepsPerMinute < 12 && stepCount < 40
            let isCycling = type.category == 2
            if isCycling {
                guard kmh > AppConfig.shared.transportAutomotiveMinAverageSpeedKmh else { continue }
            } else {
                guard hasImpossibleWalkingSpeed || (hasImplausiblyFewSteps && kmh >= 3) else { continue }
            }
            // A stored cycling route must use its real observation count;
            // fabricated sparse endpoints would falsely suggest urban rail.
            let routePoints = isCycling
                ? (try? JSONDecoder().decode([CodableCoordinate].self, from: transport.pointsData))
                : nil
            if isCycling && routePoints == nil { continue }

            let inferred = TransportType.from(
                speed: transport.distance / duration,
                stepCount: stepCount,
                duration: duration,
                distanceMeters: transport.distance,
                pointCount: routePoints?.count ?? 2,
                observedPointCount: routePoints?.filter { $0.isSyntheticPadding != true }.count,
                preferredAutomotive: preferredAuto,
                preferredCycling: preferredCycling,
                preferredTransport: preferredTransport
            )
            let corrected: TransportType
            if inferred == .slow || inferred == .running {
                corrected = preferredTransport ?? preferredAuto
            } else {
                corrected = inferred
            }
            guard corrected != .slow, corrected != .running else { continue }
            transport.typeRaw = corrected.rawValue
            changed = true
        }
        return changed
    }

    /// 旧版已保存的稀疏路线不会经过新建判定；同步当天时只修正自动类型。
    private static func repairSparseUrbanRailTypes(_ transports: [TransportRecord]) -> Bool {
        var changed = false
        for transport in transports {
            guard transport.manualTypeRaw == nil,
                  transport.typeRaw != TransportType.subway.rawValue,
                  transport.typeRaw != TransportType.train.rawValue,
                  transport.typeRaw != TransportType.airplane.rawValue,
                  transport.typeRaw != TransportType.slow.rawValue,
                  transport.typeRaw != TransportType.running.rawValue,
                  let points = try? JSONDecoder().decode([CodableCoordinate].self, from: transport.pointsData),
                  points.count >= 2 else { continue }
            let observedCount = points.filter { $0.isSyntheticPadding != true }.count
            guard observedCount <= 2 else { continue }
            let duration = transport.endTime.timeIntervalSince(transport.startTime)
            guard duration > 0 else { continue }
            let inferred = TransportType.from(
                speed: transport.distance / duration,
                stepCount: transport.stepCount ?? 0,
                duration: duration,
                distanceMeters: transport.distance,
                pointCount: points.count,
                observedPointCount: observedCount
            )
            guard inferred == .subway else { continue }
            transport.typeRaw = inferred.rawValue
            changed = true
        }
        return changed
    }

    /// A previously saved route can still contain points now recognized as drift.
    /// Replace its geometry only when the remaining observations still form a valid
    /// transport; otherwise keep the established record instead of silently deleting it.
    private static func repairRoutesContainingDrift(
        _ transports: [TransportRecord],
        validPoints: [CLLocation],
        driftTimestamps: Set<TimeInterval>,
        date: Date
    ) -> Bool {
        guard !driftTimestamps.isEmpty else { return false }
        var changed = false
        for transport in transports {
            guard Calendar.current.isDate(transport.startTime, inSameDayAs: date),
                  Calendar.current.isDate(transport.endTime.addingTimeInterval(-0.001), inSameDayAs: date) else { continue }
            guard let stored = try? JSONDecoder().decode([CodableCoordinate].self, from: transport.pointsData),
                  stored.contains(where: { point in
                      point.timestamp.map { driftTimestamps.contains($0.timeIntervalSince1970) } ?? false
                  }) else { continue }
            let route = validPoints.filter {
                $0.timestamp >= transport.startTime && $0.timestamp <= transport.endTime
            }.map {
                CodableCoordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude, timestamp: $0.timestamp)
            }
            let distance = TimelineBuilder.calculatePathDistance(route)
            let observedSpan = TimelineBuilder.calculateMaxDiameter(route.map {
                CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
            })
            let duration = transport.endTime.timeIntervalSince(transport.startTime)
            guard route.count >= AppConfig.shared.transportFinalizeMinPoints,
                  distance >= AppConfig.shared.transportMinDistanceThreshold,
                  observedSpan >= AppConfig.shared.transportMinDistanceThreshold,
                  duration >= AppConfig.shared.transportMinDurationThreshold,
                  let data = try? JSONEncoder().encode(route) else { continue }
            transport.pointsData = data
            transport.distance = distance
            transport.averageSpeed = duration > 0 ? transport.distance / duration : 0
            changed = true
        }
        return changed
    }

    private static func fetchDeletedTransportRanges(from start: Date, to end: Date, in context: ModelContext) -> [(start: Date, end: Date)] {
        // Raw-point segmentation can move a deleted trip's boundary by several
        // minutes after a cold launch.  Keep a narrow buffer around the user's
        // deletion so the same route cannot reappear as its adjacent slice.
        let reconstructionBoundaryTolerance: TimeInterval = 10 * 60
        let searchStart = start.addingTimeInterval(-reconstructionBoundaryTolerance)
        let searchEnd = end.addingTimeInterval(reconstructionBoundaryTolerance)
        let descriptor = FetchDescriptor<TransportManualSelection>(
            predicate: #Predicate<TransportManualSelection> {
                $0.isDeleted && $0.startTime < searchEnd && $0.endTime > searchStart
            }
        )
        return ((try? context.fetch(descriptor)) ?? []).map {
            (
                $0.startTime.addingTimeInterval(-reconstructionBoundaryTolerance),
                $0.endTime.addingTimeInterval(reconstructionBoundaryTolerance)
            )
        }
    }

    private static func overlapsDeletedTransportOverride(start: Date, end: Date, deletedRanges: [(start: Date, end: Date)]) -> Bool {
        guard end > start else { return false }
        let candidateDuration = end.timeIntervalSince(start)
        return deletedRanges.contains { range in
            let overlapStart = max(start, range.start)
            let overlapEnd = min(end, range.end)
            guard overlapEnd > overlapStart else { return false }

            let overlapDuration = overlapEnd.timeIntervalSince(overlapStart)
            // 必须相对"缺口自身时长"判断重叠是否显著，不能像之前那样取
            // min(缺口时长, 被删除交通时长) 当分母——那样一来，只要缺口里
            // 夹着任意一小段曾被手动删除的交通，重叠相对那一小段自己几乎
            // 总是占比很高，哪怕缺口长达一整天（例如全天数据被清空重建、
            // 当天没有任何锚点，缺口退化成横跨全天的一个大缺口）也会被这
            // 一小段旧的手动删除拖累，导致整个缺口被丢弃、一段都不重建。
            return overlapDuration > 300 && overlapDuration >= candidateDuration * 0.3
        }
    }

    /// Warn before a full rebuild when the day has too few usable raw points to produce a timeline.
    /// Existing timeline coverage cannot be used as a prerequisite here: rebuilding is also the
    /// recovery path when an existing footprint or transport has gone missing.
    static func rebuildWarning(for date: Date) -> String? {
        let config = AppConfig.shared
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        let raw = RawLocationStore.shared.loadAllDevicesLocations(for: date, filtered: false)
        let points = RawLocationStore.markDriftPoints(raw).filter { !$0.isDriftPoint }.map(\.location)
            .filter { $0.timestamp >= start && $0.timestamp < end }
        guard points.count >= config.timelineRebuildMinRawPoints else {
            return "本日仅有 \(points.count) 个有效轨迹点，重新生成的时间线可能不完整。你仍可继续，或取消并保留现有足迹和交通。"
        }
        return nil
    }

    // The public entry owns the day's lock for the complete synchronization,
    // including consolidation, its second pass, and address resolution.
    // Concurrent requests are coalesced into the existing pending rerun.
    @discardableResult
    @MainActor
    static func syncDay(date: Date, in context: ModelContext, runConsolidation: Bool = true) async -> Bool {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)

        // 防止重入
        guard !syncingDates.contains(startOfDay) else {
            pendingSyncDates.insert(startOfDay)
            if runConsolidation { pendingConsolidationDates.insert(startOfDay) }
            print("[TimelineAuto] skip \(startOfDay): sync already in progress")
            return false
        }
        syncingDates.insert(startOfDay)
        defer {
            syncingDates.remove(startOfDay)
            if pendingSyncDates.remove(startOfDay) != nil {
                let rerunWithConsolidation = pendingConsolidationDates.remove(startOfDay) != nil
                Task { @MainActor in
                    _ = await syncDay(date: startOfDay, in: context, runConsolidation: rerunWithConsolidation)
                }
            }
        }

        do {
            if context.hasChanges { try context.save() }
        } catch {
            print("[TimelineAuto] failed to commit synchronized day: \(error)")
            return false
        }
        // Fetches, clustering, merge/repair passes and the final save run on a
        // background context created from the same container; the caller's
        // context is only saved above and used for the follow-up work below.
        let container = context.container
        guard await SyncDayWorker.shared.run(date: date, container: container, runConsolidation: runConsolidation) else {
            return false
        }
#if !WIDGET_EXTENSION
        if runConsolidation {
            LocationManager.shared.autoFillMissingActivityTypes(for: date)
        }
#endif
        startControlledAddressResolution(in: context)
        return true
    }

    /// Main-actor tracking state captured for one background sync pass.
    private struct LiveTrackingSnapshot: @unchecked Sendable {
        let potentialStopStartLocation: CLLocation?
        let lastLocation: CLLocation?
        let isHoldingStationaryStay: Bool
    }

#if !WIDGET_EXTENSION
    /// The phone's current stay and the persisted row use one continuation path.
    static func continueLiveStay(anchor: CLLocation, current: CLLocation, now: Date,
                                 rawPoints: [CLLocation], context: ModelContext) -> Bool {
        guard now.timeIntervalSince(anchor.timestamp) >= AppConfig.shared.stayDurationThreshold,
              let footprint = WatchSyncManager.currentStayFootprint(
                in: context, anchor: anchor, placeID: nil, now: now,
                distanceThreshold: AppConfig.shared.stayDistanceThreshold
              ) else { return false }
        // This is a duration boundary, never a synthetic raw GPS sample.
        let boundary = TimelineBuilder.locationWithTimestamp(from: current, timestamp: now)
        return Footprint.continueCurrentEditedStay(footprint, anchor: anchor, current: boundary,
                                                   rawPoints: rawPoints, context: context,
                                                   holdingStationaryStay: true, now: now)
    }

#endif
    /// Background half of syncDay. Keep uncommitted generated records out of
    /// the UI's context and the persistent store while HealthKit/geocoding
    /// suspends this operation. Pending inserts remain visible to fetches in
    /// this working context.
    fileprivate static func commitSynchronizedDay(date: Date, container: ModelContainer, runConsolidation: Bool) async -> Bool {
        let workingContext = ModelContext(container)
        workingContext.autosaveEnabled = false
        do {
            guard await syncDayContents(date: date, in: workingContext, runConsolidation: runConsolidation),
                  !Task.isCancelled else {
                workingContext.rollback()
                return false
            }
            try workingContext.save()
        } catch {
            workingContext.rollback()
            print("[TimelineAuto] failed to commit synchronized day: \(error)")
            return false
        }
        return true
    }

    /// Only the lock-owning syncDay entry may start this work. The consolidation
    /// pass reuses it without releasing or reacquiring the day's write lock.
    private static func syncDayContents(date: Date, in context: ModelContext, runConsolidation: Bool) async -> Bool {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)

        let preferredAuto = getPreferredAutomotiveType(in: context, excluding: date)
        let preferredCycling = getPreferredCyclingType(in: context, excluding: date)
        let preferredRoadTransport = getPreferredRoadTransportType(in: context, excluding: date)
        
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        let isToday = calendar.isDateInToday(date)
        
        let intersectingFpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusValue != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        _ = normalizeCrossDayFootprints((try? context.fetch(intersectingFpDesc)) ?? [], calendar: calendar, context: context)

        // 1. 获取当天所有的真实记录并排序（包括自动填充的记录，以防止无限循环）
        let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusValue != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        var allFps = (try? context.fetch(fpDesc)) ?? []
        let removed = Footprint.removeAutomaticFootprintsOwnedByManual(allFps, context: context)
        if !removed.isEmpty {
            allFps.removeAll { removed.contains($0.footprintID) }
        }
        
        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        var allTps = (try? context.fetch(tpDesc)) ?? []
        // Creation already applies hasMinimumAutomaticTransportSpan. Do not re-run that
        // admission rule as destructive cleanup on a record the user has already seen:
        // later drift classification can change the available evidence, and a routine sync
        // must not make an established transport disappear without a verified replacement.

        if Footprint.absorbAdjacentAutomaticContinuations(allFps, transports: allTps, context: context) {
            allFps = (try? context.fetch(fpDesc)) ?? []
        }

        let (allRawPoints, driftTimestamps) = await Task.detached {
            let raw = RawLocationStore.shared.loadAllDevicesLocations(for: date, filtered: false)
            let marked = RawLocationStore.markDriftPoints(raw)
            let valid = marked.filter { !$0.isDriftPoint }.map(\.location)
            let drift = Set(marked.filter(\.isDriftPoint).map { $0.location.timestamp.timeIntervalSince1970 })
            return (valid, drift)
        }.value

        // A moving-day sync can persist a provisional transport before the
        // journey has actually finished. Once a following automatic stay is
        // available, a sub-threshold gap is normally invisible to gap filling.
        // Reopen only records whose supposedly uncovered/stationary interval
        // contains a real transport-sized displacement. Manual boundaries and
        // edited stays remain authoritative.
        if reopenPrematureAutomaticTransportEnds(
            transports: allTps, footprints: allFps,
            rawPoints: allRawPoints, context: context
        ) {
            allFps = (try? context.fetch(fpDesc)) ?? []
            allTps = (try? context.fetch(tpDesc)) ?? []
        }

        // An earlier sync may already have saved the entire outbound trip,
        // school stop and return as one automatic transport. Rebuild only
        // those unedited records that contain a confirmed short stop before
        // a long location blackout; otherwise gap filling never sees them.
        var rebuiltDormantGapTrip = false
        let deletedForRepair = fetchDeletedTransportRanges(from: startOfDay, to: endOfDay, in: context)
        for record in allTps where record.manualTypeRaw == nil {
            let evidence = allRawPoints.filter {
                $0.timestamp >= record.startTime && $0.timestamp <= record.endTime
            }
            guard dormantGapStay(in: evidence) != nil,
                  !overlapsDeletedTransportOverride(start: record.startTime, end: record.endTime,
                                                    deletedRanges: deletedForRepair) else { continue }
            context.delete(record)
            await processPoints(points: evidence, date: date, context: context,
                                preferredAuto: preferredAuto, preferredCycling: preferredCycling,
                                preferredTransport: preferredRoadTransport,
                                deletedTransportRanges: deletedForRepair)
            rebuiltDormantGapTrip = true
        }
        if rebuiltDormantGapTrip {
            allFps = (try? context.fetch(fpDesc)) ?? []
            allTps = (try? context.fetch(tpDesc)) ?? []
        }

        if await repairAutomaticTransportStartsAfterDormantGap(
            allTps,
            rawPoints: allRawPoints,
            startOfDay: startOfDay,
            preferredAuto: preferredAuto,
            preferredCycling: preferredCycling,
            preferredTransport: preferredRoadTransport
        ) {
            allTps = (try? context.fetch(tpDesc)) ?? []
        }

        if repairSparseUrbanRailTypes(allTps) {
            allTps = (try? context.fetch(tpDesc)) ?? []
        }
        
        // Repair before calculating covered intervals, but only when the replacement route
        // remains a valid transport. Otherwise retain the established record unchanged.
        if repairRoutesContainingDrift(allTps, validPoints: allRawPoints, driftTimestamps: driftTimestamps, date: date) {
            allTps = (try? context.fetch(tpDesc)) ?? []
        }

        // 合并并排序所有记录的时间区间
        struct TimeRange { let start: Date; let end: Date }
        var sortedRanges: [TimeRange] = []
        for fp in allFps { sortedRanges.append(TimeRange(start: fp.startTime, end: fp.endTime)) }
        for tp in allTps { sortedRanges.append(TimeRange(start: tp.startTime, end: tp.endTime)) }
        sortedRanges.sort { $0.start < $1.start }
        
#if !WIDGET_EXTENSION
        // Live tracking state belongs to the main actor; read one snapshot.
        var liveState: LiveTrackingSnapshot?
        if isToday {
            liveState = await MainActor.run {
                LiveTrackingSnapshot(
                    potentialStopStartLocation: LocationManager.shared.potentialStopStartLocation,
                    lastLocation: LocationManager.shared.lastLocation,
                    isHoldingStationaryStay: LocationManager.shared.isTracking && !LocationManager.shared.isCurrentlyMoving
                )
            }
        }
        if isToday, let liveState, liveState.isHoldingStationaryStay,
           let anchor = liveState.potentialStopStartLocation,
           let current = liveState.lastLocation ?? allRawPoints.last,
           continueLiveStay(anchor: anchor, current: current, now: Date(),
                            rawPoints: allRawPoints, context: context) {
            allFps = (try? context.fetch(fpDesc)) ?? []
            sortedRanges = allFps.map { TimeRange(start: $0.startTime, end: $0.endTime) } +
                allTps.map { TimeRange(start: $0.startTime, end: $0.endTime) }
            sortedRanges.sort { $0.start < $1.start }
        }
#endif
        print("[TimelineAuto] \(startOfDay): raw=\(allRawPoints.count), footprints=\(allFps.count), transports=\(allTps.count)")
        
        // 3. 核心改进：寻找未覆盖的缺口并填补，而不仅仅是追加
        var gaps: [TimeRange] = []
        var currentTime = startOfDay
        let now = Date()
        
        let lastRawTimestamp = allRawPoints.last?.timestamp
        let lastRangeEnd = sortedRanges.last?.end
        let latestDataTime = [lastRawTimestamp, lastRangeEnd].compactMap { $0 }.max()
        
        let upperLimit: Date
        if isToday {
            upperLimit = now
        } else {
            // 对于历史日期，如果没有数据，则不应有任何填充；如果有数据，则止于最后一条数据的时间点
            guard let latest = latestDataTime else { return true } // 核心防护：历史日期若完全无点，直接结束同步（这属于"确实同步完成，只是无事可做"，不是被重入锁跳过）
            upperLimit = min(endOfDay, latest)
        }
        
        // 如果是今天，获取正在进行的停留开始时间，避免将其作为正式记录生成
#if !WIDGET_EXTENSION
        let ongoingStart = isToday ? liveState?.potentialStopStartLocation?.timestamp : nil
#else
        let ongoingStart: Date? = nil
#endif
        
        for range in sortedRanges {
            // 如果缺口大于门槛时间（例如 5 分钟），则视为需要填补的缺口
            if range.start > currentTime.addingTimeInterval(AppConfig.shared.gapFillingThreshold) {
                gaps.append(TimeRange(start: currentTime, end: range.start))
            }
            currentTime = max(currentTime, range.end)
        }
        
        // 补齐末尾缺口
        if currentTime < upperLimit.addingTimeInterval(-AppConfig.shared.gapFillingThreshold) {
            var trailingGapStart = currentTime
            // 核心修复：如果末尾缺口前紧贴着一条“自动生成、未被手动修正”的
            // 交通记录，它很可能只是上一次同步在这段行程还没走完时被迫收尾——
            // processPoints 只有“遇到真实停留”和“用完了当时能拿到的点位”
            // 两种退出条件，产生的记录在数据上完全一样，无法区分。继续把
            // 它后面的新点位当成独立缺口处理，只会让同一段连续行程按“同步
            // 发生的时刻”而不是“真实是否停留”被切成两段，各自独立判断交通
            // 方式（这正是步行/汽车被错误拆分的根源）。这里把它重新并回缺口，
            // 让整段行程用完整时长重新聚类、重新判断交通方式；如果中途真的
            // 停留过，processPoints 自己会重新切出停留。手动记录、被忽略的
            // 记录、以及后面确实跟着停留或其他交通的记录不受影响。
            //
            // 但重新聚类不一定能复现原记录：原记录可能由 fillGapsBetweenItems
            // 借助前后足迹补出端点，而末尾缺口里没有后继足迹、首段离开点也可能
            // 被 dormant-gap 修剪，导致重处理产出为空。先删后建会让已显示的交通
            // 在冷启动同步后凭空消失，只有手动重新生成才回来。因此这里保留原记录，
            // 只把它的区间并回缺口：重处理得到的同一行程由
            // insertAutomaticallyDetectedTransport 的同行程合并原地更新（观测更完整
            // 时替换路线与交通方式并延伸终点），没有产出时原记录保持不变。
            if let trailingTransport = allTps.first(where: { $0.endTime == currentTime }),
               trailingTransport.manualTypeRaw == nil {
                trailingGapStart = trailingTransport.startTime
                allTps.removeAll { $0 === trailingTransport }
            }
            gaps.append(TimeRange(start: trailingGapStart, end: upperLimit))
        }
        
        // 4. 对每个缺口进行处理
        // 获取当天所有已忽略/已删除的足迹，避免重构时被 gap filling 重新生成
        let ignoredFpDesc = FetchDescriptor<Footprint>(predicate: #Predicate<Footprint> {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusValue == "ignored"
        })
        let ignoredFps = (try? context.fetch(ignoredFpDesc)) ?? []
        let deletedTransportRanges = fetchDeletedTransportRanges(from: startOfDay, to: endOfDay, in: context)
        
        let filteredGaps = gaps.filter { gap in
            let overlapsIgnored = ignoredFps.contains { ignored in
                let overlapStart = max(gap.start, ignored.startTime)
                let overlapEnd = min(gap.end, ignored.endTime)
                if overlapEnd > overlapStart {
                    let overlapDuration = overlapEnd.timeIntervalSince(overlapStart)
                    let gapDuration = gap.end.timeIntervalSince(gap.start)
                    return overlapDuration > 300 || (overlapDuration / gapDuration) > 0.5
                }
                return false
            }
            // 已有交通两端的很短边角不能再次交给 gap/processPoints 推断，
            // 否则同一路线会从已有记录的另一侧重新切出第二条交通。
            // 不能仅因缺口的一端靠近交通就丢弃整个后续缺口：例如 10:11
            // 的交通结束、10:22 开始的缺口会一直延续到傍晚；旧逻辑会把
            // 数小时的停留和返程一并跳过，只有手动重生成（先删交通）才出现。
            let isShortEndpointSliver = gap.end.timeIntervalSince(gap.start) <= 10 * 60
            let touchesExistingTransport = isShortEndpointSliver && allTps.contains { transport in
                let beforeExisting = abs(gap.end.timeIntervalSince(transport.startTime)) <= 10 * 60
                let afterExisting = abs(gap.start.timeIntervalSince(transport.endTime)) <= 10 * 60
                return beforeExisting || afterExisting
            }
            return !overlapsIgnored
                && !touchesExistingTransport
                && !overlapsDeletedTransportOverride(start: gap.start, end: gap.end, deletedRanges: deletedTransportRanges)
        }

        print("[TimelineAuto] \(startOfDay): gaps=\(gaps.count), eligible=\(filteredGaps.count), ignoredFootprints=\(ignoredFps.count), deletedTransportRanges=\(deletedTransportRanges.count)")

        for gap in filteredGaps {
            if Task.isCancelled { break }
            
            // 过滤该缺口内的点位
            let gapPoints = allRawPoints.filter { point in
                if point.timestamp < gap.start || point.timestamp > gap.end { return false }
                // 核心修复：过滤精度极差或无效的点，防止 GPS 漂移产生虚假交通
                if point.horizontalAccuracy <= 0 || point.horizontalAccuracy > AppConfig.shared.habitAnalysisAccuracyThreshold { return false }
                return true
            }
            var sortedGapPoints = gapPoints.sorted(by: { $0.timestamp < $1.timestamp })

            // 定位中断时当天开头可能只剩零星几个静止点（例如凌晨只有一个点，
            // 下一次有点位已是出发时刻）。当天第一段交通之前的这段时间显然是
            // 出发前停留：以第一个点的位置补一个“出发时刻”边界点，让停留照常经
            // processPoints 生成并延续到交通开始。只用于当天开头的缺口：日中
            // 两段记录之间的缺口补出停留后，会被延长逻辑并入前面的停留并连带
            // 改写已有交通。
            if gap.start == startOfDay,
               let first = sortedGapPoints.first,
               allTps.contains(where: { $0.startTime == gap.end }),
               sortedGapPoints.allSatisfy({ $0.distance(from: first) < AppConfig.shared.stayDistanceThreshold }),
               let last = sortedGapPoints.last, last.timestamp < gap.end {
                sortedGapPoints.append(TimelineBuilder.locationWithTimestamp(from: first, timestamp: gap.end))
            }

            if sortedGapPoints.count >= 2 {
                await processPoints(
                    points: sortedGapPoints,
                    date: date,
                    context: context,
                    preferredAuto: preferredAuto,
                    preferredCycling: preferredCycling,
                    preferredTransport: preferredRoadTransport,
                    deletedTransportRanges: deletedTransportRanges
                )
            }
        }
        
        
        // 5. 后置清理：合并可能因分片产生的小碎块，补齐微小缝隙
        await splitFootprintsByTransports(for: date, in: context)
        await mergeConsecutiveFootprints(for: date, in: context, allRawPoints: allRawPoints, threshold: AppConfig.shared.mergeDistanceThreshold)
        // Remove duplicate proposals before ordinary merging can concatenate
        // their routes and count the same journey twice.
        await removeDuplicateRouteTransports(for: date, in: context)
        await mergeConsecutiveTransports(for: date, in: context, preferredAuto: preferredAuto, preferredCycling: preferredCycling, preferredTransport: preferredRoadTransport)
        await fillGapsBetweenItems(for: date, in: context, allRawPoints: allRawPoints, preferredAuto: preferredAuto, preferredCycling: preferredCycling, preferredTransport: preferredRoadTransport)
        await removeDuplicateRouteTransports(for: date, in: context)
        await snapTransportsToFootprints(for: date, in: context, allRawPoints: allRawPoints)
        // ----------------------------------------------------
        
        
        
        // 按用户要求：在此处（重置最后）调用合并逻辑
        if runConsolidation {
#if !WIDGET_EXTENSION
            await LocationManager.consolidateStoredFootprints(in: context, targetDate: date)
            
            // 核心修复：合并或删除了足迹后，会产生新的缺口。
            // 之前尝试手动调用 fillGapsBetweenItems，但无法处理所有边界情况（如末尾缺口、需 processPoints 处理的复杂缺口）。
            // 最完美的方案是：直接模拟一次“下拉刷新”（即再跑一次 runConsolidation: false 的 syncDay），
            // 这保证了重新生成的结果与下拉刷新后完全一致！
            _ = await syncDayContents(date: date, in: context, runConsolidation: false)
            
#endif
        }
        
        // Recheck the final persisted metrics after route repair, merging,
        // endpoint alignment and consolidation. Earlier classification may
        // have used a shorter route or a longer interval.
        _ = repairImpossibleAutomaticTransportTypes(
            (try? context.fetch(tpDesc)) ?? [],
            in: context,
            preferredAuto: preferredAuto,
            preferredCycling: preferredCycling,
            preferredTransport: preferredRoadTransport
        )

        // 优先同步解析当天的地点，这样 indicator 结束时地点都已经解析完了
        await resolveAddresses(for: date, in: context)

        return true
    }


    private static func mergeConsecutiveTransports(for date: Date, in context: ModelContext, preferredAuto: TransportType = .car, preferredCycling: TransportType = .bicycle, preferredTransport: TransportType? = nil) async {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        
        let descriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        
        let tps = (try? context.fetch(descriptor)) ?? []
        guard tps.count >= 2 else { return }

        let deletedTransportRanges = fetchDeletedTransportRanges(from: startOfDay, to: endOfDay, in: context)
        
        var i = 0
        while i < tps.count - 1 {
            let current = tps[i]
            let next = tps[i+1]
            
            let gap = next.startTime.timeIntervalSince(current.endTime)
            
            // --- 核心修复：要合并两段交通，必须确保中间没有足迹 ---
            // 注意：在 #Predicate 中不能直接访问 external object 的属性，需要先本地化变量
            let cEnd = current.endTime
            let nStart = next.startTime
            let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
                $0.startTime >= cEnd && $0.startTime < nStart && $0.statusValue != "ignored"
            })
            let hasFpBetween = ((try? context.fetch(fpDesc))?.count ?? 0) > 0
            
            // --- 核心修复：基于“分类兼容性”的智能合并 ---
            // 不再死板地要求 typeRaw 完全一致，而是看它们是否属于同一个大类
            func getCategory(_ type: TransportType) -> Int {
                switch type {
                case .slow, .running: return 1 // 步行/跑步类
                case .bicycle, .ebike: return 2 // 骑行类
                case .motorcycle, .bus, .car: return 3 // 车载类
                case .subway, .train, .airplane, .ship: return 4 // 长途/轨道类
                }
            }
            
            let currentType = TransportType(rawValue: current.typeRaw) ?? .slow
            let nextType = TransportType(rawValue: next.typeRaw) ?? .slow
            
            // A manual transport owns its entire interval, not merely its
            // vehicle type.  Do not let periodic consolidation merge it with
            // an adjacent automatic segment, even when their types match.
            if current.manualTypeRaw != nil || next.manualTypeRaw != nil {
                i += 1
                continue
            }
            
            // 首尾几乎无缝衔接（不到1分钟）且中间没有足迹打断，说明这段路上人
            // 根本没有停下来过——物理上不可能中途"下车走两步再上车"，类别不
            // 同大概率只是速度算出来卡在分类阈值边缘被误判（例如电动车刚起步
            // 遇红灯，均速被拖到步行区间）。这种情况下放行合并，交给下面
            // 1937-1951行的重新分类逻辑按合并后的整段速度重判类型，而不是让
            // "类别必须相同"卡住合并，把一趟连续行程硬生生拆成步行+电动车。
            let isImmediatelyAdjacent = gap >= -60 && gap <= 60
            let isCompatible = getCategory(currentType) == getCategory(nextType) || (isImmediatelyAdjacent && !hasFpBetween)

            // If they are less than 15 minutes apart and no footprint in between, merge them!
            let crossesDeletedTransport = overlapsDeletedTransportOverride(
                start: min(current.startTime, next.startTime),
                end: max(current.endTime, next.endTime),
                deletedRanges: deletedTransportRanges
            )
            if gap >= -60 && gap <= 900 && !hasFpBetween && isCompatible && !crossesDeletedTransport {
                current.endTime = max(current.endTime, next.endTime)
                current.distance += next.distance
                let duration = current.endTime.timeIntervalSince(current.startTime)
                current.averageSpeed = duration > 0 ? current.distance / duration : 0
                // --- 异步获取合并段的健康和传感器数据 ---
                #if !WIDGET_EXTENSION
                let mergedMetrics = await HealthManager.shared.fetchMetrics(from: current.startTime, to: current.endTime)
#else
                let mergedMetrics = (steps: 0, distance: 0.0, floors: 0)
#endif
                #if !WIDGET_EXTENSION
                let mergedMotionType = await HealthManager.shared.queryMostFrequentActivity(from: current.startTime, to: current.endTime)
#else
                let mergedMotionType = MotionType.unknown
#endif
                let mergedPoints = ((try? JSONDecoder().decode([CodableCoordinate].self, from: current.pointsData)) ?? []) +
                    ((try? JSONDecoder().decode([CodableCoordinate].self, from: next.pointsData)) ?? [])
                let mergedPointCount = mergedPoints.count
                let mergedObservedPointCount = mergedPoints.filter { $0.isSyntheticPadding != true }.count
                
                // 核心修复：如果其中一段有手动设置的类型，合并后优先继承手动类型，防止被自动识别覆盖
                if current.manualTypeRaw == nil && next.manualTypeRaw != nil {
                    current.manualTypeRaw = next.manualTypeRaw
                    current.typeRaw = next.typeRaw
                } else if current.manualTypeRaw == nil {
                    // 只有在两段都没有手动干预的情况下，才重新自动识别
                    current.typeRaw = TransportType.from(
                        speed: current.averageSpeed,
                        motionType: mergedMotionType,
                        stepCount: mergedMetrics.steps,
                        walkingDistance: mergedMetrics.distance,
                        floorsClimbed: mergedMetrics.floors,
                        duration: current.endTime.timeIntervalSince(current.startTime),
                        distanceMeters: current.distance,
                        pointCount: mergedPointCount,
                        observedPointCount: mergedObservedPointCount,
                        preferredAutomotive: preferredAuto,
                        preferredCycling: preferredCycling,
                        preferredTransport: preferredTransport
                    ).rawValue
                }
                
                if let decodedCurrent = try? JSONDecoder().decode([CodableCoordinate].self, from: current.pointsData),
                   let decodedNext = try? JSONDecoder().decode([CodableCoordinate].self, from: next.pointsData) {
                    let combined = decodedCurrent + decodedNext
                    if let newPtsData = try? JSONEncoder().encode(combined) {
                        current.pointsData = newPtsData
                    }
                }
                
                current.stepCount = (current.stepCount ?? 0) + (next.stepCount ?? 0)
                
                if next.endLocation != "终点" && next.endLocation != "正在获取位置..." && !next.endLocation.isEmpty {
                    current.endLocation = next.endLocation
                }
                
                context.delete(next)
                // 移除此处 save，统一在 syncDay 末尾 save，大幅减少 UI 抖动
                
                // 递归调用时必须透传偏好参数，否则会使用默认值导致类型“乱掉”
                await mergeConsecutiveTransports(for: date, in: context, preferredAuto: preferredAuto, preferredCycling: preferredCycling, preferredTransport: preferredTransport)
                return
            }
            i += 1
        }
    }

    /// Post-pass safety net for records that predate (or otherwise slipped past)
    /// the route-coverage check in `isSameAutomaticTrip`/`equivalentTransport`:
    /// a short "边角料" fragment left sitting next to the longer transport whose
    /// route already covers it. Unlike `mergeConsecutiveTransports`, this never
    /// sums distance/points across a cluster — a discarded record's route is
    /// already covered by the survivor's, so summing would double count the
    /// same physical distance and inflate the merged trip's length.
    ///
    /// Clusters are built by chaining `isSameAutomaticTrip` across ORIGINAL,
    /// untouched records (walk~main, then main~car) rather than by
    /// merging pairs one at a time and re-comparing against an already-widened
    /// survivor: widening a survivor's time bounds before the next comparison
    /// would make it look temporally far from a later bookend it should still
    /// absorb, breaking `isSameAutomaticTrip`'s 20-minute proximity guard.
    static func removeDuplicateRouteTransports(for date: Date, in context: ModelContext) async {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!

        let descriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        let fetchedTransports = (try? context.fetch(descriptor)) ?? []
        let tps = preservingAutomaticRoutesOutsideManualIntervals(fetchedTransports, in: context)
        guard tps.count >= 2 else { return }

        let manualTransports = tps.filter { $0.manualTypeRaw != nil }
        // Duplicate relationships are transitive across the complete route and
        // its independently generated head/tail fragments. Comparing only with
        // the last item in a sorted cluster misses the tail when the order is
        // [complete route, head fragment, tail fragment], because head and tail
        // do not overlap each other. Build connected components from the
        // original, unmodified records so any shared complete route joins them.
        var parents = Array(tps.indices)

        func root(of index: Int) -> Int {
            var current = index
            while parents[current] != current {
                current = parents[current]
            }
            return current
        }

        for firstIndex in tps.indices {
            guard tps[firstIndex].manualTypeRaw == nil else { continue }
            for secondIndex in tps.index(after: firstIndex)..<tps.endIndex {
                guard tps[secondIndex].manualTypeRaw == nil,
                      !manualTransports.contains(where: { manual in
                          let pairStart = min(tps[firstIndex].startTime, tps[secondIndex].startTime)
                          let pairEnd = max(tps[firstIndex].endTime, tps[secondIndex].endTime)
                          return manual.startTime < pairEnd && manual.endTime > pairStart
                      }),
                      isSameAutomaticTrip(tps[firstIndex], tps[secondIndex]) else { continue }
                let firstRoot = root(of: firstIndex)
                let secondRoot = root(of: secondIndex)
                if firstRoot != secondRoot {
                    parents[secondRoot] = firstRoot
                }
            }
        }

        var clustersByRoot: [Int: [TransportRecord]] = [:]
        for index in tps.indices {
            clustersByRoot[root(of: index), default: []].append(tps[index])
        }

        for cluster in clustersByRoot.values where cluster.count > 1 {
            guard let survivor = cluster.max(by: { hasBetterObservedRoute($1, than: $0) }) else { continue }
            let startTime = cluster.map(\.startTime).min() ?? survivor.startTime
            let endTime = cluster.map(\.endTime).max() ?? survivor.endTime
            survivor.startTime = automaticTransportStart(
                survivor, proposedStart: startTime, trustedStart: survivor.startTime
            )
            survivor.endTime = endTime
            let duration = endTime.timeIntervalSince(survivor.startTime)
            survivor.averageSpeed = duration > 0 ? survivor.distance / duration : 0
            if let earliest = cluster.min(by: { $0.startTime < $1.startTime }), earliest !== survivor,
               earliest.startLocation != "起点", earliest.startLocation != "正在获取位置...", !earliest.startLocation.isEmpty {
                survivor.startLocation = earliest.startLocation
            }
            if let latest = cluster.max(by: { $0.endTime < $1.endTime }), latest !== survivor,
               latest.endLocation != "终点", latest.endLocation != "正在获取位置...", !latest.endLocation.isEmpty {
                survivor.endLocation = latest.endLocation
            }
            for record in cluster where record !== survivor {
                context.delete(record)
            }
        }
    }

    private static func fillGapsBetweenItems(for date: Date, in context: ModelContext, allRawPoints: [CLLocation] = [], preferredAuto: TransportType = .car, preferredCycling: TransportType = .bicycle, preferredTransport: TransportType? = nil) async {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        
        let allPlaces = (try? context.fetch(FetchDescriptor<Place>())) ?? []
        
        let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusValue != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        var fps = (try? context.fetch(fpDesc)) ?? []
        
        // 核心修复：支持跨天长距离交通的生成
        // 查找当天的第一条和最后一条足迹，分别向外延伸找一条相邻的跨天足迹
        if let firstFp = fps.first {
            let limitTime = firstFp.startTime
            var prevDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
                $0.endTime <= limitTime && $0.statusValue != "ignored"
            }, sortBy: [SortDescriptor(\.endTime, order: .reverse)])
            prevDesc.fetchLimit = 1
            if let prevFp = try? context.fetch(prevDesc).first {
                fps.insert(prevFp, at: 0)
            }
        }
        
        if let lastFp = fps.last {
            let limitTime = lastFp.endTime
            var nextDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
                $0.startTime >= limitTime && $0.statusValue != "ignored"
            }, sortBy: [SortDescriptor(\.startTime, order: .forward)])
            nextDesc.fetchLimit = 1
            if let nextFp = try? context.fetch(nextDesc).first {
                fps.append(nextFp)
            }
        }
        
        guard fps.count >= 2 else { return }
        
        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        let tps = (try? context.fetch(tpDesc)) ?? []
        
        guard !fps.isEmpty || !tps.isEmpty else { return }
        let deletedTransportRanges = fetchDeletedTransportRanges(from: startOfDay, to: endOfDay, in: context)
        
        struct OccupiedRange {
            let start: Date
            let end: Date
            let startLoc: CLLocationCoordinate2D
            let endLoc: CLLocationCoordinate2D
            let startName: String
            let endName: String
            /// Preserve this while coalescing overlaps: a no-sample gap next
            /// to an existing transport is not evidence of another trip.
            let includesTransport: Bool
        }
        
        var ranges: [OccupiedRange] = []
        for f in fps {
            let locName = getSimplifiedLocationName(for: f, allPlaces: allPlaces)
            let coord = CLLocationCoordinate2D(latitude: f.latitude, longitude: f.longitude)
            ranges.append(OccupiedRange(start: f.startTime, end: f.endTime, startLoc: coord, endLoc: coord, startName: locName, endName: locName, includesTransport: false))
        }
        
        for t in tps {
            var sLoc = CLLocationCoordinate2D(latitude: 0, longitude: 0)
            var eLoc = CLLocationCoordinate2D(latitude: 0, longitude: 0)
            if let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: t.pointsData), let first = decoded.first, let last = decoded.last {
                sLoc = CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon)
                eLoc = CLLocationCoordinate2D(latitude: last.lat, longitude: last.lon)
            }
            ranges.append(OccupiedRange(start: t.startTime, end: t.endTime, startLoc: sLoc, endLoc: eLoc, startName: t.startLocation, endName: t.endLocation, includesTransport: true))
        }
        
        ranges.sort { $0.start < $1.start }
        
        var merged: [OccupiedRange] = []
        for r in ranges {
            if merged.isEmpty {
                merged.append(r)
            } else {
                let last = merged.last!
                if r.start <= last.end.addingTimeInterval(1) { // overlap or contiguous
                    let newEnd = max(last.end, r.end)
                    let newEndLoc = r.end > last.end ? r.endLoc : last.endLoc
                    let newEndName = r.end > last.end ? r.endName : last.endName
                    merged[merged.count - 1] = OccupiedRange(start: last.start, end: newEnd, startLoc: last.startLoc, endLoc: newEndLoc, startName: last.startName, endName: newEndName, includesTransport: last.includesTransport || r.includesTransport)
                } else {
                    merged.append(r)
                }
            }
        }
        
        for i in 0..<(merged.count - 1) {
            let current = merged[i]
            let next = merged[i+1]
            let gapStart = current.end
            let gapEnd = next.start
            let duration = gapEnd.timeIntervalSince(gapStart)
            
            if duration > 0 {
                if overlapsDeletedTransportOverride(start: gapStart, end: gapEnd, deletedRanges: deletedTransportRanges) {
                    continue
                }

                let loc1 = CLLocation(latitude: current.endLoc.latitude, longitude: current.endLoc.longitude)
                let loc2 = CLLocation(latitude: next.startLoc.latitude, longitude: next.startLoc.longitude)
                let straightDist = loc1.distance(from: loc2)
                
                // --- 核心修复：桥接缝隙时，优先查看该时段是否有原始轨迹点 ---
                let gapPoints = allRawPoints.filter { $0.timestamp >= gapStart && $0.timestamp <= gapEnd }
                // Do not turn an unobserved connector into a second trip when
                // it touches a recorded transport. Its endpoints come from a
                // previous reconstruction pass and can be a stale version of
                // that same route; without samples there is no evidence of a
                // separate journey.
                guard !gapPoints.isEmpty || (!current.includesTransport && !next.includesTransport) else {
                    continue
                }
                let pathDist: Double
                let pts: [CodableCoordinate]
                
                var actualStartTime = gapStart
                var actualEndTime = gapEnd
                
                if !gapPoints.isEmpty {
                    // The first point in a gap can be the final stationary
                    // heartbeat from hours earlier. It is useful as synthetic
                    // map padding, but it must not become the trip start time.
                    let observation = transportObservationAfterDormantGap(gapPoints)
                    let observedTransportPoints = observation.points
                    guard !observedTransportPoints.isEmpty else { continue }
                    var routePoints = observedTransportPoints.map { CodableCoordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude, timestamp: $0.timestamp) }
                    let startCoord = CodableCoordinate(
                        lat: current.endLoc.latitude,
                        lon: current.endLoc.longitude,
                        timestamp: current.end,
                        isSyntheticPadding: true,
                        isStableStayBoundary: !current.includesTransport
                    )
                    if !current.includesTransport {
                        routePoints = TimelineBuilder.anchoringAutomaticTransportStart(routePoints, at: startCoord)
                        if routePoints.first?.isStableStayBoundary != true {
                            routePoints.insert(startCoord, at: 0)
                        }
                    } else if TimelineBuilder.shouldAttachTransportEndpoint(pathEndpoint: routePoints.first, footprint: startCoord) {
                        routePoints.insert(startCoord, at: 0)
                    }
                    let endCoord = CodableCoordinate(
                        lat: next.startLoc.latitude,
                        lon: next.startLoc.longitude,
                        timestamp: next.start,
                        isSyntheticPadding: true,
                        isStableStayBoundary: !next.includesTransport
                    )
                    if TimelineBuilder.shouldAttachTransportEndpoint(pathEndpoint: routePoints.last, footprint: endCoord) {
                        routePoints.append(endCoord)
                    }
                    pathDist = TimelineBuilder.calculatePathDistance(routePoints)
                    pts = routePoints
                    
                    // Regardless of trip length, the displayed duration starts
                    // at the first fix received after departure. The older stay
                    // endpoint remains synthetic route padding only.
                    actualStartTime = observation.inferredStartTime
                    actualEndTime = observedTransportPoints.last!.timestamp
                } else {
                    pathDist = straightDist
                    pts = [CodableCoordinate(
                               lat: current.endLoc.latitude,
                               lon: current.endLoc.longitude,
                               timestamp: current.end,
                               isSyntheticPadding: true,
                               isStableStayBoundary: !current.includesTransport
                           ),
                           CodableCoordinate(
                               lat: next.startLoc.latitude,
                               lon: next.startLoc.longitude,
                               timestamp: next.start,
                               isSyntheticPadding: true,
                               isStableStayBoundary: !next.includesTransport
                           )]
                    // With no observed route, the whole footprint-to-footprint
                    // gap is not evidence of a trip. Bias the uncertain start
                    // toward arrival using a conservative minimum trip pace.
                    let estimatedTripTime = straightDist / max(
                        AppConfig.shared.transportUnobservedMinSpeed,
                        AppConfig.shared.transportDepartureMinimumSpeed
                    )
                    actualStartTime = max(gapStart, gapEnd.addingTimeInterval(-estimatedTripTime))
                }


                // 没有原始点并不等于没有出行：地铁、地下停车场等会让 GPS 完全中断。
                // 只要两端足迹之间存在足够的位移和时间，且用户没有删除过该区间的交通，
                // 就以两端足迹补一段直线交通。删除覆盖仍是用户明确的“不生成”边界。
                if pathDist > AppConfig.shared.transportMinDistanceThreshold
                    && !overlapsDeletedTransportOverride(start: actualStartTime, end: actualEndTime, deletedRanges: deletedTransportRanges) {
                    // The displayed interval is trimmed to the first/last raw
                    // movement point above.  Classification must use that same
                    // interval: dividing by the larger footprint-to-footprint
                    // gap can label a 2 km / 2 min route as walking.
                    let routeDuration = actualEndTime.timeIntervalSince(actualStartTime)
                    guard routeDuration > 0 else { continue }
                    // 缝隙桥接出的短促交通同样要过最短时长门槛，避免上一段交通的尾部轨迹
                    // 被重复识别成一段新的交通。
                    guard routeDuration >= AppConfig.shared.transportMinDurationThreshold else { continue }
                    let ptsData = (try? JSONEncoder().encode(pts)) ?? Data()
                    let speed = pathDist / routeDuration
                    let currentLocName = current.endName
                    let nextLocName = next.startName
                    
                    // --- 异步获取健康和传感器数据 ---
                    #if !WIDGET_EXTENSION
                let metrics = await HealthManager.shared.fetchMetrics(from: actualStartTime, to: actualEndTime)
#else
                let metrics = (steps: 0, distance: 0.0, floors: 0)
#endif
                    #if !WIDGET_EXTENSION
                let motionType = await HealthManager.shared.queryMostFrequentActivity(from: actualStartTime, to: actualEndTime)
#else
                let motionType = MotionType.unknown
#endif
                    let determinedType = TransportType.from(
                        speed: speed,
                        motionType: motionType,
                        stepCount: metrics.steps,
                        walkingDistance: metrics.distance,
                        floorsClimbed: metrics.floors,
                        duration: routeDuration,
                        distanceMeters: pathDist,
                        pointCount: pts.count,
                        observedPointCount: pts.filter { $0.isSyntheticPadding != true }.count,
                        preferredAutomotive: preferredAuto,
                        preferredCycling: preferredCycling,
                        preferredTransport: preferredTransport
                    )
                    
                    let tp = TransportRecord(
                        day: startOfDay,
                        startTime: actualStartTime,
                        endTime: actualEndTime,
                        startLocation: currentLocName,
                        endLocation: nextLocName,
                        typeRaw: determinedType.rawValue,
                        distance: pathDist,
                        averageSpeed: speed,
                        pointsData: ptsData,
                        stepCount: metrics.steps
                    )
                    // This gap-filling path runs independently from the normal
                    // point segmentation below.  It must use the same overlap
                    // guard, otherwise the two paths can save the same route
                    // under different inferred transport modes.
                    insertAutomaticallyDetectedTransport(tp, startOfDay: startOfDay, context: context)
                }
            }
        }
    }
    
    @MainActor
    static func refreshTransportRoutesForDay(date: Date, in context: ModelContext) async {
        // Snap on a background context; commit the caller's edits first so the
        // background pass sees them.
        if context.hasChanges { try? context.save() }
        let container = context.container
        await Task.detached(priority: .userInitiated) {
            let allRawPoints = RawLocationStore.shared.loadAllDevicesLocations(for: date)
            let workingContext = ModelContext(container)
            await snapTransportsToFootprints(for: date, in: workingContext, allRawPoints: allRawPoints)
            try? workingContext.save()
        }.value
    }
    
    static func snapTransportsToFootprints(for date: Date, in context: ModelContext, allRawPoints: [CLLocation] = []) async {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        
        let allPlaces = (try? context.fetch(FetchDescriptor<Place>())) ?? []
        
        let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay
        }, sortBy: [SortDescriptor(\.startTime)])
        guard let allFootprints = try? context.fetch(fpDesc) else { return }
        let fps = allFootprints.filter { $0.status != .ignored }
        
        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        guard let tps = try? context.fetch(tpDesc) else { return }
        let deletedRanges = fetchDeletedTransportRanges(from: startOfDay, to: endOfDay, in: context)
        
        for tp in tps {
            guard tp.manualTypeRaw == nil else { continue }
            var changed = false
            var decodedPoints: [CodableCoordinate] = []
            if let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: tp.pointsData) {
                decodedPoints = decoded
            }
            
            var alignedPreviousFootprint: Footprint?
            var alignedNextFootprint: Footprint?
            
            if let prevFp = fps.last(where: { $0.endTime <= tp.startTime + AppConfig.shared.snapTimeBuffer }) {
                let gap = tp.startTime.timeIntervalSince(prevFp.endTime)
                let crossesTransport = tps.contains {
                    $0 !== tp && $0.startTime < tp.startTime && $0.endTime > prevFp.endTime
                }
                if gap >= 0 && !crossesTransport {
                    // A long low-power silence is exactly when the first
                    // observed moving fix can be far from the real origin.
                    // Keep the inferred trip time, but anchor its geometry and
                    // location name to the nearest preceding stay.
                    let locName = getSimplifiedLocationName(for: prevFp, allPlaces: allPlaces)
                    if !locName.isEmpty && locName != "某地" {
                        tp.startLocation = locName
                    }
                    alignedPreviousFootprint = prevFp
                    // The same origin link that anchors the route also closes
                    // the ongoing stay. A sparse heartbeat is an observation,
                    // not a departure boundary; keep the trip's inferred time.
                    if calendar.isDate(prevFp.startTime, inSameDayAs: tp.startTime),
                       !allFootprints.contains(where: {
                           $0.footprintID != prevFp.footprintID
                               && $0.startTime < tp.startTime && $0.endTime > prevFp.endTime
                       }),
                       !overlapsDeletedTransportOverride(start: prevFp.endTime, end: tp.startTime, deletedRanges: deletedRanges),
                       canContinueStayUntilDeparture(prevFp, departure: tp.startTime,
                                                     route: decodedPoints, rawPoints: allRawPoints) {
                        prevFp.endTime = tp.startTime
                        prevFp.duration = prevFp.endTime.timeIntervalSince(prevFp.startTime)
                    }
                    changed = true
                }
            }
            
            if let nextFp = fps.first(where: { $0.startTime >= tp.endTime - AppConfig.shared.snapTimeBuffer }) {
                let gap = nextFp.startTime.timeIntervalSince(tp.endTime)
                let crossesTransport = tps.contains {
                    $0 !== tp && $0.endTime > tp.endTime && $0.startTime < nextFp.startTime
                }
                if gap >= 0 && gap < AppConfig.shared.transportAlignmentThreshold && !crossesTransport {
                    // 核心修复：只更新终点的位置名称和坐标，不修改 endTime
                    // 保持 endTime 为轨迹最后一个移动点的时间
                    let locName = getSimplifiedLocationName(for: nextFp, allPlaces: allPlaces)
                    if !locName.isEmpty && locName != "某地" {
                        tp.endLocation = locName
                    }
                    alignedNextFootprint = nextFp
                    changed = true
                }
            }
            
            let rawRoute = repairedTransportRoute(
                from: allRawPoints,
                // A record owns only the raw points inside its displayed time
                // interval.  Footprints may contribute a synthetic endpoint
                // below, but must never expand this query: doing so made a
                // 19:20–19:24 record redraw the whole 19:03–19:20 route.
                start: tp.startTime,
                end: tp.endTime,
                previousFootprint: alignedPreviousFootprint
            )
            if rawRoute.count >= 2 {
                decodedPoints = rawRoute.map {
                    CodableCoordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude, timestamp: $0.timestamp)
                }
                changed = true
            }
            
            if let prevFp = alignedPreviousFootprint {
                let fpCoord = CodableCoordinate(
                    lat: prevFp.latitude,
                    lon: prevFp.longitude,
                    timestamp: prevFp.endTime,
                    isSyntheticPadding: true,
                    isStableStayBoundary: true
                )
                decodedPoints = TimelineBuilder.anchoringAutomaticTransportStart(decodedPoints, at: fpCoord)
                if decodedPoints.first?.isStableStayBoundary != true {
                    decodedPoints.insert(fpCoord, at: 0)
                }
            }
            
            if let nextFp = alignedNextFootprint {
                let fpCoord = CodableCoordinate(
                    lat: nextFp.latitude,
                    lon: nextFp.longitude,
                    timestamp: nextFp.startTime,
                    isSyntheticPadding: true,
                    isStableStayBoundary: true
                )
                if TimelineBuilder.shouldAttachTransportEndpoint(pathEndpoint: decodedPoints.last, footprint: fpCoord) &&
                    decodedPoints.last?.isStableStayBoundary != true {
                    decodedPoints.append(fpCoord)
                }
            }
            
            if changed {
                if let newPtsData = try? JSONEncoder().encode(decodedPoints) {
                    tp.pointsData = newPtsData
                }
                tp.distance = TimelineBuilder.calculatePathDistance(decodedPoints)
                let duration = tp.endTime.timeIntervalSince(tp.startTime)
                if duration > 0 {
                    tp.averageSpeed = tp.distance / duration
                }
            }
        }
    }
    
    /// Extend an established automatic stay only when the departing route is
    /// linked to that stay and the intervening samples contain no journey.
    /// Synthetic origin padding establishes the link, never the trip's time.
    static func canContinueStayUntilDeparture(
        _ footprint: Footprint, departure: Date,
        route: [CodableCoordinate], rawPoints: [CLLocation]
    ) -> Bool {
        guard (footprint.status != .manual || footprint.allowsAutomaticDurationExtension),
              footprint.status != .ignored,
              departure > footprint.endTime,
              footprint.endTime.timeIntervalSince(footprint.startTime) >= AppConfig.shared.stayDurationThreshold,
              let origin = route.first,
              origin.isStableStayBoundary == true || origin.isSyntheticPadding != true else { return false }
        let center = CLLocation(latitude: footprint.latitude, longitude: footprint.longitude)
        let originLocation = CLLocation(latitude: origin.lat, longitude: origin.lon)
        guard originLocation.distance(from: center) < AppConfig.shared.stayDistanceThreshold,
              route.contains(where: { $0.isSyntheticPadding != true && $0.timestamp != nil }) else { return false }
        let gapPoints = TimelineBuilder.extractPoints(from: rawPoints, start: footprint.endTime, end: departure)
        let stay = TimelineBuilder.convertToFootprintLite(footprint)
        return !TimelineBuilder.hasSignificantMovement(between: stay, and: stay, points: gapPoints)
    }

    private static func repairedTransportRoute(from rawPoints: [CLLocation], start: Date, end: Date, previousFootprint: Footprint?) -> [CLLocation] {
        guard end > start else { return [] }
        var route = rawPoints.filter { point in
            if point.timestamp < start || point.timestamp > end { return false }
            if point.horizontalAccuracy <= 0 || point.horizontalAccuracy > AppConfig.shared.habitAnalysisAccuracyThreshold { return false }
            return true
        }
        
        guard route.count >= 2 else { return route }
        
        if let previousFootprint {
            let center = CLLocation(latitude: previousFootprint.latitude, longitude: previousFootprint.longitude)
            let exitRadius = min(AppConfig.shared.stayDistanceThreshold * 0.4, 80.0)
            if let exitIndex = route.firstIndex(where: { $0.distance(from: center) >= exitRadius }) {
                let startIndex = max(route.startIndex, route.index(before: exitIndex))
                route = Array(route[startIndex...])
            }
        }
        
        return route
    }

    static func hasTransportSizedMovementAfterPrematureEnd(
        recordEnd: Date, footprintStart: Date, footprintEnd: Date,
        rawPoints: [CLLocation]
    ) -> Bool {
        let windowEnd: Date
        if footprintStart > recordEnd {
            // The first automatic trip ended before the later stay began.
            windowEnd = footprintStart
        } else {
            // The provisional stay itself began too early. Only inspect the
            // first five minutes: movement after a valid five-minute stay is
            // a new trip and must not invalidate that stay.
            windowEnd = min(footprintEnd,
                            footprintStart.addingTimeInterval(AppConfig.shared.stayDurationThreshold))
        }
        guard windowEnd > recordEnd else { return false }
        let evidence = rawPoints.filter {
            $0.timestamp > recordEnd && $0.timestamp <= windowEnd
                && $0.horizontalAccuracy > 0
                && $0.horizontalAccuracy <= AppConfig.shared.habitAnalysisAccuracyThreshold
        }
        guard evidence.count >= 2 else { return false }
        return TimelineBuilder.calculateMaxDiameter(evidence.map(\.coordinate))
            >= AppConfig.shared.transportMinDistanceThreshold
    }

    private static func reopenPrematureAutomaticTransportEnds(
        transports: [TransportRecord], footprints: [Footprint],
        rawPoints: [CLLocation], context: ModelContext
    ) -> Bool {
        var changed = false
        var removedTransportIDs = Set<UUID>()
        var removedFootprintIDs = Set<UUID>()
        let sortedFootprints = footprints.sorted { $0.startTime < $1.startTime }

        for record in transports where record.manualTypeRaw == nil && record.statusRaw != "ignored" {
            guard !removedTransportIDs.contains(record.recordID),
                  let next = sortedFootprints.first(where: {
                      !removedFootprintIDs.contains($0.footprintID)
                          && $0.status != .ignored
                          && $0.endTime > record.endTime
                          && $0.startTime <= record.endTime.addingTimeInterval(AppConfig.shared.gapFillingThreshold)
                  }),
                  next.status != .manual,
                  !next.isAddressEditedByHand,
                  next.isHighlight != true,
                  next.photoAssetIDs.isEmpty,
                  (next.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !next.allowsAutomaticDurationExtension,
                  hasTransportSizedMovementAfterPrematureEnd(
                    recordEnd: record.endTime, footprintStart: next.startTime,
                    footprintEnd: next.endTime, rawPoints: rawPoints
                  ) else { continue }

            context.delete(record)
            removedTransportIDs.insert(record.recordID)
            // If the automatic stay overlaps the old transport end, it claimed
            // moving samples as stationary. Remove it too; the same sync will
            // reconstruct both items from the complete raw trajectory.
            if next.startTime <= record.endTime.addingTimeInterval(1) {
                context.delete(next)
                removedFootprintIDs.insert(next.footprintID)
            }
            changed = true
        }
        return changed
    }

    private static func getSimplifiedLocationName(for footprint: Footprint, allPlaces: [Place]) -> String {
        if footprint.isAddressEditedByHand, let addr = footprint.address, !addr.isEmpty {
            return addr
        }

        // 1. 优先使用已绑定的 PlaceID
        if let placeID = footprint.placeID, let place = allPlaces.first(where: { $0.placeID == placeID }) {
            return place.name
        }
        
        // 2. 如果没绑定 ID，但在重要地点范围内，也要优先使用地点名
        let coord = CLLocationCoordinate2D(latitude: footprint.latitude, longitude: footprint.longitude)
        let litePlaces = allPlaces.map { TimelineBuilder.convertToPlaceLite($0) }
        if let matched = TimelineBuilder.getPlaceForCoordinate(coord, allPlaces: litePlaces) {
            return matched.name
        }
        
        if let addr = footprint.address, !addr.isEmpty { return addr }
        return "未知位置"
    }

    private static func splitFootprintsByTransports(for date: Date, in context: ModelContext) async {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!

        let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusValue != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        let fps = (try? context.fetch(fpDesc)) ?? []
        guard !fps.isEmpty else { return }

        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        let transports = (try? context.fetch(tpDesc)) ?? []
        guard !transports.isEmpty else { return }

        let minSegment: TimeInterval = 60 // 允许短暂的足迹被保留，只要它们是被交通切割的

        for fp in fps {
            // A manually chosen activity or time range must not be deleted or
            // split by a stale automatic transport proposal.
            guard fp.status != .manual else { continue }
            let hasUserEdits = fp.isAddressEditedByHand
                || !(fp.reason ?? "").isEmpty
                || !fp.photoAssetIDs.isEmpty
                || (fp.isHighlight ?? false)

            let overlaps = transports.compactMap { t -> (start: Date, end: Date)? in
                let s = max(fp.startTime, t.startTime)
                let e = min(fp.endTime, t.endTime)
                return e.timeIntervalSince(s) > 60 ? (s, e) : nil
            }.sorted { $0.start < $1.start }

            guard !overlaps.isEmpty else { continue }

            var blocked: [(start: Date, end: Date)] = []
            for interval in overlaps {
                if var last = blocked.last, interval.start <= last.end.addingTimeInterval(60) {
                    last.end = max(last.end, interval.end)
                    blocked[blocked.count - 1] = last
                } else {
                    blocked.append(interval)
                }
            }

            var segments: [(start: Date, end: Date)] = []
            var cursor = fp.startTime
            for b in blocked {
                if b.start.timeIntervalSince(cursor) >= minSegment {
                    segments.append((cursor, b.start))
                }
                cursor = max(cursor, b.end)
            }
            if fp.endTime.timeIntervalSince(cursor) >= minSegment {
                segments.append((cursor, fp.endTime))
            }

            if segments.isEmpty {
                let isFullyCovered = blocked.first.map { first in
                    first.start <= fp.startTime.addingTimeInterval(60) &&
                    blocked.last!.end >= fp.endTime.addingTimeInterval(-60)
                } ?? false

                if isFullyCovered && !hasUserEdits {
                    context.delete(fp)
                        }
                continue
            }

            if segments.count == 1 {
                let seg = segments[0]
                fp.startTime = seg.start
                fp.endTime = seg.end
                fp.date = calendar.startOfDay(for: seg.start)
                fp.duration = seg.end.timeIntervalSince(seg.start)
                fp.locationHash = "SPLIT_BY_TRANSPORT"
                    continue
            }

            let baseCoords = fp.footprintLocations.isEmpty
                ? [CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)]
                : fp.footprintLocations

            for (idx, seg) in segments.enumerated() {
                let segDuration = seg.end.timeIntervalSince(seg.start)
                if idx == 0 {
                    fp.startTime = seg.start
                    fp.endTime = seg.end
                    fp.date = calendar.startOfDay(for: seg.start)
                    fp.duration = segDuration
                    fp.locationHash = "SPLIT_BY_TRANSPORT"
                    continue
                }

                let newFp = Footprint(
                    date: calendar.startOfDay(for: seg.start),
                    startTime: seg.start,
                    endTime: seg.end,
                    footprintLocations: baseCoords,
                    locationHash: "SPLIT_BY_TRANSPORT",
                    duration: segDuration,
                    reason: nil,
                    status: fp.status,
                    aiScore: fp.aiScore,
                    isHighlight: nil,
                    placeID: fp.placeID,
                    photoAssetIDs: [],
                    address: fp.address,
                    isPlaceSuggestionIgnored: fp.isPlaceSuggestionIgnored,
                    aiAnalyzed: false,
                    isAddressEditedByHand: fp.isAddressEditedByHand,
                    activityTypeValue: fp.activityTypeValue,
                    stepCount: fp.stepCount,
                    walkingDistance: fp.walkingDistance,
                    floorsAscended: fp.floorsAscended
                )
                context.insert(newFp)
            }

        }

    }



    
    static func mergeConsecutiveFootprints(for date: Date, in context: ModelContext, allRawPoints: [CLLocation], threshold: Double = 200) async {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        
        let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusValue != "ignored"
        }, sortBy: [SortDescriptor(\.startTime)])
        
        let fps = (try? context.fetch(descriptor)) ?? []
        let allPlaces = (try? context.fetch(FetchDescriptor<Place>())) ?? []
        guard fps.count >= 2 else { return }
        
        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        })
        let allDayTransports = (try? context.fetch(tpDesc)) ?? []
        
        
        var i = 0
        while i < fps.count - 1 {
            let current = fps[i]
            let next = fps[i+1]

            // 手动分割会把两段都标记为 manual。它们定义了用户明确指定的
            // 时间线边界，自动同步/冷启动重建绝不能再把它们合回去。
            // `.confirmed` 是自动识别足迹的正常状态，不能把它当作手动边界。
            guard current.status != .manual,
                  next.status != .manual else {
                i += 1
                continue
            }
            
            let currentLoc = CLLocation(latitude: current.latitude, longitude: current.longitude)
            let nextLoc = CLLocation(latitude: next.latitude, longitude: next.longitude)
            let dist = currentLoc.distance(from: nextLoc)
            let gap = next.startTime.timeIntervalSince(current.endTime)
            
            // 确定是否为同一逻辑地点
            let isSameLogicalPlace = (current.placeID != nil && current.placeID == next.placeID)
            // 如果两个足迹距离小于阈值，且间隔小于配置的合并时长，则视作同一地点
            let mergeThreshold = isSameLogicalPlace ? max(threshold, AppConfig.shared.samePlaceMergeBonusThreshold) : threshold
            let mergeGapLimit = isSameLogicalPlace ? AppConfig.shared.samePlaceMergeGapThreshold : AppConfig.shared.stayMergeGapThreshold

            // 硬规则：只要两个足迹之间存在有效交通记录，就绝不能合并。
            let cEnd = current.endTime
            let nStart = next.startTime

            let currentIsSameDay = calendar.isDate(current.startTime, inSameDayAs: current.endTime.addingTimeInterval(-0.001))
            let nextIsSameDay = calendar.isDate(next.startTime, inSameDayAs: next.endTime.addingTimeInterval(-0.001))
            guard currentIsSameDay, nextIsSameDay, calendar.isDate(current.startTime, inSameDayAs: next.startTime) else {
                i += 1
                continue
            }
            
            // 核心修复：避免 SwiftData #Predicate 在 Date 比较时的隐式失败，改为内存中匹配
            let hasTransportBetween = allDayTransports.contains { t in
                return t.endTime > cEnd && t.startTime < nStart
            }
            
            if hasTransportBetween {
                i += 1
                continue
            }

            if dist < mergeThreshold && (gap < mergeGapLimit
                || TimelineBuilder.hasStationaryContinuity(current, next, points: allRawPoints)) {
                // Returning to the same place does not erase the journey in
                // between. Apply the shared raw-evidence check before merging.
                if TimelineBuilder.hasRawMovementBetween(current, next, points: allRawPoints) {
                    i += 1
                    continue
                }

                // 如果两个都有照片且地点稍有不同，建议保留独立性，除非距离极近
                let bothHavePhotos = !current.photoAssetIDs.isEmpty && !next.photoAssetIDs.isEmpty
                if bothHavePhotos && dist > AppConfig.shared.stayDistanceThreshold {
                    i += 1
                    continue
                }

                // 合并时间
                current.endTime = max(current.endTime, next.endTime)
                current.duration = current.endTime.timeIntervalSince(current.startTime)
                
                // 合并位置点
                var path = current.footprintLocations
                path.append(contentsOf: next.footprintLocations)
                current.footprintLocations = path
                
                // 合并照片
                if !next.photoAssetIDs.isEmpty {
                    var combinedPhotos = current.photoAssetIDs
                    for pid in next.photoAssetIDs {
                        if !combinedPhotos.contains(pid) { combinedPhotos.append(pid) }
                    }
                    current.photoAssetIDs = combinedPhotos
                }

                // 继承/合并地点信息
                if current.placeID == nil && next.placeID != nil {
                    current.placeID = next.placeID
                    current.address = next.address
                } else if current.placeID != nil && next.placeID == nil {
                    // Keep current
                }

                // 如果当前名称不包含地点名，但已知地点，同步名称
                if let pid = current.placeID, let matched = allPlaces.first(where: { $0.placeID == pid }) {
                    current.address = matched.name
                }

                // 标记下一个为忽略 (逻辑上合并了)
                context.delete(next)
                
                // 递归处理，直到没有可合并的
                await mergeConsecutiveFootprints(for: date, in: context, allRawPoints: allRawPoints, threshold: threshold)
                return
            }
            i += 1
        }
    }

    private static func shouldExtendExistingFootprint(_ existing: Footprint, with candidate: CandidateFootprint, matchedPlace: Place?) -> Bool {
        if let placeID = matchedPlace?.placeID, existing.placeID == placeID {
            let timeGap = candidate.startTime.timeIntervalSince(existing.endTime)
            return timeGap < max(AppConfig.shared.stayMergeGapThreshold, AppConfig.shared.samePlaceMergeGapThreshold)
        }

        return FootprintProcessor.shared.shouldMerge(lastFootprint: existing, newCandidate: candidate)
    }

    private static func latestMergeableFootprint(
        endingBefore candidateEnd: Date,
        startOfDay: Date,
        context: ModelContext
    ) -> Footprint? {
        var descriptor = FetchDescriptor<Footprint>(
            predicate: #Predicate {
                $0.statusValue != "ignored" && $0.endTime > startOfDay && $0.endTime <= candidateEnd
            },
            sortBy: [SortDescriptor(\.endTime, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private static func hasTransportOverlap(
        between start: Date,
        and end: Date,
        startOfDay: Date,
        context: ModelContext
    ) -> Bool {
        guard end > start else { return false }

        let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay) ?? end
        let descriptor = FetchDescriptor<TransportRecord>(
            predicate: #Predicate {
                $0.statusRaw != "ignored" && $0.startTime < endOfDay && $0.endTime > startOfDay
            }
        )
        let transports = (try? context.fetch(descriptor)) ?? []
        return transports.contains { transport in
            transport.endTime > start && transport.startTime < end
        }
    }
    
    struct DormantGapStay {
        let arrivalIndex: Int
        let resumeIndex: Int
        let start: Date
        let end: Date
    }

    /// Only infer the minimum five-minute stay when both journeys and a
    /// stationary cluster are visible. Never turn a bare missing-data gap into
    /// a stay or stretch the stay beyond five unobserved minutes.
    static func dormantGapStay(in points: [CLLocation]) -> DormantGapStay? {
        guard points.count >= 5 else { return nil }
        let config = AppConfig.shared
        for resume in 2..<points.count - 1 {
            let last = points[resume - 1]
            let next = points[resume]
            let silence = next.timestamp.timeIntervalSince(last.timestamp)
            guard silence >= config.transportGapBreakThreshold,
                  silence <= config.dormantStayMaxGapDuration,
                  last.horizontalAccuracy > 0,
                  last.horizontalAccuracy <= config.dormantStayMaxAccuracy,
                  next.distance(from: last) >= config.transportMinDistanceThreshold else { continue }

            var arrival = resume - 1
            var scan = arrival - 1
            var outliers = 0
            while scan >= 0,
                  last.timestamp.timeIntervalSince(points[scan].timestamp) <= config.stayDurationThreshold {
                let point = points[scan]
                if point.horizontalAccuracy > 0,
                   point.horizontalAccuracy <= config.dormantStayMaxAccuracy,
                   point.distance(from: last) < config.dormantStayClusterRadius {
                    arrival = scan
                } else {
                    outliers += 1
                    if outliers > config.dormantStayMaxOutliers { break }
                }
                scan -= 1
            }
            let observed = last.timestamp.timeIntervalSince(points[arrival].timestamp)
            guard observed >= config.dormantStayMinObservedDuration, arrival > 0,
                  points[..<arrival].contains(where: {
                      $0.distance(from: last) >= config.transportMinDistanceThreshold
                  }) else { continue }
            let end = last.timestamp.addingTimeInterval(config.stayDurationThreshold)
            guard end < next.timestamp,
                  end.timeIntervalSince(points[arrival].timestamp) >= config.stayDurationThreshold else { continue }
            return DormantGapStay(arrivalIndex: arrival, resumeIndex: resume,
                                  start: points[arrival].timestamp, end: end)
        }
        return nil
    }

    /// A spatial cluster can begin while approaching a stop. Its first fix
    /// must no longer report movement before it may define the stay boundary.
    /// Unknown speed retains the existing spatial/duration fallback.
    static func isConfirmedStayCluster(_ points: [CLLocation]) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        return first.speed <= AppConfig.shared.stationaryDwellSpeed
            && last.timestamp.timeIntervalSince(first.timestamp) >= AppConfig.shared.stayDurationThreshold
    }

    private static func processPoints(
        points: [CLLocation],
        date: Date,
        context: ModelContext,
        preferredAuto: TransportType = .car,
        preferredCycling: TransportType = .bicycle,
        preferredTransport: TransportType? = nil,
        deletedTransportRanges: [(start: Date, end: Date)] = [],
        precedingFootprint: Footprint? = nil,
        initialDepartureTime: Date? = nil
    ) async {
        guard points.count >= 2 else { return }

        // A short, well-observed stop followed by a long GPS blackout is not
        // one continuous trip. The blackout itself is not a measured route.
        if let stop = dormantGapStay(in: points) {
            await processPoints(points: Array(points[...stop.arrivalIndex]), date: date,
                                context: context, preferredAuto: preferredAuto,
                                preferredCycling: preferredCycling, preferredTransport: preferredTransport,
                                deletedTransportRanges: deletedTransportRanges)

            let observed = Array(points[stop.arrivalIndex..<stop.resumeIndex])
            let coordinate = FootprintProcessor.shared.calculateCenter(observed)
            let footprint = Footprint(
                date: Calendar.current.startOfDay(for: stop.start),
                startTime: stop.start, endTime: stop.end,
                footprintLocations: observed.map(\.coordinate),
                locationHash: "\(coordinate.latitude),\(coordinate.longitude)",
                duration: stop.end.timeIntervalSince(stop.start), status: .confirmed
            )
            let places = (try? context.fetch(FetchDescriptor<Place>())) ?? []
            if let place = TimelineBuilder.getPlaceForCoordinate(
                coordinate, allPlaces: places.map { TimelineBuilder.convertToPlaceLite($0) }
            ) {
                footprint.placeID = place.placeID
                footprint.address = place.name
            }
            let available = Footprint.automaticStayIntervals(start: stop.start, end: stop.end, context: context)
            let ownsInterval = available.count == 1 && available.first?.start == stop.start && available.first?.end == stop.end
            if ownsInterval { context.insert(footprint) }

            await processPoints(points: Array(points[stop.resumeIndex...]), date: date,
                                context: context, preferredAuto: preferredAuto,
                                preferredCycling: preferredCycling, preferredTransport: preferredTransport,
                                deletedTransportRanges: deletedTransportRanges,
                                precedingFootprint: ownsInterval ? footprint : nil,
                                initialDepartureTime: stop.end)
            return
        }
        
        let startOfDay = Calendar.current.startOfDay(for: date)
        let allPlaces = (try? context.fetch(FetchDescriptor<Place>())) ?? []
        
        var lastFp: Footprint? = precedingFootprint
        var i = 0
        while i < points.count {
            // 1. 尝试寻找从 i 开始的一个“停留点簇”
            var j = i + 1
            var clusterPoints: [CLLocation] = [points[i]]
            
            while j < points.count {
                let dist = points[j].distance(from: points[i])
                // 如果点 j 距离起始点 i 在阈值以内，视为还在同一个停留簇中
                if dist < AppConfig.shared.stayDistanceThreshold {
                    clusterPoints.append(points[j])
                    j += 1
                } else {
                    // --- 核心修复：GPS 跳点容错 ---
                    // 如果这只是一个瞬时的跳点（例如 1秒内跳出 100米又立刻跳回来），不应打断当前的停留簇
                    var isSpike = false
                    if j + 1 < points.count {
                        let nextDist = points[j+1].distance(from: points[i])
                        if nextDist < AppConfig.shared.stayDistanceThreshold {
                            isSpike = true
                        }
                    }
                    
                    if isSpike {
                        j += 1 // 视为异常跳点，跳过它继续维持当前簇
                        continue
                    }
                    // 点 j 已经离远了，分水岭出现
                    break
                }
            }
            
            if isConfirmedStayCluster(clusterPoints) {
                let split = departureTailSplitIndex(
                    points: points,
                    clusterStartIndex: i,
                    clusterEndIndex: j,
                    clusterPoints: clusterPoints
                )
                let footprintClusterPoints = split.map { Array(points[i..<$0]) } ?? clusterPoints
                guard let fpStart = footprintClusterPoints.first,
                      let fpEnd = footprintClusterPoints.last,
                      fpEnd.timestamp.timeIntervalSince(fpStart.timestamp) >= AppConfig.shared.stayDurationThreshold else {
                    i = split ?? j
                    continue
                }
                
                // 判定为足迹！
                let coords = footprintClusterPoints.map { $0.coordinate }
                let fp = Footprint(
                    date: startOfDay,
                    startTime: fpStart.timestamp,
                    endTime: fpEnd.timestamp,
                    footprintLocations: coords,
                    locationHash: "\(coords.first?.latitude ?? 0),\(coords.first?.longitude ?? 0)",
                    duration: fpEnd.timestamp.timeIntervalSince(fpStart.timestamp),
                    status: .confirmed
                )
                
                // --- 异步获取健康数据 ---
                #if !WIDGET_EXTENSION
                let metrics = await HealthManager.shared.fetchMetrics(from: fp.startTime, to: fp.endTime)
#else
                let metrics = (steps: 0, distance: 0.0, floors: 0)
#endif
                fp.stepCount = metrics.steps
                fp.walkingDistance = metrics.distance
                fp.floorsAscended = metrics.floors
                
                let loc = clusterPoints.first!
                let litePlaces = allPlaces.map { TimelineBuilder.convertToPlaceLite($0) }
                if let matched = TimelineBuilder.getPlaceForCoordinate(loc.coordinate, allPlaces: litePlaces) {
                    fp.placeID = matched.placeID
                    fp.address = matched.name
                    fp.activityTypeValue = frequentActivityTypeValue(
                        for: matched.placeID, at: fp.startTime, context: context,
                        window: AppConfig.shared.habitTimeWindow, threshold: AppConfig.shared.habitFrequencyThreshold
                    )
                }

                // Re-fetch after the health-data await: the user may have edited
                // this stay while the automatic candidate was being prepared.
#if !WIDGET_EXTENSION
                let stayLiveState = await MainActor.run { Footprint.currentStayLiveState }
#else
                let stayLiveState = Footprint.CurrentStayLiveState(anchor: nil, isMoving: true)
#endif
                if Footprint.extendActivityEditedStay(start: fp.startTime, end: fp.endTime,
                                                      coordinate: CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude),
                                                      liveState: stayLiveState, context: context) {
                    i = split ?? j
                    continue
                }
                let available = Footprint.automaticStayIntervals(start: fp.startTime, end: fp.endTime, context: context)
                guard available.count == 1, available.first?.start == fp.startTime,
                      available.first?.end == fp.endTime else {
                    for interval in available {
                        let remaining = footprintClusterPoints.filter { $0.timestamp >= interval.start && $0.timestamp <= interval.end }
                        await processPoints(points: remaining, date: date, context: context,
                                            preferredAuto: preferredAuto, preferredCycling: preferredCycling,
                                            preferredTransport: preferredTransport, deletedTransportRanges: deletedTransportRanges)
                    }
                    i = split ?? j
                    continue
                }

                let candidate = CandidateFootprint(
                    startTime: fp.startTime,
                    endTime: fp.endTime,
                    centerCoordinate: CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude),
                    duration: fp.endTime.timeIntervalSince(fp.startTime),
                    rawLocations: footprintClusterPoints
                )

                     let matchedPlace = allPlaces.first { place in place.placeID == fp.placeID }
                if let existing = latestMergeableFootprint(endingBefore: fp.endTime, startOfDay: startOfDay, context: context),
                   existing.status != .manual,
                   !hasTransportOverlap(between: existing.endTime, and: fp.startTime, startOfDay: startOfDay, context: context),
                   !TimelineBuilder.hasRawMovementBetween(existing, fp, points: points),
                   shouldExtendExistingFootprint(existing, with: candidate, matchedPlace: matchedPlace) {
                    existing.endTime = max(existing.endTime, fp.endTime)
                    existing.date = Calendar.current.startOfDay(for: existing.startTime)

                    var mergedLocations = existing.footprintLocations
                    mergedLocations.append(contentsOf: fp.footprintLocations)
                    existing.footprintLocations = mergedLocations

                    if existing.placeID == nil, let matchedPlace {
                        existing.placeID = matchedPlace.placeID
                    }
                    if existing.activityTypeValue == nil, let matchedPlace {
                        existing.activityTypeValue = frequentActivityTypeValue(
                            for: matchedPlace.placeID, at: existing.startTime, context: context,
                            window: AppConfig.shared.habitTimeWindow, threshold: AppConfig.shared.habitFrequencyThreshold
                        )
                    }
                    if !existing.isAddressEditedByHand {
                        if let matchedPlace {
                            existing.address = matchedPlace.name
                        } else if existing.address == nil || existing.address?.isEmpty == true {
                            existing.address = fp.address
                        }
                    }

                    lastFp = existing
                } else {
                    context.insert(fp)
                    lastFp = fp
                }
                i = split ?? j // 保留停留簇末尾的离开轨迹给交通，避免交通开头变直线
            } else {
                // i 及其后续一小段不足以构成停留，那么从 i 到下一个停留起始点之间就是交通
                // 寻找下一个能构成停留的起始点 k
                // Scan from i: a long spatial cluster may still begin with
                // moving arrival points. Do not skip those samples via j.
                var k = i
                var transportPoints: [CLLocation] = []
                var nextStableCluster: [CLLocation] = []
                
                while k < points.count {
                    // 预判从 k 开始是否有停留
                    var m = k + 1
                    var subCluster: [CLLocation] = [points[k]]
                    while m < points.count {
                        if points[m].distance(from: points[k]) < AppConfig.shared.stayDistanceThreshold {
                            subCluster.append(points[m])
                            m += 1
                        } else { break }
                    }
                    
                    if isConfirmedStayCluster(subCluster) {
                        // The arrival fix closes the trip and starts the stay.
                        // Include it before duration/span admission, so the last
                        // sample interval is not lost at the five-minute gate.
                        transportPoints.append(points[k])
                        nextStableCluster = subCluster
                        break
                    } else {
                        // k 依然是在移动或者短暂停留，将其归入交通
                        transportPoints.append(points[k])
                        k += 1
                    }
                }
                
                // After a completed stay, the silence before the first moving
                // fix still belongs to departure inference. Preserve that last
                // observation as input to the existing bounded backfill; it
                // will be trimmed from the observed route by the same helper.
                var observationPoints = transportPoints
                if lastFp != nil, i > 0,
                   points[i].timestamp.timeIntervalSince(points[i - 1].timestamp)
                    > AppConfig.shared.transportGapBreakThreshold {
                    observationPoints.insert(points[i - 1], at: 0)
                }
                let transportObservation = transportObservationAfterDormantGap(observationPoints)
                transportPoints = transportObservation.points
                if transportPoints.count >= 2 {
                    let tStart = i == 0 ? (initialDepartureTime ?? transportObservation.inferredStartTime)
                        : transportObservation.inferredStartTime
                    let tEnd = transportPoints.last!.timestamp
                    if overlapsDeletedTransportOverride(start: tStart, end: tEnd, deletedRanges: deletedTransportRanges) {
                        i = k
                        continue
                    }
                    let coords = transportPoints.map { $0.coordinate }
                    let codableCoords = transportPoints.map { CodableCoordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude, timestamp: $0.timestamp) }
                    let diameter = TimelineBuilder.calculateMaxDiameter(coords)

                    guard tEnd.timeIntervalSince(tStart) >= AppConfig.shared.transportMinDurationThreshold,
                          diameter >= AppConfig.shared.transportMinDistanceThreshold else {
                        i = k
                        continue
                    }

                    let ptsData = (try? JSONEncoder().encode(codableCoords)) ?? Data()
                    
                    var startName = "起点", endName = "终点"
                    let sLoc = transportPoints.first!
                    let eLoc = transportPoints.last!
                    
                    let litePlaces = allPlaces.map { TimelineBuilder.convertToPlaceLite($0) }
                    if let sMatch = TimelineBuilder.getPlaceForCoordinate(sLoc.coordinate, allPlaces: litePlaces) {
                        startName = sMatch.name
                    }
                    if let eMatch = TimelineBuilder.getPlaceForCoordinate(eLoc.coordinate, allPlaces: litePlaces) {
                        endName = eMatch.name
                    }

                    // Calculate distance including footprint connections if available
                    var augmentedPoints = transportPoints
                    var hasSyntheticStartPadding = false
                    var hasSyntheticEndPadding = false
                    if let last = lastFp {
                        let footprintLocation = CLLocation(
                            coordinate: CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude),
                            altitude: 0,
                            horizontalAccuracy: 0,
                            verticalAccuracy: 0,
                            timestamp: last.endTime
                        )
                        augmentedPoints.insert(footprintLocation, at: 0)
                        hasSyntheticStartPadding = true
                        if startName == "起点" {
                            startName = last.address ?? "起点"
                        }
                    }
                    if !nextStableCluster.isEmpty {
                        let center = FootprintProcessor.shared.calculateCenter(nextStableCluster)
                        augmentedPoints.append(CLLocation(
                            coordinate: center,
                            altitude: 0,
                            horizontalAccuracy: 0,
                            verticalAccuracy: 0,
                            timestamp: nextStableCluster.first?.timestamp ?? tEnd
                        ))
                        hasSyntheticEndPadding = true
                    }

                    let pathDist = TimelineBuilder.calculateDistance(augmentedPoints)
                    let avgSpeed = tEnd.timeIntervalSince(tStart) > 0 ? pathDist / tEnd.timeIntervalSince(tStart) : 0

                    var encodedAugmentedPoints = augmentedPoints.enumerated().map { index, point in
                        let isSyntheticStart = index == 0 && hasSyntheticStartPadding
                        let isSyntheticEnd = index == augmentedPoints.count - 1 && hasSyntheticEndPadding
                        return CodableCoordinate(
                            lat: point.coordinate.latitude,
                            lon: point.coordinate.longitude,
                            timestamp: point.timestamp,
                            isSyntheticPadding: isSyntheticStart || isSyntheticEnd,
                            isStableStayBoundary: isSyntheticStart || isSyntheticEnd
                        )
                    }
                    if encodedAugmentedPoints.isEmpty {
                        encodedAugmentedPoints = codableCoords
                    }
                    let augmentedPtsData = (try? JSONEncoder().encode(encodedAugmentedPoints)) ?? ptsData

                    // --- 异步获取健康和传感器数据 ---
                    #if !WIDGET_EXTENSION
                let metrics = await HealthManager.shared.fetchMetrics(from: tStart, to: tEnd)
#else
                let metrics = (steps: 0, distance: 0.0, floors: 0)
#endif
                    #if !WIDGET_EXTENSION
                let motionType = await HealthManager.shared.queryMostFrequentActivity(from: tStart, to: tEnd)
#else
                let motionType = MotionType.unknown
#endif
                    let determinedType = TransportType.from(
                        speed: avgSpeed,
                        motionType: motionType,
                        stepCount: metrics.steps,
                        walkingDistance: metrics.distance,
                        floorsClimbed: metrics.floors,
                        duration: tEnd.timeIntervalSince(tStart),
                        distanceMeters: pathDist,
                        pointCount: augmentedPoints.count,
                        observedPointCount: encodedAugmentedPoints.filter { $0.isSyntheticPadding != true }.count,
                        preferredAutomotive: preferredAuto,
                        preferredCycling: preferredCycling,
                        preferredTransport: preferredTransport
                    )
                    
                    let tp = TransportRecord(
                        day: startOfDay,
                        startTime: tStart,
                        endTime: tEnd,
                        startLocation: startName,
                        endLocation: endName,
                        typeRaw: determinedType.rawValue,
                        distance: pathDist,
                        averageSpeed: avgSpeed,
                        pointsData: augmentedPtsData,
                        stepCount: metrics.steps
                    )

                    // syncDay can be requested again after a cold launch while
                    // Health/Motion data is still changing.  Do not persist the
                    // same time interval again just because its inferred vehicle
                    // type changed (car/subway/etc.).
                    insertAutomaticallyDetectedTransport(tp, startOfDay: startOfDay, context: context)
                }
                i = k // 移动到下一个可能的停留点或末尾
            }
        }
    }

    static func preservingAutomaticRoutesOutsideManualIntervals(
        _ records: [TransportRecord], in context: ModelContext
    ) -> [TransportRecord] {
        let manuals = records.filter { $0.manualTypeRaw != nil && $0.statusRaw != "ignored" }
            .sorted { $0.startTime < $1.startTime }
        guard !manuals.isEmpty else { return records }
        var result: [TransportRecord] = []
        for record in records {
            guard record.manualTypeRaw == nil, record.statusRaw != "ignored" else {
                result.append(record)
                continue
            }
            guard let segments = automaticSegmentsOutsideManualIntervals(record, manuals: manuals) else {
                result.append(record)
                continue
            }
            if segments.isEmpty {
                context.delete(record)
                continue
            }
            for segment in segments.dropFirst() {
                context.insert(segment)
            }
            result.append(contentsOf: segments)
        }
        return result.sorted { $0.startTime < $1.startTime }
    }

    /// Returns nil when no split is needed,
    /// an empty array when manual records fully own the interval, and otherwise
    /// automatic pieces clipped to the manual boundaries. Legacy untimestamped
    /// and sparse routes receive synthetic time/boundary anchors so their visible
    /// geometry is preserved without crossing a manual interval.
    private static func automaticSegmentsOutsideManualIntervals(
        _ record: TransportRecord, manuals: [TransportRecord]
    ) -> [TransportRecord]? {
        var intervals = [(start: record.startTime, end: record.endTime)]
        for manual in manuals {
            intervals = intervals.flatMap { interval -> [(start: Date, end: Date)] in
                guard manual.startTime < interval.end, manual.endTime > interval.start else { return [interval] }
                var remaining: [(start: Date, end: Date)] = []
                if manual.startTime > interval.start { remaining.append((interval.start, manual.startTime)) }
                if manual.endTime < interval.end { remaining.append((manual.endTime, interval.end)) }
                return remaining
            }
        }
        guard intervals.count != 1 || intervals[0].start != record.startTime || intervals[0].end != record.endTime else {
            return nil
        }
        guard !intervals.isEmpty else { return [] }

        let decoded = ((try? JSONDecoder().decode([CodableCoordinate].self, from: record.pointsData)) ?? [])
            .filter {
                CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))
            }
        guard !decoded.isEmpty else { return [] }
        let routeDuration = max(1, record.endTime.timeIntervalSince(record.startTime))
        let denominator = max(1, decoded.count - 1)
        let timedPoints = decoded.enumerated().map { index, point in
            guard point.timestamp == nil else { return point }
            return CodableCoordinate(
                lat: point.lat,
                lon: point.lon,
                timestamp: record.startTime.addingTimeInterval(
                    routeDuration * Double(index) / Double(denominator)
                ),
                isSyntheticPadding: true
            )
        }.sorted { $0.timestamp! < $1.timestamp! }

        func boundaryPoint(at time: Date) -> CodableCoordinate {
            if let exact = timedPoints.first(where: { $0.timestamp == time }) {
                return exact
            }
            let before = timedPoints.last(where: { $0.timestamp! < time })
            let after = timedPoints.first(where: { $0.timestamp! > time })
            if let before, let after {
                let span = after.timestamp!.timeIntervalSince(before.timestamp!)
                let ratio = span > 0 ? time.timeIntervalSince(before.timestamp!) / span : 0
                return CodableCoordinate(
                    lat: before.lat + (after.lat - before.lat) * ratio,
                    lon: before.lon + (after.lon - before.lon) * ratio,
                    timestamp: time,
                    isSyntheticPadding: true
                )
            }
            let nearest = before ?? after ?? timedPoints[0]
            return CodableCoordinate(
                lat: nearest.lat, lon: nearest.lon, timestamp: time,
                isSyntheticPadding: true
            )
        }

        let parts = intervals.map { interval in
            var part = timedPoints.filter { $0.timestamp! >= interval.start && $0.timestamp! <= interval.end }
            if part.first?.timestamp != interval.start {
                part.insert(boundaryPoint(at: interval.start), at: 0)
            }
            if part.last?.timestamp != interval.end {
                part.append(boundaryPoint(at: interval.end))
            }
            return part
        }
        guard let encodedParts = try? parts.map({ try JSONEncoder().encode($0) }) else { return [] }
        let originalStart = record.startTime
        let originalEnd = record.endTime
        let originalStartLocation = record.startLocation
        let originalEndLocation = record.endLocation
        let originalTypeRaw = record.typeRaw
        let originalStepCount = record.stepCount
        let originalDuration = max(1, originalEnd.timeIntervalSince(originalStart))
        return intervals.indices.map { index in
            let interval = intervals[index]
            let distance = TimelineBuilder.calculatePathDistance(parts[index])
            let stepCount = originalStepCount.map {
                Int((Double($0) * interval.end.timeIntervalSince(interval.start) / originalDuration).rounded())
            }
            let startLocation = interval.start == originalStart ? originalStartLocation : "起点"
            let endLocation = interval.end == originalEnd ? originalEndLocation : "终点"
            if index == 0 {
                record.day = Calendar.current.startOfDay(for: interval.start)
                record.startTime = interval.start
                record.endTime = interval.end
                record.startLocation = startLocation
                record.endLocation = endLocation
                record.distance = distance
                record.averageSpeed = distance / max(1, interval.end.timeIntervalSince(interval.start))
                record.pointsData = encodedParts[index]
                record.stepCount = stepCount
                return record
            }
            return TransportRecord(
                day: Calendar.current.startOfDay(for: interval.start),
                startTime: interval.start, endTime: interval.end,
                startLocation: startLocation, endLocation: endLocation,
                typeRaw: originalTypeRaw, distance: distance,
                averageSpeed: distance / max(1, interval.end.timeIntervalSince(interval.start)),
                pointsData: encodedParts[index], stepCount: stepCount
            )
        }
    }

    private static func equivalentTransport(
        _ candidate: TransportRecord,
        startOfDay: Date,
        context: ModelContext
    ) -> TransportRecord? {
        let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay) ?? candidate.endTime
        let descriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.statusRaw != "ignored" && $0.startTime < endOfDay && $0.endTime > startOfDay
        })
        let existing = (try? context.fetch(descriptor)) ?? []
        // Manual ownership must win independently of SwiftData fetch order.
        let manuals = existing.filter { $0.manualTypeRaw != nil }
        if let manual = manuals.first(where: { isSameAutomaticTrip($0, candidate) }) {
            return manual
        }
        return existing.first { record in
            // A manual correction owns its time range and should suppress an
            // automatically inferred replacement. The comparison also covers
            // near-in-time records with the same route, whose endpoints shifted
            // when delayed sensor data changed the raw-point trimming.
            guard record.manualTypeRaw == nil else { return false }
            let pairStart = min(record.startTime, candidate.startTime)
            let pairEnd = max(record.endTime, candidate.endTime)
            guard !manuals.contains(where: {
                $0.startTime < pairEnd && $0.endTime > pairStart
            }) else { return false }
            return isSameAutomaticTrip(record, candidate)
        }
    }

    /// Accumulated path length is not displacement: jitter and small loops
    /// must not bypass the configured minimum movement span. Synthetic map
    /// connectors establish span only through the narrow stable-stay exception
    /// above; otherwise real observations must cross the configured threshold.
    static func hasMinimumAutomaticTransportSpan(_ record: TransportRecord) -> Bool {
        // An automatic record with no measurable route is not a trip.  This
        // also catches legacy/partially-created records whose type was inferred
        // before their route distance was populated.
        guard record.distance >= AppConfig.shared.transportMinDistanceThreshold else {
            return false
        }
        guard record.endTime.timeIntervalSince(record.startTime)
                >= AppConfig.shared.transportMinDurationThreshold else {
            return false
        }
        switch TransportRouteSpanCache.shared.evidence(for: record.recordID, pointsData: record.pointsData) {
        case .undecodable:
            return true // Insufficient evidence to remove a legacy record.
        case .insufficientObservations:
            return false
        case .observedSpan(let span):
            return span >= AppConfig.shared.transportMinDistanceThreshold
        }
    }

    /// Both automatic builders reuse pending records in their shared working
    /// context. The sync owner persists the completed timeline in one save.
    static func insertAutomaticallyDetectedTransport(
        _ candidate: TransportRecord,
        startOfDay: Date,
        context: ModelContext
    ) {
        guard hasMinimumAutomaticTransportSpan(candidate) else { return }
        let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay) ?? candidate.endTime
        let manualDescriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.statusRaw != "ignored" && $0.manualTypeRaw != nil &&
            $0.startTime < endOfDay && $0.endTime > startOfDay
        })
        let manuals = (try? context.fetch(manualDescriptor)) ?? []
        if let segments = automaticSegmentsOutsideManualIntervals(candidate, manuals: manuals) {
            for segment in segments {
                insertPreparedAutomaticTransport(segment, startOfDay: startOfDay, context: context)
            }
            return
        }
        insertPreparedAutomaticTransport(candidate, startOfDay: startOfDay, context: context)
    }

    private static func insertPreparedAutomaticTransport(
        _ candidate: TransportRecord,
        startOfDay: Date,
        context: ModelContext
    ) {
        guard hasMinimumAutomaticTransportSpan(candidate) else { return }
        if let existing = equivalentTransport(candidate, startOfDay: startOfDay, context: context) {
            guard existing.manualTypeRaw == nil else { return }
            // A sparse inferred bridge must not win just because it was saved
            // before the real samples arrived. Keep one record and its identity.
            if hasBetterObservedRoute(candidate, than: existing) {
                existing.pointsData = candidate.pointsData
                existing.distance = candidate.distance
                existing.typeRaw = candidate.typeRaw
                existing.stepCount = candidate.stepCount
                if !candidate.startLocation.isEmpty, candidate.startLocation != "起点", candidate.startLocation != "正在获取位置..." {
                    existing.startLocation = candidate.startLocation
                }
                if !candidate.endLocation.isEmpty, candidate.endLocation != "终点", candidate.endLocation != "正在获取位置..." {
                    existing.endLocation = candidate.endLocation
                }
            }
            existing.startTime = min(existing.startTime, candidate.startTime)
            existing.endTime = max(existing.endTime, candidate.endTime)
            existing.startTime = automaticTransportStart(
                existing, proposedStart: existing.startTime, trustedStart: candidate.startTime
            )
            let duration = existing.endTime.timeIntervalSince(existing.startTime)
            existing.averageSpeed = duration > 0 ? existing.distance / duration : 0
            return
        }
        context.insert(candidate)
    }

    /// Preserve an evidence-backed departure when automatic merging widens bounds.
    static func automaticTransportStart(
        _ record: TransportRecord, proposedStart: Date, trustedStart: Date
    ) -> Date {
        let locations = transportRouteEvidence(record)
        let observation = transportObservationAfterDormantGap(locations)
        if observation.points.count < locations.count {
            return max(proposedStart, observation.inferredStartTime)
        }
        // A corrected candidate/keeper must actually start at this route's
        // first sample (with bounded inference), not at a later route fragment.
        if let first = locations.first,
           first.timestamp.timeIntervalSince(proposedStart) > AppConfig.shared.transportDepartureMaximumBackfillDuration {
            if trustedStart <= first.timestamp,
               first.timestamp.timeIntervalSince(trustedStart) <= AppConfig.shared.transportDepartureMaximumBackfillDuration {
                return max(proposedStart, trustedStart)
            }
            // No stationary anchor or nearby trusted candidate survives in
            // this route. An old merged start cannot be treated as evidence.
            return first.timestamp
        }
        return proposedStart
    }

    /// Include a preceding stay only as departure-time evidence. It remains
    /// synthetic geometry and never counts as a measured moving route point.
    private static func transportRouteEvidence(_ record: TransportRecord) -> [CLLocation] {
        let decoded = (try? JSONDecoder().decode([CodableCoordinate].self, from: record.pointsData)) ?? []
        let observed = observedRoutePoints(record)
        var evidence = observed.compactMap { point -> CLLocation? in
            guard let timestamp = point.timestamp else { return nil }
            return CLLocation(coordinate: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon),
                              altitude: 0, horizontalAccuracy: 0, verticalAccuracy: 0,
                              timestamp: timestamp)
        }
        if let first = evidence.first,
           let anchor = decoded.filter({ $0.isSyntheticPadding == true && $0.timestamp != nil })
            .min(by: { $0.timestamp! < $1.timestamp! }),
           let timestamp = anchor.timestamp, timestamp < first.timestamp,
           CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: anchor.lat, longitude: anchor.lon)) {
            evidence.insert(CLLocation(coordinate: CLLocationCoordinate2D(latitude: anchor.lat, longitude: anchor.lon),
                                       altitude: 0, horizontalAccuracy: 0, verticalAccuracy: 0,
                                       timestamp: timestamp), at: 0)
        }
        return evidence
    }

    private static func observedRoutePoints(_ record: TransportRecord) -> [CodableCoordinate] {
        let points = (try? JSONDecoder().decode([CodableCoordinate].self, from: record.pointsData)) ?? []
        return points.filter {
            $0.isSyntheticPadding != true && $0.timestamp != nil &&
            CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))
        }.sorted { $0.timestamp! < $1.timestamp! }
    }

    private static func observedTimeRange(_ points: [CodableCoordinate]) -> DateInterval? {
        guard let start = points.first?.timestamp, let end = points.last?.timestamp, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func hasBetterObservedRoute(_ candidate: TransportRecord, than existing: TransportRecord) -> Bool {
        let candidatePoints = observedRoutePoints(candidate)
        let existingPoints = observedRoutePoints(existing)
        let candidateRange = observedTimeRange(candidatePoints)
        let existingRange = observedTimeRange(existingPoints)
        // Density is not completeness. A hundred points from a two-minute
        // fragment must not replace an entire twenty-minute observed journey.
        // Use sample times, never record bounds widened by earlier dedup passes.
        if let candidateRange, let existingRange {
            if candidateRange.duration != existingRange.duration {
                return candidateRange.duration > existingRange.duration
            }
            let candidateDistance = TimelineBuilder.calculatePathDistance(candidatePoints)
            let existingDistance = TimelineBuilder.calculatePathDistance(existingPoints)
            if candidateDistance != existingDistance { return candidateDistance > existingDistance }
        } else if (candidateRange != nil) != (existingRange != nil) {
            return candidateRange != nil
        }
        if candidatePoints.count != existingPoints.count { return candidatePoints.count > existingPoints.count }
        return candidate.distance > existing.distance
    }

    static func isSameAutomaticTrip(_ first: TransportRecord, _ second: TransportRecord) -> Bool {
        // Manual edits still own their saved interval. For automatic routes,
        // measure overlap (and, below, adjacency) from the actual observed
        // GPS samples rather than the persisted start/end: reconstruction/
        // snap/dedup can widen a record's bounds well past its real samples,
        // which would otherwise let two unrelated trips look like they
        // overlap. This must recompute `overlap` itself (not just veto the
        // shortcut below) so that two genuinely back-to-back trips whose
        // Health/Motion classification flipped mid-trip (e.g. briefly
        // misread as walking, then correctly as automotive) still show zero
        // real overlap and fall through to the endpoint-adjacency check
        // instead of being compared as if their stale bounds overlapped.
        let overlap: TimeInterval
        let shorterDuration: TimeInterval
        if first.manualTypeRaw == nil, second.manualTypeRaw == nil,
           let firstRange = observedTimeRange(observedRoutePoints(first)),
           let secondRange = observedTimeRange(observedRoutePoints(second)) {
            overlap = max(0, min(firstRange.end, secondRange.end)
                .timeIntervalSince(max(firstRange.start, secondRange.start)))
            shorterDuration = min(firstRange.duration, secondRange.duration)
        } else {
            overlap = max(0, min(first.endTime, second.endTime).timeIntervalSince(max(first.startTime, second.startTime)))
            shorterDuration = min(
                first.endTime.timeIntervalSince(first.startTime),
                second.endTime.timeIntervalSince(second.startTime)
            )
        }
        if shorterDuration > 0 && overlap / shorterDuration >= 0.8 {
            return true
        }
        // Manual intervals are boundaries, even if a neighboring automatic
        // record follows the same road.
        guard first.manualTypeRaw == nil, second.manualTypeRaw == nil else { return false }

        let startDiff = abs(first.startTime.timeIntervalSince(second.startTime))
        let endDiff = abs(first.endTime.timeIntervalSince(second.endTime))
        let intervalGap: TimeInterval
        if first.endTime <= second.startTime {
            intervalGap = second.startTime.timeIntervalSince(first.endTime)
        } else if second.endTime <= first.startTime {
            intervalGap = first.startTime.timeIntervalSince(second.endTime)
        } else {
            intervalGap = 0
        }
        guard startDiff <= 20 * 60, endDiff <= 20 * 60,
              first.distance > 0, second.distance > 0,
              let firstPoints = try? JSONDecoder().decode([CodableCoordinate].self, from: first.pointsData),
              let secondPoints = try? JSONDecoder().decode([CodableCoordinate].self, from: second.pointsData),
              firstPoints.count >= 2, secondPoints.count >= 2 else {
            return false
        }

        // 同一段路线可能因为 Health/Motion 的结果变化，被拆成“步行 + 汽车”
        // 两条相邻记录。仅比较首尾点不可靠：每次识别都会裁掉不同的 GPS 头尾。
        // 在插入阶段比较整条路线，才能从源头拦住第二条记录。
        //
        // 注意：这里刻意不再用总里程比值做前置过滤——被裁剪出来的“边角料”
        // 片段（例如起步/停车时误判成步行的一小段）往往只有主行程的十分之一
        // 距离，如果先按里程比值拦截，下面真正精确的路线覆盖率判断永远不会
        // 被执行，边角料就会被当成一段独立的新交通保留下来。
        let firstRoute = firstPoints.map { CLLocation(latitude: $0.lat, longitude: $0.lon) }
        let secondRoute = secondPoints.map { CLLocation(latitude: $0.lat, longitude: $0.lon) }

        // Legacy/synthetic routes have no reliable observation interval. Do
        // not collapse a partial return merely because it follows the same road.
        if overlap == 0,
           let firstStart = firstRoute.first, let firstEnd = firstRoute.last,
           let secondStart = secondRoute.first, let secondEnd = secondRoute.last {
            let firstDX = firstEnd.coordinate.longitude - firstStart.coordinate.longitude
            let firstDY = firstEnd.coordinate.latitude - firstStart.coordinate.latitude
            let secondDX = secondEnd.coordinate.longitude - secondStart.coordinate.longitude
            let secondDY = secondEnd.coordinate.latitude - secondStart.coordinate.latitude
            let longitudeScale = cos(firstStart.coordinate.latitude * .pi / 180)
            let directionDot = firstDX * secondDX * longitudeScale * longitudeScale + firstDY * secondDY
            if directionDot < 0 { return false }
        }

        // Adjacent reconstructions can describe the same A -> B trip with a
        // sparse diagonal and a sampled road route. Interior route coverage
        // cannot identify this case. Require matching directed endpoints and
        // a meaningful displacement, so B -> A returns and local loops remain
        // distinct. Do not treat merely nearby time windows as equivalent.
        if intervalGap <= 120,
           let firstStart = firstRoute.first, let firstEnd = firstRoute.last,
           let secondStart = secondRoute.first, let secondEnd = secondRoute.last,
           firstStart.distance(from: firstEnd) >= 300,
           secondStart.distance(from: secondEnd) >= 300,
           firstStart.distance(from: secondStart) <= 150,
           firstEnd.distance(from: secondEnd) <= 150 {
            return true
        }

        func distanceToRoute(_ point: CLLocation, _ route: [CLLocation]) -> CLLocationDistance {
            guard route.count >= 2 else { return .greatestFiniteMagnitude }
            var best = CLLocationDistance.greatestFiniteMagnitude
            for index in 0..<(route.count - 1) {
                let start = route[index]
                let end = route[index + 1]
                let dx = end.coordinate.longitude - start.coordinate.longitude
                let dy = end.coordinate.latitude - start.coordinate.latitude
                let lengthSquared = dx * dx + dy * dy
                let ratio: Double
                if lengthSquared == 0 {
                    ratio = 0
                } else {
                    ratio = max(0, min(1, ((point.coordinate.longitude - start.coordinate.longitude) * dx
                        + (point.coordinate.latitude - start.coordinate.latitude) * dy) / lengthSquared))
                }
                let projected = CLLocation(latitude: start.coordinate.latitude + (end.coordinate.latitude - start.coordinate.latitude) * ratio,
                                           longitude: start.coordinate.longitude + (end.coordinate.longitude - start.coordinate.longitude) * ratio)
                best = min(best, point.distance(from: projected))
            }
            return best
        }

        func routeCoverage(_ route: [CLLocation], by otherRoute: [CLLocation]) -> Double {
            let tolerance = max(300, min(first.distance, second.distance) * 0.15)
            let covered = route.filter { distanceToRoute($0, otherRoute) <= tolerance }.count
            return Double(covered) / Double(route.count)
        }

        let forwardCoverage = routeCoverage(firstRoute, by: secondRoute)
        let reverseCoverage = routeCoverage(secondRoute, by: firstRoute)
        if min(forwardCoverage, reverseCoverage) >= 0.7 {
            return true
        }

        // A late gap bridge can contain only the beginning or the end of an
        // already-persisted automatic trip.  It is still a duplicate when that
        // shorter route is almost entirely covered and the two windows touch.
        return intervalGap <= 10 * 60 && max(forwardCoverage, reverseCoverage) >= 0.85
    }
    
    private static func departureTailSplitIndex(points: [CLLocation], clusterStartIndex: Int, clusterEndIndex: Int, clusterPoints: [CLLocation]) -> Int? {
        guard clusterEndIndex < points.count, clusterEndIndex - clusterStartIndex >= 3 else { return nil }
        guard let clusterEnd = clusterPoints.last else { return nil }
        
        let maxTailDuration: TimeInterval = 5 * 60
        let earliestTailTime = clusterEnd.timestamp.addingTimeInterval(-maxTailDuration)
        var splitIndex = clusterStartIndex
        
        while splitIndex < clusterEndIndex && points[splitIndex].timestamp < earliestTailTime {
            splitIndex += 1
        }
        
        let stableDuration = points[splitIndex].timestamp.timeIntervalSince(points[clusterStartIndex].timestamp)
        guard stableDuration >= AppConfig.shared.stayDurationThreshold else { return nil }
        
        return splitIndex
    }

    /// A location delivered before a long low-power silence describes the end
    /// of the stay, not the beginning of the following journey. Estimate the
    /// departure just before the first new fix from displacement and local speed.
    private struct TransportObservation {
        let points: [CLLocation]
        let inferredStartTime: Date
    }

    /// Use the same bounded departure backfill as automatic transport records
    /// while the current trip is still provisional.
    static func inferredTransportStart(
        locations: [CLLocation],
        detectedMovementAt: Date
    ) -> Date {
        let ordered = locations
            .filter { CLLocationCoordinate2DIsValid($0.coordinate) }
            .sorted { $0.timestamp < $1.timestamp }
        guard !ordered.isEmpty else { return detectedMovementAt }

        let detectionIndex = ordered.lastIndex {
            $0.timestamp <= detectedMovementAt
        } ?? 0
        guard detectionIndex > 0 else {
            return ordered[detectionIndex].timestamp
        }
        return inferredDepartureStart(
            previousLocation: ordered[detectionIndex - 1],
            movementPoints: Array(ordered[detectionIndex...])
        )
    }

    private static func inferredDepartureStart(
        previousLocation: CLLocation,
        movementPoints: [CLLocation]
    ) -> Date {
        guard let detectedMovement = movementPoints.first else {
            return previousLocation.timestamp
        }
        let detectedMovementTime = detectedMovement.timestamp
        let sampleEnd = detectedMovementTime.addingTimeInterval(
            AppConfig.shared.transportDepartureSpeedSampleDuration
        )
        let speedSamples = movementPoints.filter { $0.timestamp <= sampleEnd }
        let sampleDuration = (speedSamples.last?.timestamp ?? detectedMovementTime)
            .timeIntervalSince(detectedMovementTime)
        let calculatedSpeed = sampleDuration > 0 && speedSamples.count >= 2
            ? TimelineBuilder.calculateDistance(speedSamples) / sampleDuration
            : 0
        let reportedSpeed = speedSamples.map(\.speed).filter { $0 >= 0 }.max() ?? 0
        let measuredSpeed = max(calculatedSpeed, reportedSpeed)
        guard measuredSpeed >= AppConfig.shared.transportDepartureMinimumSpeed else {
            return detectedMovementTime
        }
        let locationUncertainty = max(0, detectedMovement.horizontalAccuracy)
            + max(0, previousLocation.horizontalAccuracy)
        let distanceAtDetection = max(
            0,
            detectedMovement.distance(from: previousLocation) - locationUncertainty
        )
        let backfillDuration = min(
            distanceAtDetection / measuredSpeed * AppConfig.shared.transportDepartureBackfillFraction,
            AppConfig.shared.transportDepartureMaximumBackfillDuration
        )
        return max(
            previousLocation.timestamp,
            detectedMovementTime.addingTimeInterval(-backfillDuration)
        )
    }

    private static func transportObservationAfterDormantGap(_ points: [CLLocation]) -> TransportObservation {
        guard let first = points.min(by: { $0.timestamp < $1.timestamp }) else {
            return TransportObservation(points: [], inferredStartTime: .distantPast)
        }
        guard points.count >= 2 else {
            return TransportObservation(points: [first], inferredStartTime: first.timestamp)
        }
        let ordered = points.sorted { $0.timestamp < $1.timestamp }
        let anchor = ordered[0]
        for index in 1..<ordered.count {
            let gap = ordered[index].timestamp.timeIntervalSince(ordered[index - 1].timestamp)
            guard gap > AppConfig.shared.transportGapBreakThreshold else { continue }
            let dormantPrefix = ordered[..<index].allSatisfy {
                $0.distance(from: anchor) < AppConfig.shared.stayDistanceThreshold
            }
            // A short departure tail or GPS drift before sleep can already
            // lie outside the stay radius. Permit this short prefix only when
            // the gap's net displacement is below minimum departure speed.
            // A long moving prefix must not be discarded by this fallback.
            let gapSpeed = ordered[index].distance(from: ordered[index - 1]) / gap
            let prefixDuration = ordered[index - 1].timestamp.timeIntervalSince(anchor.timestamp)
            let shortDepartureTail = prefixDuration <= AppConfig.shared.transportDepartureMaximumBackfillDuration
            guard dormantPrefix || (shortDepartureTail && gapSpeed < AppConfig.shared.transportDepartureMinimumSpeed) else {
                continue
            }

            let movementPoints = Array(ordered[index...])
            let inferredStart = inferredDepartureStart(
                previousLocation: ordered[index - 1],
                movementPoints: movementPoints
            )
            return TransportObservation(points: movementPoints, inferredStartTime: inferredStart)
        }
        return TransportObservation(points: ordered, inferredStartTime: ordered[0].timestamp)
    }

    /// Repairs records created by older reconstruction logic, which used the
    /// final location heartbeat before a long stay as the next trip's start.
    private static func repairAutomaticTransportStartsAfterDormantGap(
        _ records: [TransportRecord],
        rawPoints: [CLLocation],
        startOfDay: Date,
        preferredAuto: TransportType,
        preferredCycling: TransportType,
        preferredTransport: TransportType?
    ) async -> Bool {
        var changed = false
        for record in records where record.manualTypeRaw == nil && record.statusRaw != "ignored" {
            guard let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: record.pointsData) else { continue }
            let observed = decoded
                .filter { $0.isSyntheticPadding != true && $0.timestamp != nil }
                .sorted { $0.timestamp! < $1.timestamp! }
            guard observed.count >= 2 else { continue }
            let locations = transportRouteEvidence(record)
            // Prefer original samples: a replaced route can have discarded
            // the stationary heartbeat needed to estimate wakeup departure.
            let original = rawPoints.filter {
                $0.timestamp >= record.startTime && $0.timestamp <= record.endTime
            }
            var evidence = original.count >= 2 ? original : locations
            if let anchor = locations.first, let first = evidence.first,
               anchor.timestamp < first.timestamp {
                evidence.insert(anchor, at: 0)
            }
            let observation = transportObservationAfterDormantGap(evidence)
            let repairedStart: Date
            if observation.points.count < evidence.count {
                repairedStart = observation.inferredStartTime
            } else {
                if let firstRaw = original.first,
                   firstRaw.timestamp.timeIntervalSince(record.startTime)
                    <= AppConfig.shared.transportDepartureMaximumBackfillDuration {
                    continue
                }
                repairedStart = automaticTransportStart(
                    record, proposedStart: record.startTime, trustedStart: record.startTime
                )
            }
            guard repairedStart > record.startTime, repairedStart < record.endTime else { continue }

            record.startTime = repairedStart
            record.day = startOfDay
            let duration = record.endTime.timeIntervalSince(repairedStart)
            guard duration > 0 else { continue }
            record.averageSpeed = record.distance / duration

#if !WIDGET_EXTENSION
            let metrics = await HealthManager.shared.fetchMetrics(from: repairedStart, to: record.endTime)
            let motionType = await HealthManager.shared.queryMostFrequentActivity(from: repairedStart, to: record.endTime)
#else
            let metrics = (steps: 0, distance: 0.0, floors: 0)
            let motionType = MotionType.unknown
#endif
            record.stepCount = metrics.steps
            record.typeRaw = TransportType.from(
                speed: record.averageSpeed,
                motionType: motionType,
                stepCount: metrics.steps,
                walkingDistance: metrics.distance,
                floorsClimbed: metrics.floors,
                duration: duration,
                distanceMeters: record.distance,
                pointCount: observation.points.count,
                observedPointCount: observation.points.count,
                preferredAutomotive: preferredAuto,
                preferredCycling: preferredCycling,
                preferredTransport: preferredTransport
            ).rawValue
            changed = true
        }
        return changed
    }
    
    // --- 地理编码限频解析器 ---
    @MainActor
    private static var isResolving = false

    @MainActor
    static func startControlledAddressResolution(in context: ModelContext) {
        guard !isResolving else { return }
        isResolving = true
        
        let container = context.container
        
        Task.detached {
            let bgContext = ModelContext(container)
            let lookback = Double(AppConfig.shared.habitAnalysisLookbackDays)
            let sevenDaysAgo = Date().addingTimeInterval(-lookback * 24 * 3600)
            
            // 1. 获取最近一周的所有足迹，然后在内存中精细化过滤，避开复杂的 #Predicate 宏
            let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
                $0.startTime > sevenDaysAgo
            })
            let recentFps = (try? bgContext.fetch(fpDesc)) ?? []
            let pendingFps = recentFps.filter { 
                $0.address == nil || $0.address == ""
            }.sorted { $0.startTime > $1.startTime }
            
            // 2. 获取最近一周的所有交通记录
            let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
                $0.startTime > sevenDaysAgo
            })
            let recentTps = (try? bgContext.fetch(tpDesc)) ?? []
            let pendingTps = recentTps.filter {
                $0.startLocation == "起点" || $0.endLocation == "终点" || $0.startLocation == "正在获取位置..."
            }
            
            // 按照时间倒序一个一个解
            for fp in pendingFps {
                let coord = CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
                let addr = await resolveSingleAddress(coordinate: coord)
                if !addr.isEmpty {
                    fp.address = addr
                    try? bgContext.save()
                }
                try? await Task.sleep(nanoseconds: 500_000_000) // 每 0.5 秒查一个
            }
            
            for tp in pendingTps {
                if tp.startLocation == "起点" {
                    if let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: tp.pointsData), let first = decoded.first {
                        let coord = CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon)
                        tp.startLocation = await resolveSingleAddress(coordinate: coord)
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                
                if tp.endLocation == "终点" {
                    if let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: tp.pointsData), let last = decoded.last {
                        let coord = CLLocationCoordinate2D(latitude: last.lat, longitude: last.lon)
                        tp.endLocation = await resolveSingleAddress(coordinate: coord)
                    }
                }
                try? bgContext.save()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            
            await MainActor.run {
                isResolving = false
            }
        }
    }

    private static func resolveAddresses(for date: Date, in context: ModelContext) async {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else { return }
        
        let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay
        })
        let fps = (try? context.fetch(fpDesc)) ?? []
        let pendingFps = fps.filter { $0.address == nil || $0.address == "" || $0.address == "未知地点" || $0.address == "正在获取位置..." }.sorted { $0.startTime < $1.startTime }
        
        for fp in pendingFps {
            let coord = CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
            let addr = await resolveSingleAddress(coordinate: coord)
            if !addr.isEmpty {
                fp.address = addr
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        
        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay
        })
        let tps = (try? context.fetch(tpDesc)) ?? []
        let pendingTps = tps.filter { $0.startLocation == "起点" || $0.endLocation == "终点" || $0.startLocation == "正在获取位置..." }.sorted { $0.startTime < $1.startTime }
        
        for tp in pendingTps {
            if tp.startLocation == "起点" || tp.startLocation == "正在获取位置..." {
                if let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: tp.pointsData), let first = decoded.first {
                    let coord = CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon)
                    let addr = await resolveSingleAddress(coordinate: coord)
                    if !addr.isEmpty {
                        tp.startLocation = addr
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            if tp.endLocation == "终点" || tp.endLocation == "正在获取位置..." {
                if let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: tp.pointsData), let last = decoded.last {
                    let coord = CLLocationCoordinate2D(latitude: last.lat, longitude: last.lon)
                    let addr = await resolveSingleAddress(coordinate: coord)
                    if !addr.isEmpty {
                        tp.endLocation = addr
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        
    }

    private static func resolveSingleAddress(coordinate: CLLocationCoordinate2D) async -> String {
        await TimelineBuilder.resolveEndpoint(coordinate: coordinate).name
    }

    static func coordinate(at time: Date, in items: [TimelineItem]) -> CLLocationCoordinate2D? {
        guard !items.isEmpty else { return nil }
        
        for item in items {
            switch item {
            case .footprint(let fp):
                if time >= fp.startTime && time <= fp.endTime {
                    return CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
                }
            case .transport(let tp):
                if time >= tp.startTime && time <= tp.endTime {
                    if !tp.pathPoints.isEmpty {
                        // Find the closest point in time
                        var closestPoint: CLLocationCoordinate2D?
                        var minTimeDiff = TimeInterval.infinity
                        for p in tp.pathPoints {
                            let pTime = p.timestamp ?? tp.startTime
                            let diff = abs(time.timeIntervalSince(pTime))
                            if diff < minTimeDiff {
                                minTimeDiff = diff
                                closestPoint = p.coordinate
                            }
                        }
                        return closestPoint ?? tp.points.first
                    } else if !tp.points.isEmpty {
                        // Interpolate by time proportion if no timestamps on points
                        let totalDuration = tp.endTime.timeIntervalSince(tp.startTime)
                        guard totalDuration > 0 else { return tp.points.first }
                        
                        let progress = max(0, min(1, time.timeIntervalSince(tp.startTime) / totalDuration))
                        let totalPoints = tp.points.count
                        
                        let exactIndex = CGFloat(progress) * CGFloat(totalPoints - 1)
                        let lowerIndex = Int(floor(exactIndex))
                        let upperIndex = Int(ceil(exactIndex))
                        
                        guard lowerIndex >= 0 && upperIndex < totalPoints else { return tp.points.first }
                        
                        if lowerIndex == upperIndex {
                            return tp.points[lowerIndex]
                        }
                        
                        let ratio = Double(exactIndex - CGFloat(lowerIndex))
                        let p1 = tp.points[lowerIndex]
                        let p2 = tp.points[upperIndex]
                        
                        let lat = p1.latitude + (p2.latitude - p1.latitude) * ratio
                        let lon = p1.longitude + (p2.longitude - p1.longitude) * ratio
                        
                        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
                    }
                }
            }
        }
        
        // If time is before the first item or after the last item
        let sortedItems = items.sorted { $0.startTime < $1.startTime }
        if let first = sortedItems.first, time < first.startTime {
            switch first {
            case .footprint(let fp): return CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
            case .transport(let tp): return tp.points.first
            }
        }
        
        if let last = sortedItems.last, time > last.endTime {
            switch last {
            case .footprint(let fp): return CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude)
            case .transport(let tp): return tp.points.last
            }
        }
        
        return nil
    }
}

extension PersistentTimelineBuilder {
    /// Returns items bound to `context`, so it stays on the caller's actor.
    /// Callers that only need the persisted repairs or transport values should
    /// use `repairTimelineDay(for:container:)` / `fetchTimelineTransports(for:container:)`,
    /// which do the same work on a background context.
    @MainActor
    static func fetchTimeline(for date: Date, in context: ModelContext) -> [TimelineItem] {
        timelineItems(for: date, in: context)
    }

    /// Background variant of `fetchTimeline` for callers that only need its
    /// persisted cross-day/continuation repairs.
    static func repairTimelineDay(for date: Date, container: ModelContainer) async {
        await Task.detached(priority: .userInitiated) {
            _ = timelineItems(for: date, in: ModelContext(container))
        }.value
    }

    /// Background variant of `fetchTimeline` returning only the aligned
    /// transport values (newest first, as in `fetchTimeline`).
    static func fetchTimelineTransports(for date: Date, container: ModelContainer) async -> [Transport] {
        await Task.detached(priority: .userInitiated) { () -> [Transport] in
            timelineItems(for: date, in: ModelContext(container)).compactMap { item -> Transport? in
                guard case .transport(let transport) = item else { return nil }
                return transport
            }
        }.value
    }

    private static func timelineItems(for date: Date, in context: ModelContext) -> [TimelineItem] {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!
        
        // 足迹的时间范围要限制在0点到次日0点：包含所有与当天有交集的记录
        let fpDescriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusValue != "ignored"
        })
        var fps = (try? context.fetch(fpDescriptor)) ?? []

        if normalizeCrossDayFootprints(fps, calendar: calendar, context: context) {
            try? context.save()
            fps = (try? context.fetch(fpDescriptor)) ?? []
        }
        
        let tpDescriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        })
        let tps = (try? context.fetch(tpDescriptor)) ?? []
        if Footprint.absorbAdjacentAutomaticContinuations(fps, transports: tps, context: context) {
            try? context.save()
            fps = (try? context.fetch(fpDescriptor)) ?? []
        }
        
        var items: [TimelineItem] = []
        for fp in fps {
            items.append(.footprint(fp))
        }
        for tp in tps {
            // Clip only the day-specific view model. Fetching a timeline is a
            // read operation and must never truncate the persisted trip merely
            // because it crosses midnight.
            let boundedStart = max(tp.startTime, startOfDay)
            let boundedEnd = min(max(tp.endTime, boundedStart), endOfDay)
            var pts: [CLLocationCoordinate2D] = []
            var pathPoints: [TransportPathPoint] = []
            do {
                let boundedPoints = DashboardRouteArchive.transportPoints(data: tp.pointsData, start: tp.startTime, end: tp.endTime,
                    boundedStart: boundedStart, boundedEnd: boundedEnd)
                pts = boundedPoints.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                pathPoints = boundedPoints.map {
                    TransportPathPoint(
                        coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon),
                        timestamp: $0.timestamp,
                        isSyntheticPadding: $0.isSyntheticPadding ?? false
                    )
                }
            }
            let tType = TransportType(rawValue: tp.typeRaw) ?? .slow
            let mType = tp.manualTypeRaw != nil ? TransportType(rawValue: tp.manualTypeRaw!) : nil
            
            let t = Transport(
                id: tp.recordID,
                startTime: boundedStart,
                endTime: boundedEnd,
                startLocation: tp.startLocation,
                endLocation: tp.endLocation,
                type: tType,
                distance: tp.distance,
                averageSpeed: tp.averageSpeed,
                points: pts,
                pathPoints: pathPoints.isEmpty ? nil : pathPoints,
                manualType: mType
            )
            items.append(.transport(t))
        }
        
        items.sort { a, b in
            a.startTime < b.startTime
        }
        
        let allPlaces = (try? context.fetch(FetchDescriptor<Place>())) ?? []
        let litePlaces = allPlaces.map { TimelineBuilder.convertToPlaceLite($0) }
        
        let alignedItems = TimelineBuilder.alignTransportLocations(items, allPlaces: litePlaces)
        
        return alignedItems.sorted { $0.startTime > $1.startTime }
    }

    private static func normalizeCrossDayFootprints(_ footprints: [Footprint], calendar: Calendar, context: ModelContext) -> Bool {
        var didChange = false

        for footprint in footprints {
            guard footprint.endTime > footprint.startTime else { continue }
            let startDay = calendar.startOfDay(for: footprint.startTime)
            let effectiveEndTime = footprint.endTime.addingTimeInterval(-0.001)
            let endDay = calendar.startOfDay(for: max(footprint.startTime, effectiveEndTime))
            guard startDay != endDay else {
                if footprint.date != startDay {
                    footprint.date = startDay
                    didChange = true
                }
                continue
            }

            splitCrossDayFootprint(footprint, calendar: calendar, context: context)
            didChange = true
        }

        return didChange
    }

    /// Shared by live ingestion and normalization of already persisted stays.
    static func calendarDayIntervals(
        start: Date, end: Date, calendar: Calendar = .current
    ) -> [(start: Date, end: Date)] {
        var intervals: [(start: Date, end: Date)] = []
        var cursor = start
        while cursor < end {
            guard let nextDay = calendar.date(byAdding: .day, value: 1,
                                               to: calendar.startOfDay(for: cursor)) else { break }
            let segmentEnd = min(end, nextDay)
            guard segmentEnd > cursor else { break }
            intervals.append((start: cursor, end: segmentEnd))
            cursor = segmentEnd
        }
        return intervals
    }

    private static func splitCrossDayFootprint(_ footprint: Footprint, calendar: Calendar, context: ModelContext) {
        let originalStart = footprint.startTime
        let originalEnd = footprint.endTime
        let originalLocations = footprint.footprintLocations
        let originalPhotoAssetIDs = footprint.photoAssetIDs
        
        // Fetch all assets once to know their creation dates
        var assetCreationDates: [String: Date] = [:]
        if !originalPhotoAssetIDs.isEmpty {
            for storedIdentifier in originalPhotoAssetIDs {
                // TimelineBuilder is shared with the Live Activity extension, while
                // PhotoService belongs to the main app target. Stored identifiers
                // created on this device can be queried directly here; cross-device
                // identifier resolution remains an app/UI responsibility.
                let result = PHAsset.fetchAssets(withLocalIdentifiers: [storedIdentifier], options: nil)
                if let date = result.firstObject?.creationDate {
                    assetCreationDates[storedIdentifier] = date
                }
            }
        }
        
        var segmentIndex = 0

        for interval in calendarDayIntervals(start: originalStart, end: originalEnd, calendar: calendar) {
            let segmentStart = interval.start
            let segmentEnd = interval.end
            let segmentDay = calendar.startOfDay(for: segmentStart)

            let segmentLocations = proportionalLocations(
                from: originalLocations,
                segmentStart: segmentStart,
                segmentEnd: segmentEnd,
                originalStart: originalStart,
                originalEnd: originalEnd
            )

            var segmentPhotoIDs: [String] = []
            for id in originalPhotoAssetIDs {
                if let date = assetCreationDates[id] {
                    if date >= segmentStart && date < segmentEnd {
                        segmentPhotoIDs.append(id)
                    }
                } else {
                    if segmentIndex == 0 {
                        segmentPhotoIDs.append(id)
                    }
                }
            }

            let isLastSegment = (segmentEnd == originalEnd)

            if isLastSegment {
                footprint.date = segmentDay
                footprint.startTime = segmentStart
                footprint.endTime = segmentEnd
                footprint.footprintLocations = segmentLocations
                footprint.photoAssetIDs = segmentPhotoIDs
            } else {
                let segmentFootprint = Footprint(
                    date: segmentDay,
                    startTime: segmentStart,
                    endTime: segmentEnd,
                    footprintLocations: segmentLocations,
                    locationHash: "\(footprint.locationHash)_DAY_\(segmentIndex)",
                    duration: segmentEnd.timeIntervalSince(segmentStart),
                    reason: footprint.reason,
                    status: footprint.status,
                    aiScore: footprint.aiScore,
                    isHighlight: footprint.isHighlight,
                    placeID: footprint.placeID,
                    photoAssetIDs: segmentPhotoIDs,
                    address: footprint.address,
                    isPlaceSuggestionIgnored: footprint.isPlaceSuggestionIgnored,
                    aiAnalyzed: footprint.aiAnalyzed,
                    isAddressEditedByHand: footprint.isAddressEditedByHand,
                    activityTypeValue: footprint.activityTypeValue,
                    stepCount: footprint.stepCount,
                    walkingDistance: footprint.walkingDistance,
                    floorsAscended: footprint.floorsAscended
                )
                context.insert(segmentFootprint)
            }

            segmentIndex += 1
        }
    }

    private static func proportionalLocations(
        from locations: [CLLocationCoordinate2D],
        segmentStart: Date,
        segmentEnd: Date,
        originalStart: Date,
        originalEnd: Date
    ) -> [CLLocationCoordinate2D] {
        guard !locations.isEmpty else { return [] }
        guard locations.count > 1 else { return locations }

        let totalDuration = originalEnd.timeIntervalSince(originalStart)
        guard totalDuration > 0 else { return locations }

        let maxIndex = locations.count - 1
        let startRatio = max(0, min(1, segmentStart.timeIntervalSince(originalStart) / totalDuration))
        let endRatio = max(startRatio, min(1, segmentEnd.timeIntervalSince(originalStart) / totalDuration))
        let lowerIndex = max(0, min(maxIndex, Int(floor(startRatio * Double(maxIndex)))))
        let upperIndex = max(lowerIndex, min(maxIndex, Int(ceil(endRatio * Double(maxIndex)))))

        return Array(locations[lowerIndex...upperIndex])
    }
}

/// Serializes day synchronizations off the main actor. Previously every
/// syncDay ran on the main actor; one background job at a time keeps the same
/// ordering guarantees between days while the per-day lock stays in syncDay.
actor SyncDayWorker {
    static let shared = SyncDayWorker()
    private var tail: Task<Bool, Never>?

    func refreshStay(_ operation: @escaping @Sendable () -> (CLLocation?, Bool)) async -> (CLLocation?, Bool) {
        let previous = tail
        let job = Task.detached(priority: .utility) {
            _ = await previous?.value
            return operation()
        }
        tail = Task {
            let result = await job.value
            return result.1
        }
        return await job.value
    }

    func run(date: Date, container: ModelContainer, runConsolidation: Bool) async -> Bool {
        let previous = tail
        let job = Task.detached(priority: .userInitiated) { () -> Bool in
            _ = await previous?.value
            guard !Task.isCancelled else { return false }
            return await PersistentTimelineBuilder.commitSynchronizedDay(
                date: date, container: container, runConsolidation: runConsolidation
            )
        }
        tail = job
        return await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            job.cancel()
        }
    }
}

/// Thread-safe memo of the decoded route evidence used by
/// `hasMinimumAutomaticTransportSpan`. Keyed by record ID and only served
/// while the stored pointsData still matches. Never persisted.
final class TransportRouteSpanCache: @unchecked Sendable {
    enum Evidence {
        case undecodable
        case insufficientObservations
        case observedSpan(Double)
    }

    private final class Entry {
        let pointsData: Data
        let evidence: Evidence
        init(pointsData: Data, evidence: Evidence) {
            self.pointsData = pointsData
            self.evidence = evidence
        }
    }

    static let shared = TransportRouteSpanCache()
    private let cache = NSCache<NSUUID, Entry>()

    func evidence(for id: UUID, pointsData: Data) -> Evidence {
        let key = id as NSUUID
        if let cached = cache.object(forKey: key), cached.pointsData == pointsData {
            return cached.evidence
        }
        let evidence = Self.computeEvidence(pointsData)
        cache.setObject(Entry(pointsData: pointsData, evidence: evidence), forKey: key)
        return evidence
    }

    private static func computeEvidence(_ pointsData: Data) -> Evidence {
        guard let decoded = try? JSONDecoder().decode([CodableCoordinate].self, from: pointsData) else {
            return .undecodable
        }
        let valid = decoded.filter {
            CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))
        }
        let observed = valid.filter { $0.isSyntheticPadding != true }
        guard observed.count >= 2 else { return .insufficientObservations }
        let coordinates = observed.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        return .observedSpan(TimelineBuilder.calculateMaxDiameter(coordinates))
    }
}

extension TimelineBuilder {
    static func resolveEndpoint(coordinate: CLLocationCoordinate2D) async -> (name: String, city: String?) {
        do {
            let geocoder = CLGeocoder()
            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let placemarks = try await geocoder.reverseGeocodeLocation(location)
            if let placemark = placemarks.first {
                let name = await resolveProminentPOI(coordinate: coordinate, placemark: placemark)
                return (name, placemark.locality ?? placemark.administrativeArea)
            }
        } catch {
            print("Geocoder failed: \(error)")
        }
        return ("", nil)
    }

    static func resolveProminentPOI(coordinate: CLLocationCoordinate2D, placemark: CLPlacemark) async -> String {
        let baseName = bestPlaceName(from: placemark)
        
        let targetKeywords = ["场", "馆", "院", "中心", "公园", "乐园", "景区", "大学", "城", "大厦", "广场", "医院"]
        
        // 如果 baseName 已经包含了目标后缀，或者不需要增强，直接返回
        if targetKeywords.contains(where: { baseName.contains($0) }) {
            return baseName
        }
        
        // 去 MKLocalSearch 寻找附近的更高级的 POI
        let req = MKLocalPointsOfInterestRequest(center: coordinate, radius: 100)
        req.pointOfInterestFilter = .includingAll
        if let resp = try? await MKLocalSearch(request: req).start() {
            // 优先找包含这些关键字且没有被严格过滤名单过滤的地点
            for item in resp.mapItems {
                if let name = item.name, cleanAndFilterName(name) != nil {
                    // 如果这个 POI 名字里包含我们要找的关键字
                    if targetKeywords.contains(where: { name.contains($0) }) {
                        return name
                    }
                }
            }
            
            // 如果没找到含有关键字的，但 baseName 是很通用的道路/区域名，
            // 则随便拿第一个没有被过滤的 POI 顶替，也好过只显示“某某路”。
            let isGeneric = baseName.hasSuffix("路") || baseName.hasSuffix("街") || baseName.hasSuffix("道") || baseName.hasSuffix("区") || baseName.hasSuffix("巷") || baseName == "未知位置"
            if isGeneric {
                if let firstGood = resp.mapItems.first(where: { cleanAndFilterName($0.name ?? "") != nil }) {
                    return firstGood.name!
                }
            }
        }
        
        return baseName
    }

    static func bestPlaceName(from placemark: CLPlacemark) -> String {
        // 1. 优先使用苹果定义的大区域 (areasOfInterest)。迪士尼乐园等都在这里。
        if let aoi = placemark.areasOfInterest?.first, let cleaned = cleanBasicSuffixes(from: aoi) {
            return cleaned
        }
        
        // 2. 如果没有大区域，检查 name。name 包含具体门牌号和小店，所以要过严格黑名单。
        if let name = placemark.name, let cleaned = cleanAndFilterName(name) {
            return cleaned
        }
        
        // 3. 如果 name 也是小店被过滤了，降级到道路名。
        if let street = placemark.thoroughfare, let cleaned = cleanBasicSuffixes(from: street) {
            return cleaned
        }
        
        // 4. 最后兜底：行政区
        let fallback = [placemark.locality, placemark.subLocality]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined()
            
        return fallback.isEmpty ? "未知位置" : fallback
    }

    private static func cleanBasicSuffixes(from rawName: String) -> String? {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        let strippingPatterns = [
            "\\d+\\s*[号弄室层楼栋座幢期区]",
            "[\\dA-Za-z一二三四五六七八九十]+[号楼栋座幢期区]",
            "[A-Za-z]\\s*[座栋区楼口]",
            "第?[一二三四五六七八九十\\d]+[单元部口]",
            "[东南西北]+门",
            "-\\s*.*$"
        ]

        for pattern in strippingPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(name.startIndex..., in: name)
                name = regex.stringByReplacingMatches(in: name, options: [], range: range, withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        
        return name.isEmpty ? nil : name
    }

    private static func cleanAndFilterName(_ rawName: String) -> String? {
        guard let name = cleanBasicSuffixes(from: rawName) else { return nil }

        let finePatterns = [
            // 特定小地点及出入口
            "单元", "门牌", "入口", "出口", "门$", "站台", "公交站", "地铁口", "进站口", "出站口", "安检", "售票处", "检票口",
            
            // 零售与生活服务
            "柜台", "摊", "铺", "档口", "小卖部", "工作室", "修理", "维修", "营业厅", "门店",
            "分店", "便利店", "超市", "驿站", "快递", "中介", "洗衣", "美容", "美甲", "美发",
            "理发", "诊所", "药房", "药店", "公厕", "厕所", "洗手间", "ATM", "银行", "车行",
            "菜市场", "农贸市场", "菜场",
            
            // 餐饮与休闲
            "餐厅", "咖啡", "奶茶", "小店", "商铺", "快餐", "外卖", "茶饮", "甜品", "小吃",
            "烧烤", "火锅", "面馆", "粉店", "酒吧", "网吧", "烤肉", "料理", "大排档", "麻辣烫",
            "串串", "点心", "烘焙", "酒馆", "茶楼", "茶馆", "美食", "排骨", "鸭脖", "炸鸡", "汉堡", "炸串", "便当",
            
            // 排除所有以"店"结尾的名字，特赦"酒店"、"饭店"、"大店"
            "[^酒饭大]店$" 
        ]

        if finePatterns.contains(where: { name.range(of: $0, options: .regularExpression) != nil }) {
            return nil
        }

        return name
    }
}
