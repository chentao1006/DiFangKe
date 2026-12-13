import WidgetKit
import Foundation
import CoreLocation
import SwiftData
import Combine
import SwiftUI
import MapKit
import CloudKit
import Photos
import Network

// MARK: - 位置建议结构体
struct LocationSuggestion: Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var address: String
    var coordinate: CLLocationCoordinate2D
    var isExistingPlace: Bool = false
    var placeID: UUID?
    var category: String?

    static func == (lhs: LocationSuggestion, rhs: LocationSuggestion) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - 原始轨迹点包装（附带漂移标记）
struct RawPointEntry {
    let location: CLLocation
    let isDriftPoint: Bool
    let originalIndex: Int
}

// MARK: - 原始坐标持久化存储（按天存储至 CSV 文件）
final class RawLocationStore {
    static let shared = RawLocationStore()
    static let autoBackupEnabledKey = "isRawTrajectoryICloudAutoBackupEnabled"
    
    private let fileManager = FileManager.default
    private let directoryName = "RawLocations"
    private let saveQueue = DispatchQueue(label: "com.ct106.difangke.rawsave", qos: .utility)
#if !WIDGET_EXTENSION
    // UIKit task lifetime belongs to the main actor; the file queue captures
    // this isolated owner rather than the non-Sendable store itself.
    @MainActor private final class WriteLifecycle {
        private var pendingWrites = 0
        private var backgroundTask = UIBackgroundTaskIdentifier.invalid

        func begin() {
            pendingWrites += 1
            guard backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "RawLocationWrite") { [weak self] in
                Task { @MainActor in self?.endBackgroundTask() }
            }
        }

        func finish() {
            pendingWrites -= 1
            guard pendingWrites == 0 else { return }
            endBackgroundTask()
        }

        private func endBackgroundTask() {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    @MainActor private lazy var writeLifecycle = WriteLifecycle()
#endif
    
    private init() {
        createDirectoryIfNeeded()
    }
    
    private var documentsDirectory: URL {
        // 彻底回退：直接使用标准 Documents 目录，确保能读到用户已有的存量文件
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    
    private var baseDirectory: URL {
        documentsDirectory.appendingPathComponent(directoryName)
    }
    
    private func createDirectoryIfNeeded() {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
    }
    
    private var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: "raw_location_device_id") {
            return id
        }
        let id = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: "raw_location_device_id")
        return id
    }

    var currentDeviceIdentifier: String {
        deviceID
    }

    private var currentDeviceName: String {
        UIDevice.current.name
    }

    func preferredRecordingDeviceID() -> String {
        return deviceID
    }

    func availableDatesForPreferredRecordingDevice() -> Set<Date> {
        guard let files = try? fileManager.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil) else {
            return []
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"

        var dates = Set<Date>()
        for fileURL in files where fileURL.pathExtension == "csv" {
            let fileName = fileURL.lastPathComponent
            guard let parsedDeviceID = parseDeviceID(fromFileName: fileName), parsedDeviceID == preferredRecordingDeviceID() else {
                continue
            }
            let dateString = String(fileName.prefix(10))
            if let date = formatter.date(from: dateString) {
                dates.insert(Calendar.current.startOfDay(for: date))
            }
        }
        return dates
    }

    private func getFileURL(for date: Date, device: String? = nil) -> URL {
        Self.getFileURL(for: date, device: device, directory: baseDirectory)
    }

    private static func getFileURL(for date: Date, device: String? = nil, directory: URL) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let baseName = formatter.string(from: date)
        let fileName = device == nil ? "\(baseName).csv" : "\(baseName)-\(device!).csv"
        return directory.appendingPathComponent(fileName)
    }
    
#if !WIDGET_EXTENSION
    /// 保存单个位置点到当日文件
    @MainActor
    func saveLocation(_ location: CLLocation, completion: (@MainActor @Sendable () -> Void)? = nil) {
        let lifecycle = writeLifecycle
        lifecycle.begin()
        let directory = baseDirectory
        saveQueue.async {
            defer { Task { @MainActor in lifecycle.finish() } }
            let url = Self.getFileURL(for: location.timestamp, directory: directory)
            let line = "\(location.timestamp.timeIntervalSince1970),\(location.coordinate.latitude),\(location.coordinate.longitude),\(location.horizontalAccuracy),\(location.speed)\n"
            
            do {
                let data = Data(line.utf8)
                if FileManager.default.fileExists(atPath: url.path) {
                    let fileHandle = try FileHandle(forWritingTo: url)
                    defer { try? fileHandle.close() }
                    try fileHandle.seekToEnd()
                    try fileHandle.write(contentsOf: data)
                } else {
                    try data.write(to: url)
                }
            } catch {
                print("[RawLocationStore] Failed to persist sample at \(location.timestamp): \(error)")
                return
            }

            // Timeline reconstruction reads this file.  Run dependent work only
            // after the serial write has completed, otherwise a departure or
            // arrival point can be absent from the automatic pass and will only
            // appear when the user manually regenerates later.
            if let completion {
                DispatchQueue.main.async(execute: completion)
            }
        }
    }
    
#endif
    func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            saveQueue.async { continuation.resume() }
        }
    }

    /// 读取指定日期的所有坐标点
    func loadLocations(for date: Date, filtered: Bool = true) -> [CLLocation] {
        let url = getFileURL(for: date)
        // 核心：移除 .mappedIfSafe，防止读取实时写入的文件时失败
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let content = String(data: data, encoding: .utf8) else { return [] }
        
        var locations: [CLLocation] = []

        content.enumerateLines { line, _ in
            if line.isEmpty { return }
            let parts = line.split(separator: ",", maxSplits: 4, omittingEmptySubsequences: true)
            if parts.count >= 3,
               let ts = Double(parts[0]),
               let lat = Double(parts[1]),
               let lon = Double(parts[2]) {
                
                let accuracy = parts.count > 3 ? (Double(parts[3]) ?? 0) : 0
                let speed = parts.count > 4 ? (Double(parts[4]) ?? 0) : 0
                
                let loc = CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                    altitude: 0,
                    horizontalAccuracy: accuracy,
                    verticalAccuracy: 0,
                    course: 0,
                    speed: speed,
                    timestamp: Date(timeIntervalSince1970: ts)
                )
                
                locations.append(loc)
            }
        }
        return normalizedChronologicalLocations(locations, filtered: filtered)
    }
    
    /// 获取最近一段的点。如果提供了 since，则至少获取到 since 那个时间点。
    func loadRecentLocations(lookbackHours: Double? = nil, since: Date? = nil) -> [CLLocation] {
        let now = Date()
        let lookback = lookbackHours ?? AppConfig.shared.locationLookbackHours
        let defaultThreshold = now.addingTimeInterval(-lookback * 3600)
        let threshold = since.map { min($0, defaultThreshold) } ?? defaultThreshold
        
        // 限制回溯至最大限制内，防止数据量过大导致崩溃
        let finalThreshold = max(threshold, now.addingTimeInterval(-AppConfig.shared.locationLookbackMaxHours * 3600))
        
        let today = loadLocations(for: now)
        var recent = today.filter { $0.timestamp >= finalThreshold }
        
        if finalThreshold < Calendar.current.startOfDay(for: now) {
            let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
            let yesterdayLocations = loadLocations(for: yesterday)
            let yesterdayRecent = yesterdayLocations.filter { $0.timestamp >= finalThreshold }
            recent = yesterdayRecent + recent
        }
        
        return recent
    }

    /// 读取指定日期的所有坐标点，仅返回当前选定记录设备的轨迹
    func loadAllDevicesLocations(for date: Date, filtered: Bool = true) -> [CLLocation] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let datePrefix = formatter.string(from: date)
        
        guard let files = try? fileManager.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        
        var allPoints: [CLLocation] = []
        let selectedDeviceID = preferredRecordingDeviceID()
        let relevantFiles = files.filter {
            $0.lastPathComponent.hasPrefix(datePrefix) &&
            $0.pathExtension == "csv" &&
            parseDeviceID(fromFileName: $0.lastPathComponent) == selectedDeviceID
        }
        
        for fileURL in relevantFiles {
            let dayPoints = loadLocations(fromURL: fileURL, filtered: filtered)
            allPoints.append(contentsOf: dayPoints)
        }
        
        // 核心修复：去重。不同设备可能同步了相同的时间点，或者同一设备多次上传。
        // 使用 Dictionary 按时间戳去重，保留精度更高（accuracy 越小越好）的点。
        var uniquePoints: [TimeInterval: CLLocation] = [:]
        for p in allPoints {
            let ts = p.timestamp.timeIntervalSince1970
            if let existing = uniquePoints[ts] {
                if p.horizontalAccuracy < existing.horizontalAccuracy {
                    uniquePoints[ts] = p
                }
            } else {
                uniquePoints[ts] = p
            }
        }
        
        let sorted = uniquePoints.values.sorted { $0.timestamp < $1.timestamp }
        return filtered ? RawLocationStore.filterRidiculousSpikes(sorted) : sorted
    }
    
    private func loadLocations(fromURL url: URL, filtered: Bool = true) -> [CLLocation] {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else { return [] }
        
        var locations: [CLLocation] = []
        
        content.enumerateLines { line, _ in
            if line.isEmpty { return }
            let parts = line.split(separator: ",", maxSplits: 4, omittingEmptySubsequences: true)
            if parts.count >= 3,
               let ts = Double(parts[0]),
               let lat = Double(parts[1]),
               let lon = Double(parts[2]) {
                
                let accuracy = parts.count > 3 ? (Double(parts[3]) ?? 0) : 0
                let speed = parts.count > 4 ? (Double(parts[4]) ?? 0) : 0
                
                let loc = CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                    altitude: 0,
                    horizontalAccuracy: accuracy,
                    verticalAccuracy: 0,
                    course: 0,
                    speed: speed,
                    timestamp: Date(timeIntervalSince1970: ts)
                )
                
                locations.append(loc)
            }
        }
        return normalizedChronologicalLocations(locations, filtered: filtered)
    }

    /// Disk append order is not guaranteed to be timestamp order because Core
    /// Location may deliver a delayed background batch after a newer fix. Route
    /// validation must always operate on chronological samples.
    private func normalizedChronologicalLocations(
        _ locations: [CLLocation], filtered: Bool
    ) -> [CLLocation] {
        var bestByTimestamp: [TimeInterval: CLLocation] = [:]
        for location in locations {
            let timestamp = location.timestamp.timeIntervalSince1970
            if let existing = bestByTimestamp[timestamp] {
                let existingAccuracy = existing.horizontalAccuracy >= 0
                    ? existing.horizontalAccuracy : .greatestFiniteMagnitude
                let candidateAccuracy = location.horizontalAccuracy >= 0
                    ? location.horizontalAccuracy : .greatestFiniteMagnitude
                if candidateAccuracy < existingAccuracy {
                    bestByTimestamp[timestamp] = location
                }
            } else {
                bestByTimestamp[timestamp] = location
            }
        }

        let chronological = bestByTimestamp.values.sorted { $0.timestamp < $1.timestamp }
        // A precise fix returning from a bad cluster looks impossibly fast when
        // compared with that cluster. Keep it until the drift pass can decide
        // which side of the jump was wrong using the complete time sequence.
        return filtered ? RawLocationStore.filterRidiculousSpikes(chronological) : chronological
    }
    
    /// 从源文件中彻底删除某个点 (匹配时间戳)
    /// 用 continuation 桥接到 saveQueue，避免在 Swift Concurrency 线程上做同步阻塞等待
    /// (queue.sync 会触发 "unsafeForcedSync called from Swift Concurrent context")
    func deleteLocation(at timestamp: Double, for date: Date) async {
        let directory = baseDirectory
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            saveQueue.async {
                defer { continuation.resume() }

                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd"
                let prefix = formatter.string(from: date)

                guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
                let targetFiles = files.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "csv" }

                for url in targetFiles {
                    guard let data = try? Data(contentsOf: url),
                          let content = String(data: data, encoding: .utf8) else { continue }

                    let lines = content.components(separatedBy: .newlines)
                    let originalCount = lines.count
                    let filteredLines = lines.filter { line in
                        guard !line.isEmpty else { return false }
                        let parts = line.split(separator: ",")
                        if let ts = Double(parts[0]) {
                            return abs(ts - timestamp) > 0.0001
                        }
                        return true
                    }

                    if filteredLines.count < originalCount - 1 {
                        let newContent = filteredLines.joined(separator: "\n") + "\n"
                        try? newContent.write(to: url, atomically: true, encoding: .utf8)
                    }
                }

                // 异步回主线程通知更新
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: NSNotification.Name("RawLocationDataDeleted"), object: nil, userInfo: ["date": date, "deletedTimestamps": [timestamp]])
                }
            }
        }
    }

    /// 从源文件中批量删除多个点 (匹配时间戳)
    func deleteLocations(at timestamps: Set<Double>, for date: Date) async {
        let directory = baseDirectory
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            saveQueue.async {
                defer { continuation.resume() }

                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd"
                let prefix = formatter.string(from: date)

                guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
                let targetFiles = files.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "csv" }

                for url in targetFiles {
                    guard let data = try? Data(contentsOf: url),
                          let content = String(data: data, encoding: .utf8) else { continue }

                    let lines = content.components(separatedBy: .newlines)
                    let originalCount = lines.count
                    let filteredLines = lines.filter { line in
                        guard !line.isEmpty else { return false }
                        let parts = line.split(separator: ",")
                        if let ts = Double(parts[0]) {
                            for targetTs in timestamps {
                                if abs(ts - targetTs) < 0.0001 { return false }
                            }
                        }
                        return true
                    }

                    if filteredLines.count < originalCount - 1 {
                        let newContent = filteredLines.joined(separator: "\n") + "\n"
                        try? newContent.write(to: url, atomically: true, encoding: .utf8)
                    }
                }

                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: NSNotification.Name("RawLocationDataDeleted"), object: nil, userInfo: ["date": date, "deletedTimestamps": Array(timestamps)])
                }
            }
        }
    }

    /// Delete complete local raw-trajectory files on the same serial queue as
    /// location writes, so deleting today's file cannot race with an append.
    func deleteLocalFiles(at fileURLs: [URL]) async throws {
        let directory = baseDirectory.standardizedFileURL
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            saveQueue.async {
                do {
                    for fileURL in fileURLs {
                        let standardizedURL = fileURL.standardizedFileURL
                        guard standardizedURL.deletingLastPathComponent() == directory,
                              standardizedURL.pathExtension.lowercased() == "csv" else {
                            throw CocoaError(.fileWriteInvalidFileName)
                        }
                        if FileManager.default.fileExists(atPath: standardizedURL.path) {
                            try FileManager.default.removeItem(at: standardizedURL)
                        }
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 核心算法：识别并剔除轨迹中的突发性漂移点（Spike Filter）
    /// 几分钟内跨越数公里又回到附近，属于典型的坐标跳变 (支持连续多点跳转检测)
    static func filterRidiculousSpikes(_ points: [CLLocation]) -> [CLLocation] {
        guard points.count >= 3 else { return points }
        let marked = markDriftPoints(points)
        return marked.filter { !$0.isDriftPoint }.map { $0.location }
    }
    
    /// 高效获取指定日期的总点数（统计行数，不解析对象）
    func getTotalPointsCount(for date: Date) -> Int {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let datePrefix = formatter.string(from: date)
        
        guard let files = try? fileManager.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil) else {
            return 0
        }
        
        var totalCount = 0
        let selectedDeviceID = preferredRecordingDeviceID()
        let relevantFiles = files.filter {
            $0.lastPathComponent.hasPrefix(datePrefix) &&
            $0.pathExtension == "csv" &&
            parseDeviceID(fromFileName: $0.lastPathComponent) == selectedDeviceID
        }
        
        for fileURL in relevantFiles {
            if let content = try? String(contentsOf: fileURL, encoding: .utf8) {
                // 统计换行符数量作为行数估算，比完全解析成 CLLocation 快得多
                let count = content.components(separatedBy: .newlines).filter { !$0.isEmpty }.count
                totalCount += count
            }
        }
        return totalCount
    }

    private func parseDeviceID(fromFileName fileName: String) -> String? {
        guard fileName.hasSuffix(".csv") else { return nil }
        let stem = String(fileName.dropLast(4))
        if stem.count == 10 {
            return deviceID
        }

        guard stem.count > 11 else { return nil }
        let dashIndex = stem.index(stem.startIndex, offsetBy: 10)
        guard stem[dashIndex] == "-" else { return nil }
        return String(stem[stem.index(after: dashIndex)...])
    }

    // --- CloudKit 手动备份相关 ---

    private let cloudDatabase = CKContainer(identifier: "iCloud.com.ct106.difangke").privateCloudDatabase

    struct CloudStorageSummary: Sendable {
        let recordCount: Int
        let earliestDateString: String?
        let latestDateString: String?
    }

    struct CloudRestoreReport: Sendable {
        let restoredCount: Int
        let skippedExistingCount: Int
    }

    private struct CloudTrajectoryRecord: Sendable {
        let recordID: CKRecord.ID
        let dateString: String
        let deviceID: String
    }

    func cloudStorageSummary() async throws -> CloudStorageSummary {
        let records = try await fetchCloudTrajectoryRecords(predicate: NSPredicate(format: "date != %@", ""))
        let dates = records.map(\.dateString).filter { !$0.isEmpty }
        return CloudStorageSummary(
            recordCount: records.count,
            earliestDateString: dates.min(),
            latestDateString: dates.max()
        )
    }

    struct DeletionCutoff {
        private let formatter: DateFormatter
        let day: String

        init(date: Date) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd"
            self.formatter = formatter
            day = formatter.string(from: date)
        }

        func includes(_ candidate: String) -> Bool {
            guard candidate.count == 10, candidate < day,
                  let date = formatter.date(from: candidate) else { return false }
            return formatter.string(from: date) == candidate
        }
    }

    @concurrent
    func cloudDeletionIDs(before cutoff: DeletionCutoff) async throws -> [CKRecord.ID] {
        let records = try await fetchCloudTrajectoryRecords(predicate: NSPredicate(format: "date != %@", ""))
        try Task.checkCancellation()
        return records.filter { cutoff.includes($0.dateString) }.map(\.recordID)
    }

    func deleteCloudTrajectories(recordIDs: [CKRecord.ID]) async throws -> Int {
        let batchSize = 200
        var deletedCount = 0
        var index = 0
        while index < recordIDs.count {
            let batch = Array(recordIDs[index..<min(index + batchSize, recordIDs.count)])
            let operation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: batch)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.modifyRecordsResultBlock = { result in
                    continuation.resume(with: result)
                }
                cloudDatabase.add(operation)
            }
            deletedCount += batch.count
            index += batchSize
        }
        return deletedCount
    }

    func restoreCloudTrajectories(from startDate: Date, through endDate: Date) async throws -> CloudRestoreReport {
        let metadata = try await fetchCloudTrajectoryRecords(
            predicate: NSPredicate(format: "date != %@", "")
        )
        let dateRange = Self.dateStringRange(from: startDate, through: endDate)
        let currentDeviceID = deviceID
        let matchingIDs = await Task.detached(priority: .utility) {
            let matching = metadata.filter { dateRange.contains($0.dateString) }
            return Dictionary(grouping: matching, by: \.dateString).values.compactMap { records in
                records.first(where: { $0.deviceID == currentDeviceID })?.recordID
                    ?? records.sorted(by: { $0.recordID.recordName < $1.recordID.recordName }).first?.recordID
            }
        }.value

        let destinationDirectory = baseDirectory
        var restoredCount = 0
        var skippedExistingCount = 0
        let batchSize = 200
        var index = 0
        while index < matchingIDs.count {
            let batch = Array(matchingIDs[index..<min(index + batchSize, matchingIDs.count)])
            let results = try await cloudDatabase.records(for: batch, desiredKeys: ["date", "deviceID", "file"])
            for (_, result) in results {
                let record = try result.get()
                guard let dateString = record["date"] as? String,
                      !dateString.isEmpty,
                      let asset = record["file"] as? CKAsset,
                      let assetURL = asset.fileURL else { continue }
                let destinationURL = destinationDirectory.appendingPathComponent("\(dateString).csv")
                let didRestore = try await restoreAssetIfAbsent(
                    from: assetURL,
                    to: destinationURL
                )
                if didRestore {
                    restoredCount += 1
                } else {
                    skippedExistingCount += 1
                }
            }
            index += batchSize
        }

        return CloudRestoreReport(
            restoredCount: restoredCount,
            skippedExistingCount: skippedExistingCount
        )
    }

    private func restoreAssetIfAbsent(from sourceURL: URL, to destinationURL: URL) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            saveQueue.async {
                do {
                    let fileManager = FileManager.default
                    guard !fileManager.fileExists(atPath: destinationURL.path) else {
                        continuation.resume(returning: false)
                        return
                    }
                    try fileManager.copyItem(at: sourceURL, to: destinationURL)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func fetchCloudTrajectoryRecords(predicate: NSPredicate) async throws -> [CloudTrajectoryRecord] {
        var records: [CloudTrajectoryRecord] = []
        var cursor: CKQueryOperation.Cursor?

        repeat {
            let page = try await fetchCloudTrajectoryPage(predicate: cursor == nil ? predicate : nil, cursor: cursor)
            records.append(contentsOf: page.records)
            cursor = page.cursor
        } while cursor != nil

        return records
    }

    private func fetchCloudTrajectoryPage(
        predicate: NSPredicate?,
        cursor: CKQueryOperation.Cursor?
    ) async throws -> (records: [CloudTrajectoryRecord], cursor: CKQueryOperation.Cursor?) {
        try await withCheckedThrowingContinuation { continuation in
            let operation: CKQueryOperation
            if let cursor {
                operation = CKQueryOperation(cursor: cursor)
            } else {
                operation = CKQueryOperation(query: CKQuery(recordType: "RawTrajectory", predicate: predicate!))
            }
            // Do not request the CKAsset: a storage overview must not download
            // every trajectory file just to render this screen.
            operation.desiredKeys = ["date", "deviceID"]
            operation.resultsLimit = CKQueryOperation.maximumResults

            let lock = NSLock()
            var pageRecords: [CloudTrajectoryRecord] = []
            var pageError: Error?
            operation.recordMatchedBlock = { recordID, result in
                lock.lock()
                switch result {
                case .success(let record):
                    pageRecords.append(CloudTrajectoryRecord(
                        recordID: recordID,
                        dateString: record["date"] as? String ?? "",
                        deviceID: record["deviceID"] as? String ?? ""
                    ))
                case .failure(let error):
                    pageError = pageError ?? error
                }
                lock.unlock()
            }
            operation.queryResultBlock = { result in
                switch result {
                case .success(let nextCursor):
                    lock.lock()
                    let resultRecords = pageRecords
                    let resultError = pageError
                    lock.unlock()
                    if let resultError {
                        continuation.resume(throwing: resultError)
                    } else {
                        continuation.resume(returning: (resultRecords, nextCursor))
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
            cloudDatabase.add(operation)
        }
    }

    /// Uploads backup copies only. Cloud records are never downloaded into the
    /// local RawLocations directory; local files are the sole source of truth.
    func backupToiCloud(
        recentDays: Int? = nil,
        from startDate: Date? = nil,
        through endDate: Date? = nil
    ) async throws -> Int {
        let directoryURL = baseDirectory
        let localFiles = try await Task.detached(priority: .utility) {
            try FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
        }.value
        var totalCount = 0

        var recordsToSave: [CKRecord] = []
        let cutoffDateString: String? = recentDays.map { days in
            let cutoff = Calendar.current.date(byAdding: .day, value: -(max(1, days) - 1), to: Date()) ?? Date()
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.string(from: cutoff)
        }
        let selectedDateRange = startDate.flatMap { start in
            endDate.map { end in Self.dateStringRange(from: start, through: end) }
        }

        // 收集本地待备份文件（带上当前设备 ID）
        for localURL in localFiles {
            let fileName = localURL.lastPathComponent
            // 只要文件名长度正好是 14 位 (例如 2026-04-04.csv)，就视为本地待上传文件
            guard fileName.hasSuffix(".csv") && fileName.count == 14 else { continue }

            let dateStr = fileName.replacingOccurrences(of: ".csv", with: "")
            if let cutoffDateString, dateStr < cutoffDateString { continue }
            if let selectedDateRange, !selectedDateRange.contains(dateStr) { continue }
            let recordID = CKRecord.ID(recordName: "\(dateStr)-\(deviceID)")
            let record = CKRecord(recordType: "RawTrajectory", recordID: recordID)
            record["date"] = dateStr
            record["deviceID"] = deviceID
            record["deviceName"] = currentDeviceName
            record["file"] = CKAsset(fileURL: localURL)
            recordsToSave.append(record)
        }
        
        // 批量分段上传 (每 5 个一组，防止 Assets 过大导致请求超时)
        let batchSize = 5
        var uploadIndex = 0
        while uploadIndex < recordsToSave.count {
            let chunk = Array(recordsToSave[uploadIndex..<min(uploadIndex + batchSize, recordsToSave.count)])
            let modifyOp = CKModifyRecordsOperation(recordsToSave: chunk, recordIDsToDelete: nil)
            modifyOp.savePolicy = .allKeys
            
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                modifyOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success: continuation.resume()
                    case .failure(let error): continuation.resume(throwing: error)
                    }
                }
                cloudDatabase.add(modifyOp)
            }
            totalCount += chunk.count
            uploadIndex += batchSize
        }

        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "raw_locations_last_backup")
        return totalCount
    }

    nonisolated private static func dateStringRange(
        from startDate: Date,
        through endDate: Date
    ) -> ClosedRange<String> {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let start = formatter.string(from: min(startDate, endDate))
        let end = formatter.string(from: max(startDate, endDate))
        return start...end
    }

    var lastBackupDate: Date? {
        let backupTimestamp = UserDefaults.standard.double(forKey: "raw_locations_last_backup")
        let legacyTimestamp = UserDefaults.standard.double(forKey: "raw_locations_last_sync")
        let ts = max(backupTimestamp, legacyTimestamp)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    // MARK: - 漂移点标记系统
    
    /// 加载带漂移标记的原始轨迹点（用于 RawPointsListView 显示）
    func loadAllDevicesLocationsWithDriftFlags(for date: Date) -> [RawPointEntry] {
        // 加载未过滤的原始点
        let rawPoints = loadAllDevicesLocations(for: date, filtered: false)
        return RawLocationStore.markDriftPoints(rawPoints)
    }
    
    /// 核心算法：标记轨迹中的漂移点（不删除，只打标记）
    /// 检测模式：
    /// 1. 三点回弹检测：A≈C 但 B 远离（用户描述的典型场景）
    /// 2. 物理速度不可能检测
    /// 3. 精度异常 + 大跳变检测
    /// 4. 现有 filterRidiculousSpikes 中的多点跳变集群检测
    static func markDriftPoints(_ points: [CLLocation]) -> [RawPointEntry] {
        guard points.count >= 2 else {
            return points.enumerated().map { RawPointEntry(location: $0.element, isDriftPoint: false, originalIndex: $0.offset) }
        }
        
        var driftFlags = [Bool](repeating: false, count: points.count)

        // A weak, nearly stationary cluster followed by a precise position
        // confirmed by the next fix can be the wrong side of an impossible jump.
        // Mark the entire cluster, rather than discarding the accurate return.
        if points.count >= 6 {
            for exitIndex in 4..<(points.count - 1) {
                let exit = points[exitIndex]
                let confirmation = points[exitIndex + 1]
                let lastWeak = points[exitIndex - 1]
                let exitTime = exit.timestamp.timeIntervalSince(lastWeak.timestamp)
                guard exit.horizontalAccuracy > 0 && exit.horizontalAccuracy <= 100,
                      confirmation.horizontalAccuracy > 0 && confirmation.horizontalAccuracy <= 150,
                      confirmation.timestamp.timeIntervalSince(exit.timestamp) <= 120,
                      exit.distance(from: confirmation) <= 150,
                      exitTime > 0,
                      lastWeak.distance(from: exit) >= 2_000,
                      lastWeak.distance(from: exit) / exitTime > AppConfig.shared.transportMaxReasonableSpeed else { continue }

                let earliest = max(0, exitIndex - 15)
                for startIndex in earliest..<(exitIndex - 2) {
                    let cluster = points[startIndex..<exitIndex]
                    guard lastWeak.timestamp.timeIntervalSince(points[startIndex].timestamp) <= 5 * 60 else { continue }
                    let weakCount = cluster.filter { $0.horizontalAccuracy >= 150 }.count
                    guard weakCount * 5 >= cluster.count * 4,
                          cluster.allSatisfy({ $0.distance(from: lastWeak) <= 100 }) else { continue }
                    for index in startIndex..<exitIndex { driftFlags[index] = true }
                    break
                }
            }
        }
        
        // --- Pass 1: 三点回弹检测（核心新算法）---
        // 对于每个点 B(index=i), 检查 A(i-1) 和 C(i+1)
        // 如果 A≈C (距离较近) 但 B 远离 A 和 C，则 B 是漂移点
        for i in 1..<(points.count - 1) {
            let a = points[i - 1]
            let b = points[i]
            let c = points[i + 1]
            
            let timeAC = abs(c.timestamp.timeIntervalSince(a.timestamp))
            
            // 只在时间窗口较短时触发（30秒内，覆盖用户描述的5秒场景和更多情况）
            guard timeAC < 30 else { continue }
            
            let distAC = a.distance(from: c)
            let distAB = a.distance(from: b)
            let distBC = b.distance(from: c)
            
            // A 和 C 距离很近（< 100m），但 B 跳到了很远（> 80m）
            if distAC < 100 && distAB > 80 && distBC > 80 {
                driftFlags[i] = true
                continue
            }
            
            // 更宽松的变体：A 和 C 距离适中（< 200m），但 B 跳得很远（> 200m）
            if distAC < 200 && distAB > 200 && distBC > 200 {
                driftFlags[i] = true
                continue
            }
            
            // 补充：B 的精度很差且跳变明显
            if b.horizontalAccuracy > 65 && distAC < 150 && distAB > 100 {
                driftFlags[i] = true
                continue
            }
        }
        
        // --- Pass 2: 连续多点回弹检测（如 A,B1,B2,C 中 B1,B2 都是漂移）---
        // 滑动窗口，检查非漂移的邻居
        for i in 1..<(points.count - 1) {
            if driftFlags[i] { continue } // 已经标记的跳过
            
            // 向前找最近的非漂移点
            var prevIdx = i - 1
            while prevIdx >= 0 && driftFlags[prevIdx] { prevIdx -= 1 }
            guard prevIdx >= 0 else { continue }
            
            // 向后找最近的非漂移点
            var nextIdx = i + 1
            while nextIdx < points.count && driftFlags[nextIdx] { nextIdx += 1 }
            guard nextIdx < points.count else { continue }
            
            let prev = points[prevIdx]
            let current = points[i]
            let next = points[nextIdx]
            
            let timePN = abs(next.timestamp.timeIntervalSince(prev.timestamp))
            guard timePN < 60 else { continue }
            
            let distPN = prev.distance(from: next)
            let distPC = prev.distance(from: current)
            let distCN = current.distance(from: next)
            
            // 前后非漂移点很近，但当前点远离
            if distPN < 100 && distPC > 150 && distCN > 150 {
                driftFlags[i] = true
            }
        }
        
        // --- Pass 3: 物理速度不可能 + 精度极差的孤立跳变 ---
        for i in 0..<points.count {
            if driftFlags[i] { continue }
            let current = points[i]
            
            // 3a: 物理不可能的瞬时速度（对比前后邻居）
            if i > 0 && !driftFlags[i - 1] {
                let prev = points[i - 1]
                let dist = current.distance(from: prev)
                let time = max(current.timestamp.timeIntervalSince(prev.timestamp), 0.1)
                let speed = dist / time
                
                if speed > AppConfig.shared.physicalMaxSpeedThreshold {
                    // 检查后面的点是否回弹到 prev 附近
                    if i + 1 < points.count {
                        let next = points[i + 1]
                        let distPrevNext = prev.distance(from: next)
                        if distPrevNext < dist * 0.5 {
                            driftFlags[i] = true
                            continue
                        }
                    }
                    // An isolated inaccurate fix with no reported high speed
                    // remains suspect even when there is no visible return.
                    if current.horizontalAccuracy > 80 && current.speed < 20 {
                        driftFlags[i] = true
                        continue
                    }
                }

                if dist > 1_500 && current.horizontalAccuracy > 400 && current.speed < 20 {
                    driftFlags[i] = true
                    continue
                }
            }
            
            // 3b: 极差精度 + 大位移
            if current.horizontalAccuracy > 1500 {
                var nearbyGood = false
                let checkRange = max(0, i - 3)...min(points.count - 1, i + 3)
                for j in checkRange where j != i && !driftFlags[j] {
                    if current.distance(from: points[j]) < 500 {
                        nearbyGood = true
                        break
                    }
                }
                if !nearbyGood {
                    driftFlags[i] = true
                }
            }
        }
        
        // --- Pass 4: 多点跳变集群回弹检测 ---
        var cleanedIndex = 0
        for i in 1..<points.count {
            if driftFlags[i] { continue }

            let prev = points[cleanedIndex]
            let current = points[i]
            let dist = current.distance(from: prev)
            let time = max(current.timestamp.timeIntervalSince(prev.timestamp), 0.1)
            // Judge the entry by speed beyond the reported position uncertainty,
            // not an 800 m distance floor. A shorter jump can be just as abrupt.
            let uncertainty = max(0, max(prev.horizontalAccuracy, current.horizontalAccuracy))
            let entrySpeed = max(0, dist - uncertainty) / time
            if entrySpeed > max(20, current.speed) {
                // Search by elapsed time, not sample count: dense fixes must not
                // hide the return, and a long real round trip is not a rebound.
                for j in (i + 1)..<points.count {
                    let next = points[j]
                    if next.timestamp.timeIntervalSince(prev.timestamp) > 5 * 60 { break }
                    if driftFlags[j] { continue }
                    if next.distance(from: prev) < 100 {
                        for k in i..<j { driftFlags[k] = true }
                        break
                    }
                }
            }

            // Preserve the existing isolated, extremely inaccurate jump filter.
            if !driftFlags[i] && current.horizontalAccuracy > 1500 && dist > 2000 {
                driftFlags[i] = true
            }
            if !driftFlags[i] { cleanedIndex = i }
        }

        return points.enumerated().map { index, location in
            RawPointEntry(location: location, isDriftPoint: driftFlags[index], originalIndex: index)
        }
    }
}

// MARK: - 候选足迹结构体（停留点识别输出）
struct CandidateFootprint {
    let startTime: Date
    let endTime: Date
    let centerCoordinate: CLLocationCoordinate2D
    let duration: TimeInterval
    let rawLocations: [CLLocation]
}

// MARK: - 足迹处理器（去噪 + 停留点识别 + 合并判断）
final class FootprintProcessor {
    static let shared = FootprintProcessor()
    
    private var minTimeInterval: TimeInterval { AppConfig.shared.footprintMinSampleInterval }       // 时间间隔过滤
    private var driftDistanceThreshold: CLLocationDistance { AppConfig.shared.stayDistanceThreshold }
    private var driftSpeedThreshold: CLLocationSpeed { AppConfig.shared.driftSpeedThreshold } // m/s，异常飘移速度
    
    // 1.3 停留点识别参数
    private var stayRadiusThreshold: Double { AppConfig.shared.stayDistanceThreshold }
    private var stayDurationThreshold: TimeInterval { AppConfig.shared.stayDurationThreshold }
    
    // 1.4 合并参数
    private var mergeTimeThreshold: TimeInterval { AppConfig.shared.stayMergeGapThreshold }
    private var mergeDistanceThreshold: CLLocationDistance { AppConfig.shared.mergeDistanceThreshold }
    
    /// 处理新定位点，满足停留条件则返回 CandidateFootprint
    func processNewLocation(_ location: CLLocation, queue: inout [CLLocation], isHistorical: Bool = false) -> CandidateFootprint? {
        // 过滤精度过差的点（进一步放宽到 300 米，确保极端环境下也不丢点）
        guard location.horizontalAccuracy > 0 && location.horizontalAccuracy < AppConfig.shared.maxGPSAccuracyFilter else { return nil }
              
        // 1.2 时间鲜度过滤：如果是实时点，丢弃 1 分钟前的缓存数据或过时数据
        if !isHistorical {
            guard abs(location.timestamp.timeIntervalSinceNow) < 60 else { return nil }
        }
        
        if let lastLoc = queue.last {
            // 时间间隔过滤
            let timeInterval = location.timestamp.timeIntervalSince(lastLoc.timestamp)
            guard timeInterval >= minTimeInterval else { return nil }
            
            // --- 强化漂移过滤 (针对地铁/城市峡谷) ---
            let distance = location.distance(from: lastLoc)
            let calculatedSpeed = distance / timeInterval // m/s
            // Core Location 明确报告的高速是高铁等真实移动的强证据。高铁运行时
            // 水平精度常短暂变差，不能让仅依赖计算速度/精度的漂移规则抹掉整段行程。
            let hasReportedHighSpeed = location.speed >= AppConfig.shared.reportedHighSpeedThreshold

            // A: 物理不可能性判断：时速超过阈值 (约 220km/h) 且精度不佳，判定为漂移数据
            if calculatedSpeed > AppConfig.shared.driftSpeedMaxPossible
                && location.horizontalAccuracy > AppConfig.shared.driftAccuracyThreshold
                && !hasReportedHighSpeed {
                return nil
            }

            // B: 精度断崖式下降判断：如果位移很大 且当前精度比上一点差很多 (>3倍且绝对值>150m)，判定为漂移
            if distance > AppConfig.shared.driftDistanceGap
                && location.horizontalAccuracy > lastLoc.horizontalAccuracy * AppConfig.shared.driftAccuracyDegradationRatio
                && location.horizontalAccuracy > AppConfig.shared.driftAccuracyAbsoluteFloor
                && !hasReportedHighSpeed {
                return nil
            }
            
            // C: 基础漂移判断
            if distance > driftDistanceThreshold
                && location.speed > driftSpeedThreshold
                && !hasReportedHighSpeed {
                return nil
            }
        }
        
        // 1. 先将点压入队列，保证轨迹不间断
        queue.append(location)
        
        // 2. 深度防御：我们克隆一份快照来分析，绝对不让分析逻辑改变原队列
        let analysisQueue = Array(queue)
        
        if analysisQueue.count > 1 {
            let center = calculateCenter(Array(analysisQueue.dropLast()))
            let centerLoc = CLLocation(latitude: center.latitude, longitude: center.longitude)
            let distToCenter = location.distance(from: centerLoc)
            
            // 核心改变：只有当“离开”了当前的停留中心，才结算并返回之前的足迹。
            // 只要还在停留半径内，就不返回 Candidate，保持“正在进行中”的状态，由 UI 状态卡片负责呈现。
            if distToCenter > stayRadiusThreshold {
                if let candidate = detectStayPoint(in: Array(analysisQueue.dropLast())) {
                    return candidate
                }
            }
        }
        
        return nil
    }
    
    private func detectStayPoint(in locations: [CLLocation]) -> CandidateFootprint? {
        guard locations.count >= 2 else { return nil }
        
        let startTime = locations.first!.timestamp
        let endTime = locations.last!.timestamp
        let duration = endTime.timeIntervalSince(startTime)
        
        guard duration >= stayDurationThreshold else { return nil }
        
        let center = calculateCenter(locations)
        let centerLoc = CLLocation(latitude: center.latitude, longitude: center.longitude)
        
        // 核心优化：进一步收紧离群点容忍度（从 3% 降低到 1%），防止长达 500m 以上的慢速位移被吞入长停留中
        let distances = locations.map { $0.distance(from: centerLoc) }.sorted()
        let percentileindex = Int(Double(distances.count) * 0.85)
        if distances[percentileindex] > stayRadiusThreshold {
            return nil
        }
        
        return CandidateFootprint(
            startTime: startTime,
            endTime: endTime,
            centerCoordinate: center,
            duration: duration,
            rawLocations: locations
        )
    }
    
    func calculateCenter(_ locations: [CLLocation]) -> CLLocationCoordinate2D {
        let avgLat = locations.map { $0.coordinate.latitude }.reduce(0, +) / Double(locations.count)
        let avgLon = locations.map { $0.coordinate.longitude }.reduce(0, +) / Double(locations.count)
        return CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon)
    }
    
    /// 判断新候选足迹是否应与最近已有足迹合并
    func shouldMerge(lastFootprint: Footprint, newCandidate: CandidateFootprint) -> Bool {
        let timeInterval = newCandidate.startTime.timeIntervalSince(lastFootprint.endTime)
        
        // 改进：允许时间上的重叠（timeInterval < 0），这通常意味着它是前一个记录的延续或重复
        // 允许的最大空隙依然由 mergeTimeThreshold 决定
        guard timeInterval < mergeTimeThreshold else { return false }
        
        // 检查地点是否一致
        let lastLoc = CLLocation(latitude: lastFootprint.latitude, longitude: lastFootprint.longitude)
        let newLoc = CLLocation(latitude: newCandidate.centerCoordinate.latitude,
                                longitude: newCandidate.centerCoordinate.longitude)
        let distance = lastLoc.distance(from: newLoc)
        
        return distance < mergeDistanceThreshold
    }

    func finalizeCurrentStay(queue: inout [CLLocation]) -> CandidateFootprint? {
        return detectStayPoint(in: queue)
    }

    /// A confirmed low-power stay may receive no departure fix for many
    /// minutes. Persist the observed stay before the location stream goes
    /// quiet; never count the unobserved interval as stationary evidence.
    func confirmedStationaryCandidate(in points: [CLLocation], near anchor: CLLocation) -> CandidateFootprint? {
        let clustered = points.filter {
            $0.horizontalAccuracy > 0 && $0.horizontalAccuracy < AppConfig.shared.maxGPSAccuracyFilter
                && $0.distance(from: anchor) < AppConfig.shared.stayDistanceThreshold
        }.sorted { $0.timestamp < $1.timestamp }
        return detectStayPoint(in: clustered)
    }
}

#if !WIDGET_EXTENSION
// MARK: - LocationManager
@MainActor
@Observable
class LocationManager: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = LocationManager()
    
    private let locationManager = CLLocationManager()
    
    var isAuthorized: Bool = false
    var isAlwaysAuthorized: Bool = false
    var authStatus: CLAuthorizationStatus = .notDetermined
    
    // Deep Linking State
    var deepLinkFootprintID: UUID?
    var deepLinkDate: Date?
    
    var isTracking: Bool = false
    var lastUpdateTime: Date?
    @ObservationIgnored var dashboardRecordingStart: Date?
    let acceptedLocationUpdates = CurrentValueSubject<(raw: CLLocation, mapped: CLLocation)?, Never>(nil)
    var lastLocation: CLLocation? {
        didSet { refreshMatchedPlace() }
    }
    var accuracy: CLLocationAccuracy?
    var currentAddress: String = "正在解析位置..."
    private var pathMonitor: NWPathMonitor?
    private var lastInterfaceType: NWInterface.InterfaceType?
    private var stationaryRegionUpdateTask: Task<Void, Never>?
    
    /// UI 层“是否在移动”的稳定判断（带滞回），用于“今日正在记录”卡片标题等。
    /// 目标：避免走路时因为 speed 抖动/传感器短暂 stationay 而快速切回“正在停留”。
    var uiIsMoving: Bool = false
    /// 首页“正在移动”和实时活动交通态共用的唯一状态。
    var isCurrentlyMoving: Bool {
        // Motion evidence wakes GPS; only a confirmed departure closes the
        // stay anchor and changes the state presented by every surface.
        isTracking && uiIsMoving && potentialStopStartLocation == nil
    }
    /// All current-state surfaces use the phone's live anchor, without deriving
    /// another start time from historical records during presentation.
    var currentStatusStartedAt: Date? {
        guard isTracking else { return nil }
        return potentialStopStartLocation?.timestamp ?? uiMovingStartedAt ?? lastLocation?.timestamp ?? Date()
    }

    func currentStayFootprint(in context: ModelContext, now: Date = Date()) -> Footprint? {
        guard isTracking, !isCurrentlyMoving, let anchor = potentialStopStartLocation else { return nil }
        return WatchSyncManager.currentStayFootprint(
            in: context, anchor: anchor, placeID: matchedPlace?.placeID,
            now: now, distanceThreshold: AppConfig.shared.stayDistanceThreshold
        )
    }

    /// A user can label a stay before automatic detection has saved it. Feed that
    /// explicit choice through the existing footprint writer and activity editor.
    func updateCurrentStayActivity(to activityID: String?, expectedStart: Date, in context: ModelContext) {
        guard isTracking, !isCurrentlyMoving,
              let anchor = potentialStopStartLocation,
              anchor.timestamp.timeIntervalSince1970 == expectedStart.timeIntervalSince1970 else { return }
        let now = Date()
        if currentStayFootprint(in: context, now: now) == nil {
            let start = max(anchor.timestamp, Calendar.current.startOfDay(for: now))
            guard now > start else { return }
            handleNewCandidateFootprint(CandidateFootprint(
                startTime: start, endTime: now, centerCoordinate: anchor.coordinate,
                duration: now.timeIntervalSince(start), rawLocations: [anchor]
            ), isHistorical: true, context: context)
        }
        guard let footprint = currentStayFootprint(in: context, now: now) else { return }
        footprint.updateActivityType(to: activityID, in: context)
        try? context.save()
        checkLiveActivity(forceContentUpdate: true)
        WatchSyncManager.shared.syncSnapshot()
        NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
    }

    private var lastMovingEvidenceTime: Date = .distantPast
    private(set) var uiMovingStartedAt: Date?
    private var uiMovementSettleTask: Task<Void, Never>?
    /// The first plausible fix outside a long-running stay. Core Motion wakes
    /// GPS immediately, but a second outward-moving fix is required before the
    /// stay is closed so indoor walking plus one shifted fix cannot become a trip.
    private var pendingDepartureLocation: CLLocation?

    var trackingPoints: [CLLocation] = [] // 用于足迹识别的内存滑动窗口
    private var allTodayCoordinatesUpdateTask: Task<Void, Never>?
    private var lastAllTodayCoordinatesUpdateAt: Date = .distantPast
    var allTodayPoints: [CLLocation] = [] { // 本日流水缓存，从 RawLocationStore 加载
        didSet {
            let points = allTodayPoints
            allTodayCoordinatesUpdateTask?.cancel()
            let now = Date()
            let delay: UInt64 = now.timeIntervalSince(lastAllTodayCoordinatesUpdateAt) < 10
                ? 2_000_000_000
                : 200_000_000

            allTodayCoordinatesUpdateTask = Task { [weak self, points] in
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                }
                guard !Task.isCancelled else { return }
                let simplified = await Task.detached(priority: .utility) {
                    LocationManager.simplifyCoordinates(points.map { $0.coordinate }, tolerance: 0.00005)
                }.value
                await MainActor.run {
                    guard !Task.isCancelled, self?.allTodayPoints.count == points.count else { return }
                    self?.allTodayCoordinates = simplified
                    self?.lastAllTodayCoordinatesUpdateAt = Date()
                }
            }
        }
    }
    var allTodayCoordinates: [CLLocationCoordinate2D] = []
    var todayTotalPointsCount: Int = 0    // 全天流水点数，基于本地文件统计
    var ongoingTitle: String?
    private var lastAIAnalysisTime: Date?
    private var lastPastMemoriesCheckDate: String? // yyyy-MM-dd
    private var isAnalyzingOngoing = false
    /// 标记上一个分类足迹的截止时间，避免重复识别 (同时满足 3 天全量数据保留)
    private var lastProcessedTimestamp: Date?
    
    /// 缓存有原始轨迹文件的日期，避免频繁遍历文件系统
    var availableRawDates: Set<Date> = []
    
    /// 用于通知 UI 本地原始轨迹数据已更新
    var lastRawDataUpdateTrigger: Date = Date()
    
    private var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: "raw_location_device_id") {
            return id
        }
        let id = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: "raw_location_device_id")
        return id
    }
    
    // 同步状态属性
    var isSyncingInitialData: Bool = false
    var showSyncInquiry: Bool = false
    var syncStatusMessage: String = ""
    var syncProgress: Double = 0.0
    var isResettingData: Bool = false
    var resetDataError: String?
    var resetDataConfirmationDate: Date?
    var rebuildProgress: Double = 0
    var isRebuildingAll: Bool = false
    private var rebuildTask: Task<Void, Never>? = nil
    private var liveFootprintMergeTask: Task<Void, Never>? = nil
    private var timelineSiftTask: Task<Void, Never>?
    
    // 从 View 同步过来的参数
    var allPlaces: [Place] = [] {
        didSet {
            stopAnchorPlaceMatch = nil
            refreshMatchedPlace()
        }
    }
    @ObservationIgnored private var stopAnchorPlaceMatch: (anchor: CLLocation, place: Place?)?
    var modelContext: ModelContext? {
        didSet {
            // The app root and timeline both bind the same container context.
            // Reassigning that identical object must not restart disk loading,
            // timeline reconstruction, memories checks, and Live Activity work.
            if let oldValue, let modelContext, oldValue === modelContext {
                return
            }

            if modelContext != nil {
                Task {
                    await loadPointsFromStore() // 获得数据库后，后台加载点并同步最后处理时间
                    // App 被重新启动时，原始轨迹已经在磁盘中，但以前刻意不
                    // 回补时间线，导致离开后的足迹/交通永远只能靠手动重生成。
                    // syncDay 只填未覆盖缺口，并有交通去重保护，因此可以安全
                    // 地补齐当天尚未结算的停留和行程。
                    // 把这次启动恢复计入定位触发的 15 分钟窗口，避免紧接着
                    // 到达的第一个 GPS 点立即再跑一次完整的两轮当日同步。
                    lastLocationChangeSift = Date()
                    await triggerTimelineSift()
                }
                // "往年今日" was previously evaluated only after a new location
                // callback.  Open the app after 10 AM even when stationary so
                // today's memory is still considered once the data store is ready.
                checkDailyPastMemories()
                checkLiveActivity()
            }
        }
    }
    
    func checkLiveActivity(forceContentUpdate: Bool = false) {
        // Recovery notifications do not require SwiftData to have opened.
        guard let location = lastLocation ?? potentialStopStartLocation else {
            print("[CurrentLiveActivity] waiting for restored or fresh location")
            return
        }
#if canImport(ActivityKit)
        if #available(iOS 16.1, *) {
            CurrentLiveActivityManager.shared.updateLiveActivity(
                location: location,
                modelContext: modelContext,
                forceContentUpdate: forceContentUpdate
            )
        }
#endif
    }
    
    // 正在记录的临时停留状态
    var potentialStopStartLocation: CLLocation? {
        didSet { refreshMatchedPlace() }
    }
    private var ongoingPlaceOverrideID: UUID? {
        didSet { refreshMatchedPlace() }
    }
    private var ongoingPlaceOverrideAddress: String?
    
    /// 快速检测云端是否有数据 (通过 KVS)
    func hasExistingCloudData() -> Bool {
        let kvs = NSUbiquitousKeyValueStore.default
        return kvs.bool(forKey: "hasSeededDefaultData")
    }
    
    /// 根据当前速度/精度，提供给 UI 呈现不同频率的“呼吸”动画时长
    var pulseDuration: Double {
        if !isTracking { return 4.0 }
        
        let speed = lastLocation?.speed ?? 0
        if speed > 10.0 { // 高速：0.8s
            return 0.8
        } else if speed > 0.5 { // 移动：1.5s
            return 1.5
        } else { // 停留：3.0s (低功耗)
            return 3.0
        }
    }
    
    // 服务引用
    private let footprintProcessor = FootprintProcessor.shared
    private let geocoder = CLGeocoder()
    private var lastGeocodedLocation: CLLocation?
    /// 原始轨迹是后续重建足迹的源数据；定位回调可能在静止时按秒到达，
    /// 因此不论系统回调频率如何，最多每五秒持久化一个原始点。
    private var locationUpdateRevision = 0
    private var storeLoadRevision = 0
    private var currentStayRefreshTask: Task<Void, Never>?
    private var lastCurrentStayRefresh = Date.distantPast
    private var lastRawLocationSaveTimestamp: Date = .distantPast
    private var lastSavedRawLocation: CLLocation?
    private var rawLocationMinimumSaveInterval: TimeInterval { AppConfig.shared.footprintMinSampleInterval }
    
    // 标签继承距离阈值
    private var tagInheritanceDistance: CLLocationDistance { AppConfig.shared.tagInheritanceDistance }
    
    // 习惯匹配参数 (从 Config 加载)
    private var habitTimeWindow: Int { AppConfig.shared.habitTimeWindow }
    private var habitFrequencyThreshold: Int { AppConfig.shared.habitFrequencyThreshold }
    
    private var refreshTimer: AnyCancellable?
    private var locationWatchdogTimer: AnyCancellable?
    private var liveActivityRefreshTimer: AnyCancellable?
    private var lastScheduledLiveActivityRefresh = Date.distantPast
    private var stationaryProbeTask: Task<Void, Never>?
    private var backgroundSampleWaiter: CheckedContinuation<Bool, Never>?
    private var backgroundSampleStartedAt: Date?
    private var lastStationaryProbeTime: Date = .distantPast
    private var lastStartTrackingAt: Date = .distantPast
    private var isRequestingAlwaysAuthorization = false
    
    override init() {
        super.init()
        self.locationManager.delegate = self
        // CLLocationManager 的授权状态在进程重启后需要重新读取。必须先更新它，
        // 再恢复后台定位配置；否则这里永远看到默认的 false，后台回调会在一次
        // 冷启动后悄悄断掉。
        refreshAuthorizationStatus()
        self.locationManager.desiredAccuracy = kCLLocationAccuracyBest // 初次启动使用最高精度，确保冷启动位置快速锁定
        self.locationManager.distanceFilter = 5.0 // 初始高频记录 (5米)
        self.locationManager.allowsBackgroundLocationUpdates = isAlwaysAuthorized
        self.locationManager.pausesLocationUpdatesAutomatically = false // 核心修复：禁止自动暂停，防止丢点
        self.locationManager.showsBackgroundLocationIndicator = false // 保持静默记录，不显示蓝色状态栏（响应用户反馈）
        self.locationManager.activityType = .fitness // 默认为健身/步行模式
        
        loadPotentialStop()
        
        setupTimers()
        setupSubscribers()
        setupNetworkMonitoring()
        
        // Start visit monitoring only if already authorized to avoid premature prompts
        if isAuthorized {
            locationManager.startMonitoringVisits()
        }
        
        // Move heavy disk I/O to background to avoid blocking app launch
        Task(priority: .userInitiated) { [weak self] in
            self?.loadTodayTotalPoints()
            await self?.loadPointsFromStore() 
            self?.refreshAvailableRawDates()
        }
        
        // 不再根据 RemoteDataChanged 自动触发同步。
        // 同步策略改为：定时 + 手动下拉。
        
        // Listen for "Live Status" changes to sync ongoing stay duration across devices
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncOngoingStayFromCloud()
            }
        }
        
        // 核心监测：监听运动状态变化，一旦“动起来”，立即强制提升定位频率，不等 GPS 响应
        HealthManager.shared.$isMoving
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] isMoving in
                // Continuous tracking is already running. Repeated activity
                // callbacks must not erase the stationary observation window.
                if isMoving, self?.isUsingAutomaticStationaryLowPower == true {
                    self?.forceHighAccuracyBoost()
                }
                self?.updateUIMovementState(isMovingEvidence: isMoving, source: "motion:isMoving")
                if !isMoving {
                    TripScanManager.shared.refreshActiveTripProgress()
                }
            }
            .store(in: &cancellables)

        // `isMoving` is a debounced boolean and may already be true because of
        // a prior pedometer pulse.  The transition that matters for recording
        // is the Core Motion classification itself: when it reports a real
        // trip, leave the stationary watch immediately instead of waiting for
        // the next low-power GPS callback.
        HealthManager.shared.$currentMotionType
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] motion in
                guard motion == .walking || motion == .running
                    || motion == .cycling || motion == .automotive,
                      self?.isUsingAutomaticStationaryLowPower == true else { return }
                self?.forceHighAccuracyBoost()
            }
            .store(in: &cancellables)

        // 核心修复：在 init() 里就启动运动传感器 + 健康授权
        // 这样即使 App 从后台被系统唤醒（不走 startTracking），运动状态变化也能触发 boost
        if UserDefaults.standard.bool(forKey: "hasRequestedHealthAuth") {
            HealthManager.shared.startActivityTracking()
        }
    }

    /// Motion wakes location tracking but must neither start movement nor
    /// extend its hold timer. Only the confirmed-departure path starts it;
    /// subsequent location evidence can sustain it.
    private func scheduleMovementSettleCheck(after delay: TimeInterval) {
        uiMovementSettleTask?.cancel()
        uiMovementSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((delay + 0.1) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.updateUIMovementState(isMovingEvidence: false, source: "location:settled")
        }
    }

    private func updateUIMovementState(
        isMovingEvidence: Bool,
        source: String,
        hasLocationEvidence: Bool = false,
        allowsStartingMovement: Bool = false
    ) {
        guard !isMovingEvidence || hasLocationEvidence else { return }
        let now = Date()
        if isMovingEvidence && (uiIsMoving || allowsStartingMovement) {
            uiMovementSettleTask?.cancel()
            uiMovementSettleTask = nil
            lastMovingEvidenceTime = now
            if !uiIsMoving {
                uiIsMoving = true
                uiMovingStartedAt = now
                print("[LocationManager] UI moving=true (\(source))")
                // Entered only with location evidence; sensor callbacks alone
                // must not publish a new moving state during launch/resume.
                checkLiveActivity(forceContentUpdate: true)
            }
            // Recheck even if Motion emits no subsequent stationary callback.
            scheduleMovementSettleCheck(after: AppConfig.shared.uiMovingHoldDuration)
            return
        }

        // 无移动证据：必须连续一段时间都没有证据，才允许切回“停留”，避免抖动
        let holdSeconds = AppConfig.shared.uiMovingHoldDuration
        guard uiIsMoving else {
            uiMovementSettleTask?.cancel()
            uiMovementSettleTask = nil
            return
        }

        let elapsed = now.timeIntervalSince(lastMovingEvidenceTime)
        if elapsed <= holdSeconds {
            // Core Motion commonly publishes `false` only once. Re-evaluate at
            // the configured hysteresis boundary instead of requiring another
            // sensor/location callback to happen at exactly the right time.
            let remaining = max(0, holdSeconds - elapsed)
            scheduleMovementSettleCheck(after: remaining)
            return
        }

        uiMovementSettleTask?.cancel()
        uiMovementSettleTask = nil
        if uiIsMoving {
            // Once GPS has confirmed a departure, a later signal gap is not
            // evidence of arrival. Smooth train/aircraft motion may also be
            // classified as stationary, so preserve the confirmed moving state
            // until a fresh location can establish a new stay.
            if potentialStopStartLocation == nil,
               let lastLocation,
               abs(now.timeIntervalSince(lastLocation.timestamp))
                >= AppConfig.shared.currentLocationFreshnessThreshold {
                // The hysteresis expired without a fresh fix. Keep the existing
                // protection against false arrival on smooth transport, but
                // resume the user's configured location session so the next
                // coordinate can complete this same transition.
                if isTracking {
                    applyLocationAccuracyMode()
                    locationManager.startUpdatingLocation()
                }
                return
            }
            uiIsMoving = false
            uiMovingStartedAt = nil
            print("[LocationManager] UI moving=false (\(source))")
            // The app now presents a stay, so establish that same current state
            // before asking the Live Activity to resolve it. Previously the
            // resolver saw no stay anchor and deliberately kept the old
            // transport activity alive until another GPS callback arrived.
            if potentialStopStartLocation == nil, let lastLocation {
                potentialStopStartLocation = lastLocation
                clearOngoingPlaceOverride()
                ongoingTitle = nil
                saveOngoingTitle()
                savePotentialStop()
                reconcileContinuousStayStart()
            }
            checkLiveActivity(forceContentUpdate: true)
            // Clear the Watch transport state at the same transition point as
            // the phone UI, even before the rebuilt timeline is persisted.
            WatchSyncManager.shared.syncSnapshot()
            Task {
                await triggerTimelineSift()
            }
        }
    }

    private var cancellables = Set<AnyCancellable>()
    
    private func setupSubscribers() {
        NotificationCenter.default.publisher(for: NSNotification.Name("FootprintDataChanged"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // Every footprint creation path converges on this notification.
                // Keep the current Live Activity synchronized even when the
                // footprint was produced by a background timeline rebuild.
                self?.reconcileContinuousStayStart()
                self?.refreshCurrentStayState()
                self?.checkLiveActivity(forceContentUpdate: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSNotification.Name("RawLocationDataDeleted"))
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self = self, let date = notification.userInfo?["date"] as? Date else { return }
                
                // 如果删除的是今天的点，清空缓存强制重新加载
                if Calendar.current.isDateInToday(date) {
                    Task {
                        await self.loadPointsFromStore()
                    }
                }
                
                let timestamps = notification.userInfo?["deletedTimestamps"] as? [Double] ?? []
                
                // 触发后台智能重建这天受影响的交通
                self.rebuildAffectedTimeline(for: date, deletedTimestamps: timestamps)
            }
            .store(in: &cancellables)
            
        // Persistent-store notifications also occur around this device's own
        // CloudKit exports, so never attach full-database maintenance here.
        // Wait for a quiet window and refresh the UI once. Imported identity
        // cleanup already runs once at launch and directly after backup import.
        NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)
            .debounce(for: .seconds(5), scheduler: RunLoop.main)
            .sink { _ in
                print("[LocationManager] ☁️ Store changes settled; refreshing timeline once.")
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
            .store(in: &cancellables)
    }
    
    /// 出门保护期截止时间 —— 在此时间之前 isStationary 强制返回 false
    /// 防止节能逻辑在 GPS/传感器还没稳定时把精度降回低频
    private var departureBoostEndTime: Date = .distantPast
    
    /// 防抖：避免看门狗/系统回调频繁重启定位导致耗电抖动
    private var lastRecoveryBoostTime: Date = .distantPast

    /// 自动模式在确认长时间停留后使用低功耗定位。这个状态必须跨越后台
    /// refresh 的“重新确保定位”调用，否则每次后台任务都会把静止中的 GPS
    /// 拉回最高精度，抵消节能策略。
    private var isUsingAutomaticStationaryLowPower = false
    var isHoldingStationaryStay: Bool {
        isUsingAutomaticStationaryLowPower && !uiIsMoving && potentialStopStartLocation != nil
    }
    /// Independent of the UI's moving label and the timeline's provisional stay.
    /// Indoor GPS jitter must not erase the evidence needed to stop standard GPS.
    private var stationaryLocationWindow: [CLLocation] = []
    private var stationaryLowPowerAnchor: CLLocation?

    /// 强制激活高精度模式（通常由计步器、运动传感器或网络变化触发，早于 GPS 位移）
    private func forceHighAccuracyBoost() {
        let isTrackingEnabled = UserDefaults.standard.object(forKey: "isTrackingEnabled") as? Bool ?? true
        guard isTracking, isTrackingEnabled, isAuthorized else { return }
        // 省电模式下，运动/围栏/网络回调只能唤醒定位，不能偷偷切回高精度。
        if currentLocationAccuracyMode == .powerSaving {
            applyPowerSavingLocationSettings()
            locationManager.startUpdatingLocation()
            return
        }

        stationaryRegionUpdateTask?.cancel()
        stationaryRegionUpdateTask = nil
        print("🚀 Status change detected! Forcing high accuracy boost...")
        let startsNewBoost = isUsingAutomaticStationaryLowPower || Date() >= departureBoostEndTime
        isUsingAutomaticStationaryLowPower = false
        if backgroundSampleWaiter == nil { finishStationaryDepartureProbe() }
        if startsNewBoost {
            stationaryLocationWindow.removeAll()
            stationaryLowPowerAnchor = nil
            departureBoostEndTime = Date().addingTimeInterval(AppConfig.shared.departureBoostDuration)
        }
        // Repeated network/motion callbacks within one boost must not keep
        // extending its deadline or erase the window used to settle again.
        
        // 在现有会话上提升精度，避免网络/运动事件反复停止连续定位。
        locationManager.allowsBackgroundLocationUpdates = isAlwaysAuthorized
        applyContinuousLocationSettings(to: locationManager)
        // Do not mix requestLocation with continuous updates: starting updates
        // cancels that single request (CLLocationManager.h). This keeps the
        // standard service active without deliberately interrupting it.
        locationManager.startUpdatingLocation()
    }

    private var currentLocationAccuracyMode: LocationAccuracyMode {
        let rawValue = UserDefaults.standard.string(forKey: LocationAccuracyMode.userDefaultsKey)
            ?? LocationAccuracyMode.automatic.rawValue
        return LocationAccuracyMode(rawValue: rawValue) ?? .automatic
    }

    private func applyPowerSavingLocationSettings() {
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        // 停留时可以降低定位精度，但不能用 50m 过滤来等待“离开”的首个点。
        // 一旦红灯、路口减速等短暂低速被误判为停留，50m 会让恢复高频的
        // didUpdateLocations 回调来得太晚，进而在原始轨迹中制造数分钟空档。
        // 手动“省电”模式保留 10m 粒度并允许系统暂停；自动模式在确认
        // 长时停留后会覆盖暂停策略，继续用低精度标准定位监测离开。
        locationManager.distanceFilter = 10.0
        locationManager.activityType = .other
        locationManager.pausesLocationUpdatesAutomatically = true
    }

    /// Automatic mode must keep a cheap standard-location session alive while
    /// stationary. Region/Visit/significant-change wakeups are intentionally
    /// coarse and can arrive only after the user has moved hundreds of
    /// metres; they are backups, not a substitute for detecting departure.
    private func applyAutomaticStationaryDepartureWatchSettings() {
        applyPowerSavingLocationSettings()
        // Hundred-metre accuracy lets iOS defer the first departure fix until
        // the user is already several blocks away. Keep this cheaper than
        // moving-mode Best, but precise enough to see the first street.
        locationManager.desiredAccuracy = AppConfig.shared.automaticStationaryWatchAccuracy
        locationManager.distanceFilter = AppConfig.shared.automaticStationaryWatchDistanceFilter
        locationManager.activityType = .fitness
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    static func hasPromptAutomaticDepartureEvidence(_ fix: CLLocation, from anchor: CLLocation) -> Bool {
        fix.horizontalAccuracy > 0
            && fix.horizontalAccuracy <= AppConfig.shared.lowPowerDepartureAccuracy
            && fix.speed >= AppConfig.shared.lowPowerDepartureSpeed
            && fix.distance(from: anchor) > max(
                AppConfig.shared.lowPowerDepartureDistanceFloor,
                fix.horizontalAccuracy * AppConfig.shared.lowPowerDepartureAccuracyRatio
            )
    }

    /// A confirmed long stay uses low-cost standard updates to detect the first
    /// real departure, while Significant-change, Visit, region-exit and Core
    /// Motion remain armed as independent backups.
    private func enterAutomaticStationaryLowPower() {
        guard currentLocationAccuracyMode == .automatic else { return }
        guard !isUsingAutomaticStationaryLowPower else { return }
        isUsingAutomaticStationaryLowPower = true
        lastStationaryProbeTime = Date()
        applyAutomaticStationaryDepartureWatchSettings()
        locationManager.startUpdatingLocation()
        if let anchor = stationaryLowPowerAnchor,
           let candidate = footprintProcessor.confirmedStationaryCandidate(
                in: stationaryLocationWindow, near: anchor
           ) {
            let ongoingStop = potentialStopStartLocation
            let continuousCandidate = ongoingStop.flatMap { stop -> CandidateFootprint? in
                guard stop.distance(from: anchor) < AppConfig.shared.stayDistanceThreshold else { return nil }
                return CandidateFootprint(
                    startTime: min(stop.timestamp, candidate.startTime),
                    endTime: candidate.endTime,
                    centerCoordinate: candidate.centerCoordinate,
                    duration: candidate.endTime.timeIntervalSince(min(stop.timestamp, candidate.startTime)),
                    rawLocations: candidate.rawLocations
                )
            } ?? candidate
            handleNewCandidateFootprint(continuousCandidate)
            // Saving a finished snapshot must not turn an ongoing stay into
            // a new stay starting at its last observed point.
            potentialStopStartLocation = ongoingStop
            savePotentialStop()
        }
        print("[LocationManager] 💤 Confirmed long stay; low-power departure watch active.")
    }

    /// A broad ten-minute cluster can use Motion confirmation. A tighter
    /// five-minute cluster also handles unavailable or falsely moving Motion
    /// classifications without leaving GPS running indefinitely at home.
    private func stationaryAnchor(for location: CLLocation, motion: MotionType, isMovingBySensor: Bool) -> CLLocation? {
        if let last = stationaryLocationWindow.last,
           location.timestamp.timeIntervalSince(last.timestamp) < AppConfig.shared.lowPowerSampleInterval {
            return nil
        }
        stationaryLocationWindow.append(location)
        let duration = max(AppConfig.shared.lowPowerDwellDuration,
                           AppConfig.shared.lowPowerStrictDwellDuration)
        stationaryLocationWindow.removeAll {
            location.timestamp.timeIntervalSince($0.timestamp) > duration + AppConfig.shared.lowPowerWindowGracePeriod
        }
        func clusteredAnchor(in samples: [CLLocation], dwell: TimeInterval,
                             radius: CLLocationDistance, fraction: Double) -> CLLocation? {
            guard let first = samples.first,
                  location.timestamp.timeIntervalSince(first.timestamp) >= dwell else { return nil }
            let requiredCount = Int(ceil(Double(samples.count) * fraction))
            for anchor in samples {
                let nearbyCount = samples.reduce(0) {
                    $0 + (anchor.distance(from: $1) < radius ? 1 : 0)
                }
                if nearbyCount >= requiredCount && anchor.distance(from: location) < radius {
                    return anchor
                }
            }
            return nil
        }

        if HealthManager.shared.hasReceivedMotionActivity,
           motion == .stationary, !isMovingBySensor,
           let anchor = clusteredAnchor(in: stationaryLocationWindow,
                                        dwell: AppConfig.shared.lowPowerDwellDuration,
                                        radius: AppConfig.shared.lowPowerDwellDistance,
                                        fraction: AppConfig.shared.lowPowerClusterFraction) {
            return anchor
        }

        // A genuinely moving phone should leave a tight spatial cluster. Do
        // not accept a reported speed above the stationary threshold here.
        guard location.speed < AppConfig.shared.stationaryDwellSpeed else { return nil }
        let strictSamples = stationaryLocationWindow.filter {
            location.timestamp.timeIntervalSince($0.timestamp)
                <= AppConfig.shared.lowPowerStrictDwellDuration + AppConfig.shared.lowPowerWindowGracePeriod
        }
        return clusteredAnchor(in: strictSamples,
                               dwell: AppConfig.shared.lowPowerStrictDwellDuration,
                               radius: AppConfig.shared.lowPowerStrictDwellDistance,
                               fraction: AppConfig.shared.lowPowerStrictClusterFraction)
    }

    /// 移动时连续高精度采样；自动模式长时停留后保留标准定位离开监测，
    /// Core Motion、围栏、Visit 和显著位置变化也可恢复这里的参数。
    private func applyContinuousLocationSettings(to manager: CLLocationManager) {
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
    }

    private func setupNetworkMonitoring() {
        pathMonitor = NWPathMonitor()
        pathMonitor?.pathUpdateHandler = { [weak self] path in
            guard let self = self, path.status == .satisfied else { return }
            // Available interfaces may include Wi-Fi even while cellular is
            // carrying the connection. Inspect the active path instead.
            let currentType: NWInterface.InterfaceType? = path.usesInterfaceType(.wifi)
                ? .wifi : (path.usesInterfaceType(.cellular) ? .cellular : nil)
            
            Task { @MainActor in
                // 核心逻辑：如果从 WiFi 切换到蜂窝数据，大概率是出门了
                if self.lastInterfaceType == .wifi && currentType == .cellular {
                    // This is an early sampling signal, not proof of departure.
                    // Requiring Motion here defeats the fallback when riding is
                    // still classified as stationary. Keep the stay intact and
                    // use the existing bounded boost to obtain GPS evidence.
                    print("🌐 Network switched from WiFi to Cellular; boosting location.")
                    self.forceHighAccuracyBoost()
                }
                self.lastInterfaceType = currentType
            }
        }
        let queue = DispatchQueue(label: "NetworkMonitor")
        pathMonitor?.start(queue: queue)
    }
    
    /// 遍历原始轨迹存储目录，找出所有有记录的日期并缓存
    @ObservationIgnored private var availableRawDatesGeneration = 0

    func refreshAvailableRawDates() {
        // Directory listing and file-name parsing run off main; only the
        // latest request's result is assigned.
        availableRawDatesGeneration += 1
        let generation = availableRawDatesGeneration
        Task { @MainActor [weak self] in
            let dates = await Task.detached(priority: .utility) {
                RawLocationStore.shared.availableDatesForPreferredRecordingDevice()
            }.value
            guard let self, generation == self.availableRawDatesGeneration else { return }
            self.availableRawDates = dates
        }
    }
    
    private var lastLocationChangeSift: Date = .distantPast
    
    private func setupTimers() {
        // Hourly local maintenance and optional one-way raw trajectory backup.
        refreshTimer = Timer.publish(every: 3600, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                Task {
                    await self?.triggerTimelineSift()
                    self?.checkMidnightSift()
                    let autoBackupEnabled = UserDefaults.standard.object(
                        forKey: RawLocationStore.autoBackupEnabledKey
                    ) as? Bool ?? true
                    if autoBackupEnabled {
                        do {
                            _ = try await RawLocationStore.shared.backupToiCloud(
                                recentDays: AppConfig.shared.cloudRawTrajectoryAutoBackupLookbackDays
                            )
                        } catch {
                            print("Raw location automatic backup failed: \(error)")
                        }
                    }
                }
            }

        // Location watchdog: recover stalled updates while moving, and probe long stays
        // so leaving indoor venues does not depend solely on delayed visit/region events.
        locationWatchdogTimer = Timer.publish(every: 60, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                if NotificationManager.shared.isDailySummaryPreparationDue {
                    self?.triggerNotificationSummaryRefresh(prepareAI: true)
                }
                self?.runLocationWatchdog()
            }

        // Location callbacks refresh immediately while moving. This timer is a
        // best-effort content refresh while the process is runnable; background
        // location callbacks advance ContentState's duration bucket separately.
        liveActivityRefreshTimer = Timer.publish(every: 60, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] now in
                guard let self, self.isTracking else { return }
                self.refreshCurrentStayState()
                let interval: TimeInterval = self.uiIsMoving ? 60 : 5 * 60
                guard now.timeIntervalSince(self.lastScheduledLiveActivityRefresh) >= interval else { return }
                self.lastScheduledLiveActivityRefresh = now
                self.checkLiveActivity(forceContentUpdate: true)
            }
        
        // Initial check on launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            self.checkMidnightSift()
        }
    }

    private func runLocationWatchdog() {
        guard isTracking else { return }

        let status = locationManager.authorizationStatus
        guard status == .authorizedAlways else { return }
        guard shouldRunActiveLocationRecovery else { return }

        let now = Date()

        // The UI moving label can remain true after standard GPS stops because
        // there are no further GPS callbacks to clear its hysteresis. Never let
        // that presentation state wake a confirmed low-power stay.
        let motion = HealthManager.shared.currentMotionType
        let isMovingBySensor = HealthManager.shared.isMoving
            || motion == .walking
            || motion == .running
            || motion == .cycling
            || motion == .automotive
        // An active continuous session must recover even before its first fix
        // confirms movement. Otherwise failed delivery waits for the very GPS
        // evidence that the recovery is meant to obtain.
        let shouldRecoverMovingUpdates = isMovingBySensor || !isUsingAutomaticStationaryLowPower

        let gap: TimeInterval
        if let last = lastUpdateTime {
            gap = now.timeIntervalSince(last)
        } else if shouldRecoverMovingUpdates {
            // No fresh fix has arrived since this recording session started.
            // Cached locations do not update lastUpdateTime, so movement must
            // still enter the same recovery path after the startup grace period.
            gap = now.timeIntervalSince(lastStartTrackingAt)
        } else {
            requestStationaryDepartureProbeIfNeeded(now: now, lastUpdateGap: .infinity)
            return
        }

        if !shouldRecoverMovingUpdates {
            requestStationaryDepartureProbeIfNeeded(now: now, lastUpdateGap: gap)
            return
        }

        guard gap > AppConfig.shared.movingRecoveryGapThreshold else { return }
        
        // Throttle recovery attempts to at most once per minute while moving.
        if now.timeIntervalSince(lastRecoveryBoostTime) < AppConfig.shared.recoveryBoostThrottleInterval {
            return
        }
        lastRecoveryBoostTime = now

        print("[LocationManager] ⚠️ No location updates for \(Int(gap))s while moving. Restarting updates…")
        ensureSignificantMonitoringActive()
        if isUsingAutomaticStationaryLowPower {
            forceHighAccuracyBoost()
        } else {
            // Restart delivery without repeatedly extending the boost or
            // erasing the observation window needed to return to low power.
            applyLocationAccuracyMode()
            locationManager.startUpdatingLocation()
        }
    }

    private func finishStationaryDepartureProbe(persisted: Bool = false) {
        stationaryProbeTask?.cancel()
        stationaryProbeTask = nil
        let waiter = backgroundSampleWaiter
        backgroundSampleWaiter = nil
        backgroundSampleStartedAt = nil
        // Restore the currently selected mode, not the mode at probe start:
        // a departure or a settings change may have happened while waiting.
        if isTracking { applyLocationAccuracyMode() }
        waiter?.resume(returning: persisted)
    }

    func recordBackgroundLocationSample() async -> Bool {
        guard isTracking, isAuthorized, backgroundSampleWaiter == nil else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                finishStationaryDepartureProbe()
                // Install only after the previous probe has restored its mode.
                backgroundSampleWaiter = continuation
                backgroundSampleStartedAt = Date()
                requestStationaryDepartureProbeIfNeeded(now: Date(), lastUpdateGap: .infinity, backgroundRefresh: true)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishStationaryDepartureProbe() }
        }
    }

    nonisolated static func isBackgroundSample(_ location: CLLocation, requestedAt: Date?) -> Bool {
        guard let requestedAt else { return false }
        return location.timestamp >= requestedAt
            && location.horizontalAccuracy > 0
            && location.horizontalAccuracy <= AppConfig.shared.maxGPSAccuracyFilter
    }

    private func requestStationaryDepartureProbeIfNeeded(now: Date, lastUpdateGap: TimeInterval, backgroundRefresh: Bool = false) {
        guard isTracking, isAuthorized else { return }
        if !backgroundRefresh {
            guard currentLocationAccuracyMode == .automatic, isUsingAutomaticStationaryLowPower,
                  lastUpdateGap >= AppConfig.shared.rawStationaryHeartbeatInterval,
                  now.timeIntervalSince(lastStationaryProbeTime) >= AppConfig.shared.stationaryLocationSampleInterval else { return }
        }
        guard stationaryProbeTask == nil else { return }
        lastStationaryProbeTime = now
        ensureSignificantMonitoringActive()
        // Refresh the inexpensive continuous watch. Do not mix requestLocation
        // with an active standard session: Core Location can cancel the one-shot
        // request and report an error instead of improving departure coverage.
        if currentLocationAccuracyMode == .automatic, isUsingAutomaticStationaryLowPower {
            applyAutomaticStationaryDepartureWatchSettings()
        }
        locationManager.distanceFilter = kCLDistanceFilterNone
        stationaryProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(AppConfig.shared.stationaryLocationProbeDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finishStationaryDepartureProbe()
        }
        locationManager.startUpdatingLocation()
        print("[LocationManager] 🧭 Brief stationary sample probe started.")
    }

    /// Best-effort refresh while the process is runnable. BGAppRefresh uses
    /// recordBackgroundLocationSample to wait for persistence explicitly.
    func sampleStationaryLocationIfNeeded() {
        requestStationaryDepartureProbeIfNeeded(now: Date(), lastUpdateGap: .infinity)
    }

    private var shouldRunActiveLocationRecovery: Bool {
        let modeRaw = UserDefaults.standard.string(forKey: LocationAccuracyMode.userDefaultsKey) ?? LocationAccuracyMode.automatic.rawValue
        let mode = LocationAccuracyMode(rawValue: modeRaw) ?? .automatic
        return mode != .powerSaving
    }
    
    private func checkMidnightSift() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let lastSift = UserDefaults.standard.object(forKey: "lastMidnightSift") as? Date ?? .distantPast
        
        if lastSift < today {
            // It's a new day, sift yesterday
            siftYesterday()
            UserDefaults.standard.set(Date(), forKey: "lastMidnightSift")
        }
    }
    
    private func triggerTimelineSiftDebounced(moving: Bool) {
        let interval = moving
            ? AppConfig.shared.movingTimelineSiftInterval
            : AppConfig.shared.timelineSiftDebounceInterval
        let now = Date()
        guard now.timeIntervalSince(lastLocationChangeSift) >= interval else { return }
        lastLocationChangeSift = now
        Task {
            await triggerTimelineSift()
        }
    }

    /// 新定位到达后，专门收敛“当前地点”可能重复生成的足迹。
    /// 不在启动时扫描历史数据，避免首屏已经展示的时间线被异步改写。
    private func scheduleLiveFootprintMerge() {
        liveFootprintMergeTask?.cancel()
        liveFootprintMergeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled,
                  let self,
                  let context = self.modelContext,
                  let lastLocation = self.lastLocation,
                  abs(lastLocation.timestamp.timeIntervalSinceNow)
                    < AppConfig.shared.currentLocationFreshnessThreshold else {
                return
            }

            // Commit UI edits first so the background pass sees them, then
            // merge on a background context and notify on main as before.
            if context.hasChanges { try? context.save() }
            let container = context.container
            let didMerge = await Task.detached(priority: .utility) {
                LocationManager.mergeRecentStoredFootprints(in: ModelContext(container))
            }.value
            if didMerge {
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
        }
    }
    
    @MainActor
    func triggerTimelineSift(requiresFreshRun: Bool = false) async {
        guard let context = modelContext else { return }
        // `syncDay` also rejects duplicate work, but callers used to continue
        // after that rejection and each post another data-change notification,
        // rebuild the visible timeline/map, and reschedule the daily summary.
        // Make every concurrent caller join the same whole side-effect chain.
        if let timelineSiftTask {
            print("[TimelineAuto] join automatic sync already in progress")
            await timelineSiftTask.value
            if requiresFreshRun {
                // The joined pass may have read its raw-point snapshot before an
                // explicit arrival boundary was persisted. Wait for its owner to
                // release the shared task, then guarantee one post-arrival pass.
                while self.timelineSiftTask != nil {
                    await Task.yield()
                }
                await triggerTimelineSift()
            }
            return
        }

        let task = Task { @MainActor in
            print("[TimelineAuto] start automatic sync for today")
            // Keep automatic processing on the same complete two-pass path as the
            // user's "重新生成本日数据" action.  The light first pass can create or
            // merge an intermediate segment, and only the consolidation follow-up
            // exposes the remaining gap as the final footprint/transport pair.
            guard await PersistentTimelineBuilder.syncDay(date: Date(), in: context) else { return }
            print("[TimelineAuto] finished automatic sync for today")
            NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            // syncDay may have just persisted transport records. Refresh after the
            // write so the notification does not retain its earlier 0m snapshot.
            triggerNotificationSummaryRefresh()
#if canImport(ActivityKit)
            if #available(iOS 16.1, *), let location = lastLocation {
                CurrentLiveActivityManager.shared.updateLiveActivity(location: location, modelContext: context)
            }
#endif
        }
        timelineSiftTask = task
        await task.value
        timelineSiftTask = nil
    }
    
    private func siftYesterday() {
        /*
        let container = modelContext?.container
        Task.detached(priority: .background) { [weak self] in
            guard let self = self, let container = container else { return }
            let context = ModelContext(container)
            // Sifting yesterday involves ensuring the last segment is closed
            // Consolidate handles recent 7 days, so it will cover yesterday.
            // 用户要求：不要在此处合并
            // await self.consolidateFootprints(in: context)
        }
        */
    }
    
    /// Re-read the system setting whenever the app becomes active.  The user can
    /// change Location Services in Settings while our process is suspended, in
    /// which case Core Location may not deliver a delegate callback until after
    /// the next request.
    func refreshAuthorizationStatus() {
        authStatus = locationManager.authorizationStatus
        isAuthorized = (authStatus == .authorizedAlways || authStatus == .authorizedWhenInUse)
        isAlwaysAuthorized = (authStatus == .authorizedAlways)
    }

    var lastUpdateTimeString: String {
        guard let time = lastUpdateTime else { return "--:--" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: time)
    }

    var stayDuration: String? {
        let now = Date()
        let start: Date
        
        if let localStart = potentialStopStartLocation?.timestamp {
            start = localStart
        } else if let status = UserDefaults.standard.dictionary(forKey: "liveStayStatus"),
                  let ts = status["start"] as? Double {
            start = Date(timeIntervalSince1970: ts)
        } else if let firstPoint = allTodayPoints.first?.timestamp {
            start = firstPoint
        } else {
            return nil
        }

        let duration = now.timeIntervalSince(start)
        return duration.formattedStayDuration
    }

    /// Explicitly closes the live trip at the latest known coordinate and starts
    /// a new provisional stay. Both iPhone and Watch route through this method so
    /// the transport is generated once from the same persisted raw-point stream.
    @MainActor
    @discardableResult
    func confirmArrival() async -> Bool {
        guard isTracking,
              potentialStopStartLocation == nil,
              let observed = lastLocation else { return false }

        let now = Date()
        let arrival = CLLocation(
            coordinate: observed.coordinate,
            altitude: observed.altitude,
            horizontalAccuracy: observed.horizontalAccuracy,
            verticalAccuracy: observed.verticalAccuracy,
            course: observed.course,
            speed: 0,
            timestamp: now
        )

        // Change the visible state immediately. The persisted boundary below is
        // what makes timeline reconstruction close the trip at this exact time.
        lastLocation = arrival
        lastUpdateTime = now
        accuracy = arrival.horizontalAccuracy
        uiIsMoving = false
        uiMovingStartedAt = nil
        lastMovingEvidenceTime = .distantPast
        potentialStopStartLocation = arrival
        clearOngoingPlaceOverride()
        ongoingTitle = nil
        saveOngoingTitle()
        savePotentialStop()

        // Keep the Live Activity in lockstep with the current timeline row.
        // Do this before rebuilding persisted timeline records, which may take
        // long enough to leave the old transport activity visibly stuck.
        checkLiveActivity(forceContentUpdate: true)
        WatchSyncManager.shared.syncSnapshot()

        lastRawLocationSaveTimestamp = max(lastRawLocationSaveTimestamp, now)
        lastSavedRawLocation = arrival
        trackingPoints.append(arrival)
        allTodayPoints.append(arrival)

        await withCheckedContinuation { continuation in
            RawLocationStore.shared.saveLocation(arrival) {
                continuation.resume()
            }
        }

        await triggerTimelineSift(requiresFreshRun: true)
        WatchSyncManager.shared.syncSnapshot()
        return true
    }

    /// Cached match for the current location. Recomputed when the location,
    /// stay anchor, place override or place list changes, so location
    /// callbacks and view bodies read it without rescanning every place.
    private(set) var matchedPlace: Place?

    private func refreshMatchedPlace() {
        let resolved = resolveMatchedPlace()
        if resolved !== matchedPlace {
            matchedPlace = resolved
        }
    }

    private func resolveMatchedPlace() -> Place? {
        if let overrideID = ongoingPlaceOverrideID,
           let overridePlace = allPlaces.first(where: { $0.placeID == overrideID }) {
            return overridePlace
        }

        guard let location = lastLocation ?? potentialStopStartLocation else { return nil }
        // Current stays must use the same established matcher as footprint
        // creation: user-defined important places first, ordinary POIs only
        // when no important place contains the coordinate.
        return Self.matchedPlace(for: location.coordinate, in: allPlaces)
    }

    func requestPermission() {
        locationManager.requestAlwaysAuthorization()
    }

    /// iOS only grants the initial "When In Use" choice first. Once that real
    /// system callback arrives, make the separate Core Location request for the
    /// "Always" upgrade. This does not fabricate an app-side authorization UI.
    private func requestAlwaysAuthorizationUpgrade() {
        let isTrackingEnabled = UserDefaults.standard.object(forKey: "isTrackingEnabled") as? Bool ?? true
        guard isTrackingEnabled, authStatus == .authorizedWhenInUse, !isRequestingAlwaysAuthorization else { return }
        isRequestingAlwaysAuthorization = true

        Task { @MainActor [weak self] in
            // Let the first system authorization sheet fully dismiss before
            // requesting the real follow-up sheet.
            try? await Task.sleep(nanoseconds: 750_000_000)
            let isTrackingEnabled = UserDefaults.standard.object(forKey: "isTrackingEnabled") as? Bool ?? true
            guard let self, isTrackingEnabled, self.authStatus == .authorizedWhenInUse else {
                self?.isRequestingAlwaysAuthorization = false
                return
            }
            self.locationManager.requestAlwaysAuthorization()
            self.isRequestingAlwaysAuthorization = false
        }
    }

    func forceRefreshOngoingAnalysis() {
        guard isTracking, let loc = lastLocation else { return }
        ongoingTitle = nil
        analyzeOngoingStay(at: loc)
    }

    func clearOngoingStayState() {
        potentialStopStartLocation = nil
        pendingDepartureLocation = nil
        ongoingTitle = nil
        clearOngoingPlaceOverride()
        UserDefaults.standard.removeObject(forKey: "pending_lat")
        UserDefaults.standard.removeObject(forKey: "pending_lng")
        UserDefaults.standard.removeObject(forKey: "pending_time")
        UserDefaults.standard.removeObject(forKey: "pending_title")
    }
    
    // MARK: - 后台保活与自动恢复
    
    /// 确保 Significant Location Monitoring 处于激活状态
    /// 即使 App 被系统终止，该监控也会让系统在用户位置发生显著变化时重新启动 App
    /// 这是 iOS 系统级别的唤醒机制，不依赖 App 是否在运行
    func ensureSignificantMonitoringActive() {
        let status = locationManager.authorizationStatus
        guard status == .authorizedAlways else {
            print("[LocationManager] Cannot start significant monitoring: authorization is \(status.rawValue)")
            return
        }
        locationManager.startMonitoringSignificantLocationChanges()
        locationManager.startMonitoringVisits()
        
        // 确保后台定位配置正确。不要在这里禁止系统自动暂停：
        // 此方法也会在已确认的长时停留期间调用，否则会再次变成
        // 整夜持续的后台定位会话。
        locationManager.allowsBackgroundLocationUpdates = true
        
        print("[LocationManager] ✅ Significant location monitoring & visit monitoring ensured active.")
    }
    
    /// 后台恢复时自动回填记录空白（从上一条原始轨迹到现在的间隙）
    /// 当 App 被系统杀死后重新启动时调用，确保不会丢失被杀进程期间的轨迹数据
    func backfillFromLastRecording() {
        let now = Date()
        let today = Calendar.current.startOfDay(for: now)
        
        // 检查今日最后一条原始记录的时间
        let todayPoints = RawLocationStore.shared.loadLocations(for: today)
        let lastRecordTime = todayPoints.last?.timestamp ?? today
        let gap = now.timeIntervalSince(lastRecordTime)
        
        // 如果间隙超过 30 分钟，记录一次日志以便调试
        if gap > 30 * 60 {
            print("[LocationManager] ⚠️ Recording gap detected: \(Int(gap/60)) minutes since last point at \(lastRecordTime)")
        }
        
        // 无需手动回填——Significant Location Change 被触发后 didUpdateLocations 会自动写入新点
        // 真正的修复在于确保 Significant Location Monitoring 始终激活
    }
    
    func startTracking() {
        // First check permission and settings
        // Default to true if not explicitly set
        let isEnabled = UserDefaults.standard.object(forKey: "isTrackingEnabled") as? Bool ?? true
        
        guard isEnabled else {
            stopTracking()
            return
        }

        // Permission prompts are owned by the visible authorization flow. Do not
        // start a fake tracking session without access. For a previously
        // installed app with no decision yet, this is the real Core Location
        // request that starts the system authorization flow.
        refreshAuthorizationStatus()
        guard isAuthorized else {
            if authStatus == .notDetermined {
                locationManager.requestAlwaysAuthorization()
            }
            stopTracking()
            return
        }

        let now = Date()
        if isTracking {
            // App-root, scene-active, and timeline appearance can all request
            // tracking during the same launch. Keep an authorization upgrade
            // reflected without reapplying accuracy or restarting monitors.
            locationManager.allowsBackgroundLocationUpdates = isAlwaysAuthorized
            HealthManager.shared.startActivityTracking()
            updateUIMovementState(
                isMovingEvidence: HealthManager.shared.isMoving,
                source: "startTracking:existing"
            )
            sampleStationaryLocationIfNeeded()
            checkLiveActivity()
            return
        }

        // 这个值不应依赖上一次进程存活时的 CLLocationManager 配置。若用户仍
        // 授予“始终允许”，每次恢复采集都明确打开后台回调；若被降级为“使用
        // App 期间”，则只允许前台采集，避免留下看似开启、实际无法后台记录的状态。
        locationManager.allowsBackgroundLocationUpdates = isAlwaysAuthorized
        locationManager.pausesLocationUpdatesAutomatically = false

        locationManager.startUpdatingLocation()
        locationManager.startMonitoringSignificantLocationChanges()
        locationManager.startMonitoringVisits()
        lastStartTrackingAt = now
        isTracking = true
        HealthManager.shared.startActivityTracking()
        updateUIMovementState(
            isMovingEvidence: HealthManager.shared.isMoving,
            source: "startTracking:new"
        )
        checkLiveActivity()

        // CLLocationManager 的参数不会跨进程可靠保留；每次恢复记录都重新应用用户选择，
        // 防止应用重启或系统唤醒后先以初始化时的高精度运行。
        applyLocationAccuracyMode()
        
        // 启动/回到前台只恢复定位，不重整已保存的时间线。startTracking() 会在
        // 每次启动和 scene active 时调用；在这里清理、合并或回填历史数据会让
        // 首屏先显示旧结果、随后又被异步任务改写。重整仅应由新轨迹处理或用户
        // 主动发起的“重新生成”触发。
    }


    func stopTracking() {
        stationaryRegionUpdateTask?.cancel()
        stationaryRegionUpdateTask = nil
        locationManager.stopUpdatingLocation()
        locationManager.stopMonitoringSignificantLocationChanges()
        locationManager.stopMonitoringVisits()
        HealthManager.shared.stopActivityTracking()
        for region in locationManager.monitoredRegions {
            if region.identifier == "StationaryWakeupRegion" {
                locationManager.stopMonitoring(for: region)
            }
        }
        isTracking = false
        // No current state exists after an explicit stop; a pending motion
        // settle must not later resume location updates.
        uiMovementSettleTask?.cancel()
        uiMovementSettleTask = nil
        uiIsMoving = false
        uiMovingStartedAt = nil
        // A later manual restart must begin with a fresh high-accuracy fix.
        // Do not carry an old stationary decision across an explicit stop.
        isUsingAutomaticStationaryLowPower = false
        finishStationaryDepartureProbe()
        stationaryLocationWindow.removeAll()
        stationaryLowPowerAnchor = nil
        lastSavedRawLocation = nil
        lastRawLocationSaveTimestamp = .distantPast
        // 清理当前可能的停留状态
        potentialStopStartLocation = nil
        pendingDepartureLocation = nil
        ongoingTitle = nil
        UserDefaults.standard.removeObject(forKey: "pending_lat")
        UserDefaults.standard.removeObject(forKey: "pending_lng")
        UserDefaults.standard.removeObject(forKey: "pending_time")
        clearOngoingPlaceOverride()
#if canImport(ActivityKit)
        if #available(iOS 16.1, *) {
            CurrentLiveActivityManager.shared.stop()
        }
#endif
    }

    /// 合并数据库中已有的碎片足迹（必须在主线程执行）
    /// 第一步：删除时长 < 5分钟的噪点记录
    /// 第二步：合并间隔 < 30分钟 且 距离 < 200m 的相邻记录
    nonisolated public func consolidateFootprints(in context: ModelContext, targetDate: Date? = nil) async {
        await Self.consolidateStoredFootprints(in: context, targetDate: targetDate)
    }

    /// Context-only implementation so the background syncDay pass can run it
    /// on its own working context. Places come from the same context (the
    /// timeline's place list is the full Place set sorted by name).
    nonisolated static func consolidateStoredFootprints(in context: ModelContext, targetDate: Date? = nil) async {
        let mergeTime: TimeInterval = AppConfig.shared.liveStayMergeTimeThreshold
        let mergeDist: CLLocationDistance = AppConfig.shared.liveStayMergeDistanceThreshold
        let minKeepDuration: TimeInterval = AppConfig.shared.liveStayMinDurationThreshold

        let descriptor: FetchDescriptor<Footprint>
        if let target = targetDate {
            let startOfDay = Calendar.current.startOfDay(for: target)
            let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay)!
            descriptor = FetchDescriptor<Footprint>(
                predicate: #Predicate { $0.statusValue != "ignored" && $0.startTime >= startOfDay && $0.startTime < endOfDay },
                sortBy: [SortDescriptor(\.startTime, order: .forward)]
            )
        } else {
            // 为了性能，自动维护只针对最近 7 天的数据，避免每次全量扫库导致卡顿
            let sevenDaysAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
            descriptor = FetchDescriptor<Footprint>(
                predicate: #Predicate { $0.statusValue != "ignored" && $0.startTime > sevenDaysAgo },
                sortBy: [SortDescriptor(\.startTime, order: .forward)]
            )
        }
        guard let all = try? context.fetch(descriptor) else { return }
        let places = (try? context.fetch(FetchDescriptor<Place>(sortBy: [SortDescriptor(\Place.name)]))) ?? []

        // ── 第一步：清理噪点（时长 < 5分钟 或 完全重复的记录）──
        var seen = Set<String>()
        for fp in all {
            // 删除时长过短的记录。
            // 用户手动调整时间会将足迹标记为 manual；它同样必须受保护，否则
            // 启动维护会删掉它，随后 gap filling 又会根据原始轨迹重新生成，形成循环。
            let hasUserEdits = fp.isUserModifiedForDailySummary
            guard !hasUserEdits else { continue }

            if fp.duration < minKeepDuration {
                context.delete(fp)
                continue
            }
            // 删除完全重复的记录（相同 startTime + endTime + 坐标）
            let key = "\(fp.startTime.timeIntervalSince1970)-\(fp.endTime.timeIntervalSince1970)-\(fp.latitude)-\(fp.longitude)"
            if seen.contains(key) {
                context.delete(fp)
            } else {
                seen.insert(key)
            }
        }

        // ── 第二步：重新 fetch 清理后的记录，做合并 ──
        guard let cleaned = try? context.fetch(descriptor) else { return }

        let grouped = Dictionary(grouping: cleaned) { fp -> Date in
            Calendar.current.startOfDay(for: fp.startTime)
        }

        for (_, dayFootprints) in grouped {
            let sorted = dayFootprints.sorted { $0.startTime < $1.startTime }
            var workingSorted = sorted
            
            // 获取当天的所有交通记录，避免在内层循环中每次查询
            let startOfDay = Calendar.current.startOfDay(for: sorted.first?.startTime ?? Date())
            let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay)!
            let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
                $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
            })
            let allDayTransports = (try? context.fetch(tpDesc)) ?? []
            let rawPoints = RawLocationStore.shared.loadAllDevicesLocations(for: startOfDay)


            var i = 0
            while i < workingSorted.count - 1 {
                let base = workingSorted[i]
                let next = workingSorted[i+1]

                // 时间间隔：负数表示重叠，视同可合并
                let timeGap = next.startTime.timeIntervalSince(base.endTime)
                let baseLoc = CLLocation(latitude: base.latitude, longitude: base.longitude)
                let nextLoc = CLLocation(latitude: next.latitude, longitude: next.longitude)
                let dist = baseLoc.distance(from: nextLoc)

                // `manual` is a durable timeline boundary, not just a hint for
                // activity inference.  In particular, a user can split one
                // continuous stay into two records at exactly the same place.
                // Do not let cold-start maintenance or a later cloud import put
                // that pair back together; only the explicit UI merge may do so.
                guard base.status != .manual, next.status != .manual else {
                    i += 1
                    continue
                }

                // 硬规则：若两段停留之间存在交通记录，则禁止合并，避免“出门回来仍是一条长足迹”。
                let mergedStart = min(base.startTime, next.startTime)
                let mergedEnd = max(base.endTime, next.endTime)

                let calendar = Calendar.current
                let baseIsSameDay = calendar.isDate(base.startTime, inSameDayAs: base.endTime.addingTimeInterval(-0.001))
                let nextIsSameDay = calendar.isDate(next.startTime, inSameDayAs: next.endTime.addingTimeInterval(-0.001))
                guard baseIsSameDay, nextIsSameDay, calendar.isDate(base.startTime, inSameDayAs: next.startTime) else {
                    i += 1
                    continue
                }
                
                // 核心修复：避免 SwiftData #Predicate 在 Date 比较时的隐式失败，改为内存中匹配
                let hasTransportBetween = allDayTransports.contains { t in
                    return t.endTime > mergedStart && t.startTime < mergedEnd
                }
                
                if hasTransportBetween {
                    i += 1
                    continue
                }

                if timeGap <= mergeTime && dist <= mergeDist {
                    guard !TimelineBuilder.hasRawMovementBetween(base, next, points: rawPoints) else {
                        i += 1
                        continue
                    }
                    // 合并：取最早 start、最晚 end
                    base.startTime = min(base.startTime, next.startTime)
                    base.endTime = max(base.endTime, next.endTime)
                    base.date = Calendar.current.startOfDay(for: base.startTime)
                    base.duration = base.endTime.timeIntervalSince(base.startTime)
                    
                    var path = base.footprintLocations
                    path.append(contentsOf: next.footprintLocations)
                    base.footprintLocations = path
                    
                    // 合并照片 ID（核心修复：防止照片记录在足迹合并中丢失）
                    if !next.photoAssetIDs.isEmpty {
                        var combined = base.photoAssetIDs
                        for pid in next.photoAssetIDs {
                            if !combined.contains(pid) { combined.append(pid) }
                        }
                        base.photoAssetIDs = combined
                    }
                    
                    context.delete(next)
                    workingSorted.remove(at: i + 1)
                    // i 不递增，继续尝试将后续邻近项合并进来
                } else {
                    i += 1
                }
            }
            
            // ── 第二步：对单条过长/跨度过大的足迹进行“回溯拆分”（针对存量错分数据） ──
            for fp in sorted {
                // 地点自动重校准（自愈逻辑）：仅对未匹配或标记为 TBD 的进行校准，避免性能问题
                // 地点自动重校准（自愈逻辑）：仅对未匹配或标记为 TBD 的进行校准，避免性能问题
                if fp.placeID == nil || fp.locationHash == "TBD" {
                    if let bestPlace = Self.matchedPlace(for: CLLocationCoordinate2D(latitude: fp.latitude, longitude: fp.longitude), in: places) {
                        if fp.placeID != bestPlace.placeID {
                            fp.placeID = bestPlace.placeID
                            if (fp.address ?? "").isEmpty { fp.address = bestPlace.name }
                        }
                    }
                }
                
                splitStoredFootprintByDistance(fp, in: context)
            }
        }

    }

    /// 针对已经合并成一整个 Footprint 的轨迹，尝试进行聚类拆分
    nonisolated public func splitLargeFootprintByDistance(_ fp: Footprint, in context: ModelContext) {
        Self.splitStoredFootprintByDistance(fp, in: context)
    }

    nonisolated static func splitStoredFootprintByDistance(_ fp: Footprint, in context: ModelContext) {
        let coords = fp.footprintLocations
        // 核心：基于位置聚类寻找多个“停留点”
        // 安全保护：不自动处理用户手动编辑过、有照片、或者是已确认的足迹，避免干扰用户已有工作
        let hasUserEdits = fp.isAddressEditedByHand || !(fp.reason ?? "").isEmpty || !fp.photoAssetIDs.isEmpty || fp.status == .manual
        if hasUserEdits { return }
        
        guard coords.count > 15 else { return } // 略微增加密度要求
        
        var clusters: [(start: Int, end: Int, center: CLLocationCoordinate2D)] = []
        var i = 0
        while i < coords.count {
            var j = i + 1
            while j < coords.count {
                let startLoc = CLLocation(latitude: coords[i].latitude, longitude: coords[i].longitude)
                let currLoc = CLLocation(latitude: coords[j].latitude, longitude: coords[j].longitude)
                if startLoc.distance(from: currLoc) < min(100.0, AppConfig.shared.mergeDistanceThreshold * 0.8) { // 动态聚类半径
                    j += 1
                } else {
                    break
                }
            }
            // 如果某区域连续聚集了 4 个点以上，判定为一个独立停留点
            if (j - i) >= 4 {
                let segment = Array(coords[i..<j])
                let lat = segment.map { $0.latitude }.reduce(0, +) / Double(segment.count)
                let lon = segment.map { $0.longitude }.reduce(0, +) / Double(segment.count)
                clusters.append((i, j - 1, CLLocationCoordinate2D(latitude: lat, longitude: lon)))
            }
            i = j
        }
        
        // 如果发现了多个在地理上相互疏离（距离 > 120m）的聚类
        if clusters.count > 1 {
            var distinctClusters: [(start: Int, end: Int)] = []
            if let first = clusters.first {
                distinctClusters.append((first.start, first.end))
                var lastCenter = first.center
                
                for k in 1..<clusters.count {
                    let curr = clusters[k]
                    let lastLoc = CLLocation(latitude: lastCenter.latitude, longitude: lastCenter.longitude)
                    let currLoc = CLLocation(latitude: curr.center.latitude, longitude: curr.center.longitude)
                    
                    if currLoc.distance(from: lastLoc) > AppConfig.shared.mergeDistanceThreshold {
                        distinctClusters.append((curr.start, curr.end))
                        lastCenter = curr.center
                    } else {
                        // 距离很近，扩展现有的段
                        let lastIdx = distinctClusters.count - 1
                        distinctClusters[lastIdx].end = curr.end
                    }
                }
            }
            
            if distinctClusters.count > 1 {
                let totalPoints = Double(coords.count)
                let totalDuration = fp.duration
                let baseStart = fp.startTime
                let minDuration = AppConfig.shared.stayDurationThreshold
                let splitRanges = distinctClusters.map { cluster -> (start: Date, end: Date, coords: [CLLocationCoordinate2D], duration: TimeInterval) in
                    let subCoords = Array(coords[cluster.start...cluster.end])
                    let sTime = baseStart.addingTimeInterval(totalDuration * (Double(cluster.start) / totalPoints))
                    let eTime = baseStart.addingTimeInterval(totalDuration * (Double(cluster.end) / totalPoints))
                    let duration = eTime.timeIntervalSince(sTime)
                    return (sTime, eTime, subCoords, duration)
                }

                // 拆分后的每一段都必须满足最小时长门槛，否则保留原足迹，避免制造 3 分钟碎片。
                guard splitRanges.allSatisfy({ $0.duration >= minDuration }) else {
                    return
                }
                
                // 进行逻辑拆分
                for (idx, segment) in splitRanges.enumerated() {
                    if idx == 0 {
                        fp.footprintLocations = segment.coords
                        fp.startTime = segment.start
                        fp.endTime = segment.end
                        fp.date = Calendar.current.startOfDay(for: segment.start)
                        fp.duration = segment.duration
                        fp.duration = segment.duration
                        fp.locationHash = "SPLIT_FIXED"
                    } else {
                        let newFp = Footprint(
                            date: Calendar.current.startOfDay(for: segment.start),
                            startTime: segment.start,
                            endTime: segment.end,
                            footprintLocations: segment.coords,
                            locationHash: "SPLIT_FIXED",
                            duration: segment.duration,
                            status: fp.status
                        )
                        // Inherit from base
                        newFp.placeID = fp.placeID
                        newFp.address = fp.address
                        context.insert(newFp)
                    }
                }
                
                // The synchronization owner commits these records first;
                // autoFillMissingActivityTypes then queues their analysis.
            }
        }
    }

    /// 检查今日最新的几个足迹，如果同一地点且时间连续，则合并，以旧的足迹为准，保留用户修改
    @MainActor
    @discardableResult
    public func mergeRecentFootprints(in context: ModelContext) -> Bool {
        Self.mergeRecentStoredFootprints(in: context)
    }

    /// Context-only implementation; the live merge scheduler runs it on a
    /// background context.
    @discardableResult
    nonisolated static func mergeRecentStoredFootprints(in context: ModelContext) -> Bool {
        let now = Date()
        let startOfDay = Calendar.current.startOfDay(for: now)
        let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay)!
        let recentCutoff = now.addingTimeInterval(-30 * 60)
        
        let descriptor = FetchDescriptor<Footprint>(
            predicate: #Predicate { $0.startTime >= startOfDay && $0.startTime < endOfDay && $0.statusValue != "ignored" },
            sortBy: [SortDescriptor(\.startTime, order: .forward)]
        )
        
        guard let todayFps = try? context.fetch(descriptor) else { return false }
        var recentFps = Array(todayFps.filter { $0.endTime >= recentCutoff }.suffix(5))
        guard recentFps.count >= 2 else { return false }
        
        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay && $0.statusRaw != "ignored"
        })
        let allDayTransports = (try? context.fetch(tpDesc)) ?? []
        
        var didMerge = false
        var i = 0
        while i < recentFps.count - 1 {
            let base = recentFps[i]
            let next = recentFps[i + 1]

            let bEnd = base.endTime
            let nStart = next.startTime

            let baseLoc = CLLocation(latitude: base.latitude, longitude: base.longitude)
            let nextLoc = CLLocation(latitude: next.latitude, longitude: next.longitude)
            // This lightweight path runs after location updates and on launch.
            // A manual split must be protected here too, including when both
            // pieces share a place ID and their time ranges touch.
            guard base.status != .manual, next.status != .manual else {
                i += 1
                continue
            }

            let isSamePlace = (base.placeID != nil && base.placeID == next.placeID)
                || baseLoc.distance(from: nextLoc) <= AppConfig.shared.mergeDistanceThreshold

            let calendar = Calendar.current
            let baseIsSameDay = calendar.isDate(base.startTime, inSameDayAs: base.endTime.addingTimeInterval(-0.001))
            let nextIsSameDay = calendar.isDate(next.startTime, inSameDayAs: next.endTime.addingTimeInterval(-0.001))
            guard baseIsSameDay, nextIsSameDay, calendar.isDate(base.startTime, inSameDayAs: next.startTime) else {
                i += 1
                continue
            }
            
            let hasTransportBetween = allDayTransports.contains { t in
                t.endTime > bEnd && t.startTime < nStart
            }
            
            if hasTransportBetween {
                i += 1
                continue
            }
            
            let timeGap = nStart.timeIntervalSince(bEnd)
            if timeGap > AppConfig.shared.stayMergeGapThreshold
                || liveMergeWouldHideUnsyncedGap(timeGap: timeGap) {
                i += 1
                continue
            }
            
            if isSamePlace {
                base.endTime = max(base.endTime, next.endTime)
                base.duration = base.endTime.timeIntervalSince(base.startTime)
                
                var newLocations = base.footprintLocations
                newLocations.append(contentsOf: next.footprintLocations)
                base.footprintLocations = newLocations
                
                var mergedPhotos = base.photoAssetIDs
                for pid in next.photoAssetIDs {
                    if !mergedPhotos.contains(pid) { mergedPhotos.append(pid) }
                }
                base.photoAssetIDs = mergedPhotos
                
                if base.activityTypeValue == nil {
                    base.activityTypeValue = next.activityTypeValue
                }
                
                context.delete(next)
                recentFps.remove(at: i + 1)
                didMerge = true
                // Do not increment i, continue to check next
            } else {
                i += 1
            }
        }
        guard didMerge else { return false }
        try? context.save()
        return true
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Core Location can batch a whole background interval into one callback.
        // Keeping only `locations.last` turns every such batch into a straight
        // route segment, even though the system delivered all intermediate GPS
        // samples.  Process each sample chronologically so the existing
        // drift checks and five-second persistence throttle apply per point.
        let chronologicalLocations = locations.sorted(by: { $0.timestamp < $1.timestamp })
        for (index, rawLocation) in chronologicalLocations.enumerated() {
            processLocationUpdate(
                rawLocation,
                from: manager,
                isLatestInBatch: index == chronologicalLocations.count - 1
            )
        }
    }

    private func processLocationUpdate(
        _ rawLocation: CLLocation,
        from manager: CLLocationManager,
        isLatestInBatch: Bool
    ) {
        guard rawLocation.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(rawLocation.coordinate) else {
            return
        }

        // 全局纠正：进入中国境内后，立即将 WGS-84 转换为 GCJ-02
        // 这样后续所有逻辑（足迹存储、地标匹配、UI显示）都统一使用火星坐标系
        let location = rawLocation.gcj02
        let isFreshLocation = abs(location.timestamp.timeIntervalSinceNow)
            < AppConfig.shared.currentLocationFreshnessThreshold

        // --- UI 移动状态证据（用于卡片标题稳定显示） ---
        let motion = HealthManager.shared.currentMotionType
        let isMovingBySensor = HealthManager.shared.isMoving
            || motion == .walking
            || motion == .running
            || motion == .cycling
            || motion == .automotive
        // --- 核心改进：预先过滤离谱漂移点，防止污染原始轨迹 CSV ---
        // A background callback can deliver samples older than the newest point
        // already held in memory. Never compare such a sample with a future point:
        // the resulting distance / absolute-time calculation can reject valid
        // intermediate route samples before they reach RawLocationStore.
        if let last = trackingPoints.last, last.timestamp < location.timestamp {
            let dist = location.distance(from: last)
            let time = location.timestamp.timeIntervalSince(last.timestamp)
            if time > 0 {
                let calcSpeed = dist / time
                // A precise return after several compact, inaccurate fixes must
                // reach the raw store so the later cluster filter can compare
                // both sides. Otherwise the bad cluster becomes the last anchor.
                let recentWeakPoints = Array(trackingPoints.suffix(15)).filter {
                    last.timestamp.timeIntervalSince($0.timestamp) <= 5 * 60
                }
                let weakCount = recentWeakPoints.filter { $0.horizontalAccuracy >= 150 }.count
                let isPreciseReturnFromWeakCluster =
                    location.horizontalAccuracy > 0 && location.horizontalAccuracy <= 100 &&
                    dist >= 2_000 && recentWeakPoints.count >= 3 &&
                    weakCount * 5 >= recentWeakPoints.count * 4 &&
                    recentWeakPoints.allSatisfy { $0.distance(from: last) <= 100 }
                
                // 新增：物理不可能的速度直接过滤（如 5秒内 3公里 = 600m/s）
                if calcSpeed > AppConfig.shared.physicalMaxSpeedThreshold && !isPreciseReturnFromWeakCluster {
                    print("Detected impossible jump, skipping point. Speed: \(calcSpeed) m/s")
                    return
                }
                
                // 地铁/隧道环境常见的离谱漂移：精度骤降 (>500m) 且瞬间位移巨大，
                // 或位置推算出极高速、但 Core Location 自身并没有报告高速。
                // 不能仅因 >216km/h + 精度 >80m 就丢弃：高铁的真实定位会恰好满足它，
                // 这样会让旧的实时停留永远得不到“已离开”的点。
                let hasReportedHighSpeed = location.speed >= AppConfig.shared.reportedHighSpeedThreshold
                let isRidiculous = (location.horizontalAccuracy > 400 && dist > 1500 && !hasReportedHighSpeed)
                    || (calcSpeed > 60.0 && location.horizontalAccuracy > 80 && !hasReportedHighSpeed)
                if isRidiculous && !isPreciseReturnFromWeakCluster {
                    print("Detected ridiculous drift, skipping point. Dist: \(dist), Acc: \(location.horizontalAccuracy)")
                    return 
                }
            }
        }

        if lastLocation == nil || location.timestamp >= lastLocation!.timestamp {
            locationUpdateRevision += 1
            lastLocation = location
            acceptedLocationUpdates.send((rawLocation, location))
            accuracy = location.horizontalAccuracy
        }
        // A stale background batch is useful for filling RawLocations, but it
        // must not convince the watchdog that live delivery has recovered.
        if isFreshLocation {
            lastUpdateTime = Date()
            if isLatestInBatch, stationaryProbeTask != nil, backgroundSampleWaiter == nil,
               location.horizontalAccuracy > 0,
               location.horizontalAccuracy <= AppConfig.shared.maxGPSAccuracyFilter {
                finishStationaryDepartureProbe()
            }
        }

        // Indoor fixes often report a plausible speed even while jumping around a
        // building.  Do not let that noise continuously reset the stationary
        // dwell timer when Core Motion explicitly says the phone is stationary.
        // A large, reasonably accurate displacement is still accepted so a
        // misclassified vehicle can wake tracking without waiting for Motion.
        let distanceFromStop = (stationaryLowPowerAnchor ?? potentialStopStartLocation)
            .map { location.distance(from: $0) } ?? 0
        let driftResistantDepartureDistance = max(
            AppConfig.shared.departureDriftResistantFloor,
            location.horizontalAccuracy * AppConfig.shared.departureDriftResistantRatio
        )
        let hasStrongGPSDepartureEvidence = isFreshLocation
            && location.horizontalAccuracy >= 0
            && location.horizontalAccuracy < AppConfig.shared.departureAccuracyThreshold
            && distanceFromStop > driftResistantDepartureDistance
        // When Motion is unavailable or incorrectly remains stationary, the
        // low-power standard session is the only prompt departure signal. Use
        // speed plus accuracy-relative displacement so indoor jitter cannot
        // promote a single noisy fix to a ten-minute high-accuracy session.
        let hasPromptLowPowerDepartureEvidence = isUsingAutomaticStationaryLowPower
            && isFreshLocation
            && (stationaryLowPowerAnchor ?? potentialStopStartLocation).map {
                Self.hasPromptAutomaticDepartureEvidence(location, from: $0)
            } == true
        let hasLowPowerGPSDepartureEvidence = hasPromptLowPowerDepartureEvidence
            || (isUsingAutomaticStationaryLowPower
            && isFreshLocation
            && location.horizontalAccuracy >= 0
            && location.horizontalAccuracy < AppConfig.shared.departureAccuracyThreshold
            && location.speed > AppConfig.shared.stationaryDwellSpeed
            && distanceFromStop > max(
                AppConfig.shared.lowPowerStrictDwellDistance,
                location.horizontalAccuracy * AppConfig.shared.departureDriftResistantRatio
            ))
        let isMovingByGPS = isFreshLocation
            && location.speed >= 0
            && location.speed > AppConfig.shared.stationaryDwellSpeed
            && (motion != .stationary || hasStrongGPSDepartureEvidence || hasLowPowerGPSDepartureEvidence)
        updateUIMovementState(
            isMovingEvidence: isMovingByGPS,
            source: "didUpdateLocations",
            hasLocationEvidence: true
        )
        
        // 0. 智能节能：根据速度和停留状态动态调整定位参数
        let place = matchedPlace
        let speed = max(0, location.speed)
        // Core Location's inferred speed is noisy indoors. Once Core Motion has
        // an explicit stationary classification, use that stronger signal for
        // the dwell gate instead of requiring every GPS fix to report < 1 m/s.
        let stationaryGateSpeed = motion == .stationary ? 0 : speed
        
        // 判定是否正在长久停留
        // 我们将其放宽到 150m (从 300m 下调)，并增加已知地点粘性
        let isStationary: Bool = {
            // ✅ 出门保护期：任何 boost 触发后 10 分钟内，强制维持高频模式
            // 防止 GPS/传感器还未稳定时，节能逻辑过早将精度降回低频
            if Date() < departureBoostEndTime {
                return false
            }
            
            // ✅ 核心修复：移动锁定 — 只要 UI 层判定为"正在移动"（带 120 秒滞回），
            // 就强制维持高频记录，绝不降频！这是防止走路时丢点的最关键保护。
            // 实现用户要求："一旦侦测到移动,就要一直详细记,直到停留时间足够生成足迹"
            if uiIsMoving {
                return false
            }
            
            guard let startLoc = potentialStopStartLocation else { return false }
            let duration = Date().timeIntervalSince(startLoc.timestamp)
            let distance = location.distance(from: startLoc)
            
            // C: 运动状态锁（优先级最高）- 如果传感器检测到正在步行/跑步/骑行，
            // 哪怕 GPS 位移没跟上，也要维持高频记录（传感器比 GPS 快）
            let motion = HealthManager.shared.currentMotionType
            if motion == .walking || motion == .running || motion == .cycling || motion == .automotive {
                return false
            }
            
            // A: 通用逻辑 - 5分钟以上且位移在 150m 内 (应对室内漂移)
            // 必须同时要求当前瞬时速度也很低：拥堵路段的电动车/自行车常常
            // 蠕行前进（净位移 5 分钟内 <150m），但瞬时速度并不为 0，且 CoreMotion
            // 对这种走走停停的低速骑行经常识别失败（既不是 .cycling 也不是
            // .automotive，触发不了上面的 C 规则）。若只看位移就判定为停留，
            // 会把还在骑行途中的这一段错误降为低频采样，制造出真实的记录空档，
            // 时间线因此把这段连续骑行渲染成实线-虚线交替。
            if duration > AppConfig.shared.stationaryDwellDuration
                && distance < AppConfig.shared.stationaryDwellDistance
                && stationaryGateSpeed < AppConfig.shared.stationaryDwellSpeed {
                return true
            }
            
            // 不再根据“已知地点 + 60 秒低速”提前进入节能。交通刚从地点范围内
            // 出发、在红灯短停或路口减速时都可能满足该条件；此时若降为低频采样，
            // 离开后会缺少连续的原始轨迹点。统一由上面的 5 分钟低位移规则确认停留。
            return false
        }()
        
        let modeRaw = UserDefaults.standard.string(forKey: LocationAccuracyMode.userDefaultsKey) ?? LocationAccuracyMode.automatic.rawValue
        let currentMode = LocationAccuracyMode(rawValue: modeRaw) ?? .automatic
        
        if currentMode == .automatic, isLatestInBatch {
            // The power decision uses its own clustered observation window.
            // Neither the UI moving label nor a provisional footprint start
            // can veto a real long indoor stay.
            // Keep observing during the boost. Otherwise its expiry starts a
            // second full dwell window and unnecessarily extends high accuracy.
            let anchor = isFreshLocation
                ? stationaryAnchor(for: location, motion: motion, isMovingBySensor: isMovingBySensor)
                : nil
            let shouldUseStationaryLowPower = anchor != nil && Date() >= departureBoostEndTime

            if isUsingAutomaticStationaryLowPower
                && (isMovingBySensor || hasStrongGPSDepartureEvidence || hasLowPowerGPSDepartureEvidence) {
                forceHighAccuracyBoost()
            } else if shouldUseStationaryLowPower {
                stationaryLowPowerAnchor = anchor
                updateRegionMonitoring(isStationary: true)
                enterAutomaticStationaryLowPower()
            } else if isUsingAutomaticStationaryLowPower {
                // Queued and significant-change callbacks are not, by
                // themselves, evidence that the user has left the stay.
                enterAutomaticStationaryLowPower()
            } else {
                applyContinuousLocationSettings(to: manager)
            }
        }
        if isLatestInBatch {
            updateRegionMonitoring(isStationary: isUsingAutomaticStationaryLowPower || isStationary || place?.isIgnored == true)
        }

        // 反地理编码更新地址（高速节流至 1000 米，兼顾体验与能效）
        let geocodeThrottleDist: Double = (speed > 10.0) ? 1000.0 : 100.0 
        let shouldGeocode = lastGeocodedLocation.map {
            location.distance(from: $0) > geocodeThrottleDist
        } ?? true
        
        if isLatestInBatch && shouldGeocode {
            lastGeocodedLocation = location
            geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
                if let placemark = placemarks?.first {
                    // 优先获取兴趣点（如：某某商场、某某公园）
                    let poiName = placemark.areasOfInterest?.first
                    let name = [poiName, placemark.name, placemark.thoroughfare, placemark.subLocality, placemark.locality, placemark.country]
                        .compactMap { $0 }
                        .first
                    
                    if let name, !name.isEmpty {
                        Task { @MainActor [weak self] in
                            self?.applyCurrentAddress(name, for: location)
                        }
                        return
                    }
                }

                Task { @MainActor [weak self] in
                    let fallback = await OpenStreetMapGeocoder.shared.lookup(coordinate: location.coordinate)
                    guard let name = fallback?.placeName, !name.isEmpty else { return }
                    self?.applyCurrentAddress(name, for: location)
                }
            }
        }
        
        // 1. 永久保存原始点（RawLocationStore 内部已实现异步队列写入，不会阻塞主线程）。
        // CLLocationManager 在静止时也可能连续按秒回调；原始轨迹、内存轨迹和实时
        // 足迹分析必须共享同一个节流条件，避免 CSV 虽节流但内存/分析仍堆积秒级点。
        let rawTimestampDelta = location.timestamp.timeIntervalSince(lastRawLocationSaveTimestamp)
        // 较新的实时点可能先于系统积压的后台批量到达。旧逻辑只接受比上次保存
        // “更新”的时间戳，因而会把随后交付的一整批驾驶轨迹全部跳过。
        // CSV 的读取端本来就会按时间排序；迟到但相隔至少一个节流窗口的样本必须保存。
        let isDelayedBatchSample = rawTimestampDelta <= -rawLocationMinimumSaveInterval
        let isRedundantConfirmedStationaryFix: Bool = {
            guard !isDelayedBatchSample,
                  isUsingAutomaticStationaryLowPower,
                  !isMovingBySensor,
                  !hasLowPowerGPSDepartureEvidence,
                  location.speed < AppConfig.shared.stationaryDwellSpeed,
                  let anchor = stationaryLowPowerAnchor,
                  let saved = lastSavedRawLocation,
                  Calendar.current.isDate(saved.timestamp, inSameDayAs: location.timestamp),
                  location.timestamp.timeIntervalSince(saved.timestamp) < AppConfig.shared.rawStationaryHeartbeatInterval else {
                return false
            }
            return location.distance(from: anchor) < AppConfig.shared.lowPowerStrictDwellDistance
        }()
        let isRedundantStationaryFix: Bool = {
            guard !isDelayedBatchSample,
                  location.speed < AppConfig.shared.stationaryDwellSpeed,
                  location.horizontalAccuracy < AppConfig.shared.rawStationaryMaxAccuracy,
                  let saved = lastSavedRawLocation,
                  saved.horizontalAccuracy < AppConfig.shared.rawStationaryMaxAccuracy,
                  Calendar.current.isDate(saved.timestamp, inSameDayAs: location.timestamp),
                  location.timestamp.timeIntervalSince(saved.timestamp) < AppConfig.shared.rawStationaryHeartbeatInterval else {
                return false
            }
            let distance = location.distance(from: saved)
            return distance < AppConfig.shared.rawStationaryExactDuplicateDistance
                || (!isMovingBySensor && distance < AppConfig.shared.rawStationaryDuplicateDistance)
        }()
        // Dashboard fixes use the normal raw-store writer, including its timeline refresh.
        let isDashboardSample = dashboardRecordingStart.map { start in
            location.timestamp >= start && rawTimestampDelta > 0
                && location.horizontalAccuracy <= AppConfig.shared.maxGPSAccuracyFilter
        } ?? false
        let sampleRequest = backgroundSampleStartedAt
        let isRequestedBackgroundSample = Self.isBackgroundSample(location, requestedAt: sampleRequest)
        let shouldSaveRawLocation = isRequestedBackgroundSample || isDashboardSample || (!isRedundantConfirmedStationaryFix
            && !isRedundantStationaryFix && (lastRawLocationSaveTimestamp == .distantPast
            || rawTimestampDelta >= rawLocationMinimumSaveInterval
            || isDelayedBatchSample
            || hasPromptLowPowerDepartureEvidence))
        if shouldSaveRawLocation {
            // 保持最新时间戳作为前向节流的水位线，避免一个迟到样本倒退水位后，
            // 让后续实时回调全部绕过五秒节流。
            lastRawLocationSaveTimestamp = max(lastRawLocationSaveTimestamp, location.timestamp)
            if !isDelayedBatchSample {
                lastSavedRawLocation = location
            }
            RawLocationStore.shared.saveLocation(location) { [weak self] in
                if isRequestedBackgroundSample, self?.backgroundSampleStartedAt == sampleRequest {
                    self?.finishStationaryDepartureProbe(persisted: true)
                }
                // syncDay loads from RawLocationStore, so triggering it before this
                // write completes misses exactly the newly received transition point.
                self?.triggerTimelineSiftDebounced(
                    moving: isMovingBySensor || isMovingByGPS || hasLowPowerGPSDepartureEvidence
                )
            }
            scheduleLiveFootprintMerge()
        }
        if isLatestInBatch {
            // A batched callback only needs one visible-state/widget refresh;
            // every sample above has already been persisted independently.
            let sharedDefaults = widgetSharedDefaults()
            sharedDefaults.set(location.coordinate.latitude, forKey: "lastLat")
            sharedDefaults.set(location.coordinate.longitude, forKey: "lastLon")
            sharedDefaults.set(Date().timeIntervalSince1970, forKey: "lastLocationTime")
            Task { await WidgetDataSyncManager.shared.syncTodayOnly() }
            self.updateSharedWidgetRegion()
        }
        
        let preferredID = RawLocationStore.shared.preferredRecordingDeviceID()
        let isPrimary = preferredID.isEmpty || preferredID == RawLocationStore.shared.currentDeviceIdentifier
        
        // Settlement and the live state must use the same departure decision.
        // Otherwise a single outlier can persist a closed footprint while the
        // live stay is still waiting for its second confirming fix.
        let departureAnchor = potentialStopStartLocation
        let isSameDeparturePlace: Bool
        if let departureAnchor {
            let startPlace = matchedPlaceForStopAnchor(departureAnchor)
            let currentPlace = matchedPlaceFor(coordinate: location.coordinate)
            isSameDeparturePlace = startPlace != nil && startPlace?.placeID == currentPlace?.placeID
        } else {
            isSameDeparturePlace = false
        }
        let hasConfirmedStayDeparture = departureAnchor.map {
            Self.hasConfirmedDeparture(
                from: $0, to: location, isSamePlace: isSameDeparturePlace,
                isMovingBySensor: isMovingBySensor,
                previousCandidate: pendingDepartureLocation,
                now: location.timestamp
            )
        } ?? false

        if isPrimary, shouldSaveRawLocation, !isDelayedBatchSample {
            // 2. 更新内存数据并处理足迹分析
            self.updateTodayTotalPoints()
            self.allTodayPoints.append(location)
            
            // 处理候选足迹逻辑
            var unclassifiedQueue = self.trackingPoints.filter {
                $0.timestamp > (self.lastProcessedTimestamp ?? .distantPast) &&
                $0.timestamp < location.timestamp
            }
            if (departureAnchor == nil || hasConfirmedStayDeparture),
               let candidate = self.footprintProcessor.processNewLocation(location, queue: &unclassifiedQueue) {
                self.handleNewCandidateFootprint(candidate)
            }
            self.trackingPoints.append(location)
        }

        // Current-state recognition must consume every accepted forward fix.
        // Raw-point deduplication is a storage decision, not evidence that the
        // device is still at its previous stay.
        if isPrimary, !isDelayedBatchSample {
            // 3. 更新当前停留状态用于 UI 显示
            if let startLoc = potentialStopStartLocation {
                let isSamePlace = isSameDeparturePlace
                if hasConfirmedStayDeparture {
                    transitionToMovingAfterConfirmedDeparture(
                        source: "location",
                        shouldRequestLiveActivityRecovery: isFreshLocation
                    )
                } else if Self.isPlausibleDepartureCandidate(
                    from: startLoc,
                    to: location,
                    isSamePlace: isSamePlace
                ) {
                    if isFreshLocation, isLatestInBatch, isUsingAutomaticStationaryLowPower {
                        forceHighAccuracyBoost()
                    }
                    let candidateAge = pendingDepartureLocation.map {
                        location.timestamp.timeIntervalSince($0.timestamp)
                    }
                    if candidateAge.map({
                        $0 >= 0 && $0 <= AppConfig.shared.departureConfirmationMaxInterval
                    }) != true {
                        pendingDepartureLocation = location
                    }
                } else if isSamePlace
                            || location.distance(from: startLoc) <= AppConfig.shared.departureDistanceThreshold {
                    // A return to the stay cancels a shifted indoor fix. Poorly
                    // accurate fixes are ignored without discarding valid progress.
                    pendingDepartureLocation = nil
                }
            } else {
                // 目前没有记录停留起点（正在移动中）
                // 只有当确定没有明显移动证据时（uiIsMoving = false），才将其设为新的停留起点
                if !uiIsMoving {
                    potentialStopStartLocation = location
                    pendingDepartureLocation = nil
                    clearOngoingPlaceOverride()
                    savePotentialStop()
                    ongoingTitle = nil
                    saveOngoingTitle()
                    reconcileContinuousStayStart()
                }
            }
        }

        if isPrimary, shouldSaveRawLocation, !isDelayedBatchSample {
            // The processor emits a candidate only on departure. Keep an
            // activity-edited current stay growing while we are still here.
            if !uiIsMoving, let ongoingStart = potentialStopStartLocation?.timestamp,
               location.horizontalAccuracy > 0, location.horizontalAccuracy < 100,
               let context = modelContext {
                let observedEnd = location.timestamp
                let continuationLookupStart = ongoingStart.addingTimeInterval(
                    -AppConfig.shared.activityContinuationTolerance
                )
                var descriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
                    $0.statusValue == "manual" && $0.allowsAutomaticDurationExtension &&
                    $0.endTime >= continuationLookupStart && $0.startTime < observedEnd
                }, sortBy: [SortDescriptor(\.endTime, order: .reverse)])
                descriptor.fetchLimit = 1
                if let edited = (try? context.fetch(descriptor))?.first,
                   Footprint.extendActivityEditedStay(start: max(ongoingStart, edited.startTime),
                                                      end: observedEnd, coordinate: location.coordinate, context: context) {
                    try? context.save()
                    NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
                }
            }

            // 4. 触发正在持续停留的 AI 分析 (停留 1 小时后触发第一次，之后每 60 分钟刷新)
            if let start = potentialStopStartLocation?.timestamp {
                let duration = Date().timeIntervalSince(start)
                if duration >= 60 * 60 {
                    let isAiEnabled = UserDefaults.standard.bool(forKey: "isAiAssistantEnabled")
                    if isAiEnabled && !isAnalyzingOngoing && (ongoingTitle == nil || (lastAIAnalysisTime != nil && Date().timeIntervalSince(lastAIAnalysisTime!) > 60 * 60)) {
                        // 只在有坐标时分析
                        analyzeOngoingStay(at: location)
                    }
                }
            }
        }
        
        if isLatestInBatch {
            // --- 10 AM 往年今日检查 ---
            checkDailyPastMemories()
#if canImport(ActivityKit)
            if #available(iOS 16.1, *) {
                print("[CurrentLiveActivity] location callback processed: fresh=\(isFreshLocation), moving=\(isCurrentlyMoving), hasStayAnchor=\(potentialStopStartLocation != nil)")
                CurrentLiveActivityManager.shared.updateLiveActivity(location: location, modelContext: modelContext)
            }
#endif
            WatchSyncManager.shared.syncMovingAverageSpeedIfNeeded()
        }
    }

    static func hasConfirmedDeparture(
        from startLoc: CLLocation,
        to location: CLLocation,
        isSamePlace: Bool,
        isMovingBySensor: Bool,
        previousCandidate: CLLocation? = nil,
        now: Date = Date()
    ) -> Bool {
        let distance = location.distance(from: startLoc)
        // 高铁等高速交通中，系统已报告的速度是明确的离开证据；这时定位精度常会
        // 暂时超过普通停留精度上限。只要高速且已远离配置距离，就必须立即结束停留。
        if location.speed >= AppConfig.shared.reportedHighSpeedThreshold
            && distance > AppConfig.shared.departureHighSpeedDistance {
            return true
        }

        guard isPlausibleDepartureCandidate(
            from: startLoc,
            to: location,
            isSamePlace: isSamePlace
        ) else { return false }

        // 长时间宅家/办公后，即使 Core Motion 检测到在走路，也不能让一个室内漂移点
        // 清空停留。运动传感器只负责唤醒 GPS；普通速度的离开必须有第二个持续向外的点。
        // Every ordinary departure needs corroboration, including short stays
        // outside the place-naming radius. A single jump cannot close a stay.
        // A large indoor jump is still only one fix. Distance may wake
        // high-accuracy tracking, but must never bypass confirmation.
        guard let previousCandidate,
              isPlausibleDepartureCandidate(
                from: startLoc, to: previousCandidate, isSamePlace: false
              ) else { return false }
        // Core Motion can remain stationary/unknown during a ride. Two
        // accurate outward fixes with reported movement can corroborate
        // departure without waiting for the larger drift-distance gate.
        // Keep the same interval/progress checks for both evidence sources.
        let hasReportedMovement = previousCandidate.speed >= AppConfig.shared.departureConfirmationMinAverageSpeed
            && location.speed >= AppConfig.shared.departureConfirmationMinAverageSpeed
        let interval = location.timestamp.timeIntervalSince(previousCandidate.timestamp)
        guard interval >= AppConfig.shared.departureConfirmationMinInterval,
              interval <= AppConfig.shared.departureConfirmationMaxInterval else { return false }

        let previousDistance = previousCandidate.distance(from: startLoc)
        let outwardProgress = distance - previousDistance
        let tripDistance = location.distance(from: previousCandidate)
        let averageSpeed = tripDistance / interval
        // Missing speed / stale Motion must not veto clear GPS progress.
        // Without either corroboration, require displacement beyond both
        // fixes' accuracy envelope using the existing drift configuration.
        if !isMovingBySensor && !hasReportedMovement {
            guard previousCandidate.speed < 0 || location.speed < 0 else { return false }
        }
        let requiredProgress = isMovingBySensor || hasReportedMovement
            ? AppConfig.shared.departureConfirmationMinProgress
            : max(AppConfig.shared.departureConfirmationMinProgress,
                  max(previousCandidate.horizontalAccuracy, location.horizontalAccuracy)
                    * AppConfig.shared.departureDriftResistantRatio)
        return outwardProgress >= requiredProgress
            && tripDistance >= requiredProgress
            && averageSpeed >= AppConfig.shared.departureConfirmationMinAverageSpeed
    }

    static func isPlausibleDepartureCandidate(
        from startLoc: CLLocation,
        to location: CLLocation,
        isSamePlace: Bool
    ) -> Bool {
        guard location.horizontalAccuracy > 0,
              location.horizontalAccuracy < AppConfig.shared.departureAccuracyThreshold else { return false }
        if hasPromptAutomaticDepartureEvidence(location, from: startLoc) { return true }
        return !isSamePlace
            && location.distance(from: startLoc) > AppConfig.shared.departureDistanceThreshold
    }

    /// Reuse an overlapping persisted stay after a provisional anchor was
    /// recreated. Correct the shared source state so all surfaces keep the
    /// original duration instead of only changing one label.
    /// Reconcile the persisted stay off main, including stays discovered by
    /// background reconstruction while the live state still describes a trip.
    private func refreshCurrentStayState() {
        let now = Date()
        guard isTracking, currentStayRefreshTask == nil,
              now.timeIntervalSince(lastCurrentStayRefresh) >= AppConfig.shared.currentStayRefreshInterval,
              let container = modelContext?.container, let current = lastLocation else { return }
        lastCurrentStayRefresh = now
        let anchor = potentialStopStartLocation
        let moving = isCurrentlyMoving
        let movingStart = uiMovingStartedAt
        let revision = locationUpdateRevision
        currentStayRefreshTask = Task { @MainActor [weak self] in
            let result = await SyncDayWorker.shared.refreshStay { () -> (CLLocation?, Bool) in
                let context = ModelContext(container)
                context.autosaveEnabled = false
                var resolvedAnchor = anchor
                if moving {
                    guard let movingStart,
                          now.timeIntervalSince(current.timestamp) < AppConfig.shared.currentLocationFreshnessThreshold,
                          current.speed >= 0, current.speed < AppConfig.shared.stationaryDwellSpeed,
                          current.horizontalAccuracy > 0,
                          current.horizontalAccuracy <= AppConfig.shared.habitAnalysisAccuracyThreshold,
                          let stay = WatchSyncManager.currentStayFootprint(
                            in: context, anchor: current, placeID: nil, now: now,
                            distanceThreshold: AppConfig.shared.stayDistanceThreshold
                          ), stay.startTime >= movingStart else { return (nil, false) }
                    resolvedAnchor = CLLocation(coordinate: current.coordinate, altitude: current.altitude,
                                                horizontalAccuracy: current.horizontalAccuracy,
                                                verticalAccuracy: current.verticalAccuracy,
                                                timestamp: stay.startTime)
                }
                guard let resolvedAnchor else { return (nil, false) }
                let raw = RawLocationStore.shared.loadAllDevicesLocations(for: now)
                let changed = PersistentTimelineBuilder.continueLiveStay(
                    anchor: resolvedAnchor, current: current, now: now, rawPoints: raw, context: context
                )
                if changed {
                    do { try context.save() }
                    catch { context.rollback(); return (nil, false) }
                }
                return (moving ? resolvedAnchor : nil, changed)
            }
            guard let self else { return }
            defer { self.currentStayRefreshTask = nil }
            guard self.isTracking, !Task.isCancelled else { return }
            if self.locationUpdateRevision == revision, let restored = result.0 {
                self.adoptRecognizedStay(restored)
                self.checkLiveActivity(forceContentUpdate: true)
                WatchSyncManager.shared.syncSnapshot()
            }
            if result.1 {
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
        }
    }

    private func adoptRecognizedStay(_ anchor: CLLocation) {
        potentialStopStartLocation = anchor
        uiMovementSettleTask?.cancel()
        uiMovementSettleTask = nil
        uiIsMoving = false
        uiMovingStartedAt = nil
        lastMovingEvidenceTime = .distantPast
        pendingDepartureLocation = nil
        savePotentialStop()
    }

    private func reconcileContinuousStayStart() {
        guard let anchor = potentialStopStartLocation,
              !isCurrentlyMoving,
              let context = modelContext,
              let footprint = WatchSyncManager.currentStayFootprint(
                in: context,
                anchor: anchor,
                placeID: matchedPlace?.placeID,
                now: Date(),
                distanceThreshold: AppConfig.shared.stayDistanceThreshold
              ) else { return }

        let resolvedStart = WatchSyncManager.continuousStayStart(
            anchorStart: anchor.timestamp,
            persistedStart: footprint.startTime,
            persistedEnd: footprint.endTime,
            interruptionEnd: WatchSyncManager.latestStayInterruptionEnd(in: context, after: anchor.timestamp, now: Date()),
            continuationTolerance: footprint.status != .manual || footprint.allowsAutomaticDurationExtension
                ? AppConfig.shared.activityContinuationTolerance : 0
        )
        guard resolvedStart != anchor.timestamp else { return }

        potentialStopStartLocation = CLLocation(
            coordinate: anchor.coordinate,
            altitude: anchor.altitude,
            horizontalAccuracy: anchor.horizontalAccuracy,
            verticalAccuracy: anchor.verticalAccuracy,
            course: anchor.course,
            speed: anchor.speed,
            timestamp: resolvedStart
        )
        savePotentialStop()
        WatchSyncManager.shared.syncSnapshot()
    }

    /// Close the current stay through one path so the app row and Live Activity
    /// enter moving state together, including during a background location wake.
    private func transitionToMovingAfterConfirmedDeparture(
        source: String,
        shouldRequestLiveActivityRecovery: Bool
    ) {
        guard potentialStopStartLocation != nil else { return }
        stationaryRegionUpdateTask?.cancel()
        stationaryRegionUpdateTask = nil
        potentialStopStartLocation = nil
        pendingDepartureLocation = nil
        clearOngoingPlaceOverride()
        savePotentialStop()
        ongoingTitle = nil
        saveOngoingTitle()
        updateUIMovementState(isMovingEvidence: true, source: "departure:\(source)", hasLocationEvidence: true, allowsStartingMovement: true)
        if let departureFix = lastLocation {
            uiMovingStartedAt = min(uiMovingStartedAt ?? departureFix.timestamp, departureFix.timestamp)
        }
#if canImport(ActivityKit)
        if #available(iOS 16.1, *) {
            // This is the single confirmed stay -> movement transition. Check
            // the actual ActivityKit state here instead of hoping a later Live
            // Activity refresh reaches its recovery branch.
            if shouldRequestLiveActivityRecovery {
                CurrentLiveActivityManager.shared.notifyIfMissingForConfirmedMovement()
            }
        }
#endif
        // uiIsMoving may already be true, so its change handler is not guaranteed
        // to fire here. The cleared stay anchor changes the shared state itself.
        checkLiveActivity(forceContentUpdate: true)
        WatchSyncManager.shared.syncSnapshot()
    }

    /// Publish a reverse-geocoded place as soon as it arrives. The initial
    /// ActivityKit update runs synchronously with the location callback, before
    /// geocoding finishes; without this second pass a stationary device can
    /// keep showing the previous place until another fix or app launch.
    @MainActor
    private func applyCurrentAddress(_ address: String, for geocodedLocation: CLLocation) {
        guard lastGeocodedLocation?.timestamp == geocodedLocation.timestamp,
              currentAddress != address else { return }
        currentAddress = address
        checkLiveActivity(forceContentUpdate: true)
    }
    
    private func checkDailyPastMemories() {
        // A location callback may arrive before SwiftData has finished binding
        // the context.  Do not consume today's one attempt until the query can
        // actually run.
        guard modelContext != nil else { return }

        let now = Date()
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        
        // 只有在 10 点之后才检查
        guard hour >= 10 else { return }
        
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dateString = formatter.string(from: now)
        let defaults = UserDefaults.standard

        // Older versions consumed the daily check when this default-on setting
        // had no stored value.  Let those users recover immediately after the
        // update, without changing an explicitly disabled preference.
        let defaultEnabledMigrationKey = "didMigratePastMemoriesNotificationDefault"
        if !defaults.bool(forKey: defaultEnabledMigrationKey) {
            if defaults.object(forKey: "isPastMemoriesNotificationEnabled") == nil {
                defaults.removeObject(forKey: "lastPastMemoriesCheckDate")
            }
            defaults.set(true, forKey: defaultEnabledMigrationKey)
        }
        
        // 检查今天是否已经运行过
        let lastCheck = defaults.string(forKey: "lastPastMemoriesCheckDate")
        guard lastCheck != dateString else { return }
        
        // Keep the default consistent with SettingsView's @AppStorage default.
        // `bool(forKey:)` returns false for a key that was never stored, which
        // silently disabled this reminder for existing users.
        let isEnabled = defaults.object(forKey: "isPastMemoriesNotificationEnabled") as? Bool ?? true
        guard isEnabled else { return }

        // Mark only after the context and setting gates pass, preventing a
        // startup location callback from permanently consuming today's check.
        defaults.set(dateString, forKey: "lastPastMemoriesCheckDate")
        
        Task { @MainActor in
            await sendPastMemoriesNotificationIfAvailable(for: now)
        }
    }
    
    private func sendPastMemoriesNotificationIfAvailable(for date: Date) async {
        guard let container = modelContext?.container else { return }

        guard let highlight = await PastFootprintMemory.load(for: date, container: container) else { return }
        let yearsAgo = highlight.yearsAgo
        let fpYear = highlight.year
        let placeName = highlight.address ?? "某个地方"

        let title = "往年今日 · \(yearsAgo)年前"
        let body = "在 \(fpYear) 年的今天，你去了「\(placeName)」。点此重温那段时光。"
        
        NotificationManager.shared.sendPastMemoriesNotification(
            title: title,
            body: body,
            footprintID: nil, // 点开通知只要跳到那一天即可,不用打开足迹详情
            date: highlight.startTime
        )
    }

    @MainActor
    public func resetToday() {
        resetData(for: Date())
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refreshAuthorizationStatus()
        print("Location authorization changed: \(authStatus.rawValue)")
        if authStatus == .authorizedAlways {
            ensureSignificantMonitoringActive()
        } else if authStatus == .authorizedWhenInUse {
            requestAlwaysAuthorizationUpgrade()
        }

        if authStatus == .authorizedAlways || authStatus == .authorizedWhenInUse {
            if UserDefaults.standard.object(forKey: "isTrackingEnabled") as? Bool ?? true {
                startTracking()
            }
        } else {
            // 权限被系统或用户收回后，别把 UI 保持在“正在记录”的假状态。
            stopTracking()
        }
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        let isTrackingEnabled = UserDefaults.standard.object(forKey: "isTrackingEnabled") as? Bool ?? true
        guard isTracking, isTrackingEnabled, isAuthorized else { return }
        if currentLocationAccuracyMode == .powerSaving {
            print("[LocationManager] Location updates paused in manual power-saving mode.")
            return
        }
        if isUsingAutomaticStationaryLowPower {
            // Automatic mode promises a continuous route. Coarse wake channels
            // remain backups, so resume the inexpensive departure watch rather
            // than waiting hundreds of metres for a region/significant event.
            print("[LocationManager] Automatic departure watch paused; resuming it.")
            applyAutomaticStationaryDepartureWatchSettings()
            manager.startUpdatingLocation()
            return
        }
        // 电动车可能被 Core Motion 判为静止，恢复不能等待运动证据或 Timer。
        print("[LocationManager] Location updates paused; resuming continuous recording.")
        manager.pausesLocationUpdatesAutomatically = false
        applyLocationAccuracyMode()
        manager.startUpdatingLocation()
    }

    func locationManagerDidResumeLocationUpdates(_ manager: CLLocationManager) {
        print("[LocationManager] ▶️ Location updates resumed by system.")
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("Location manager error: \(error.localizedDescription)")
    }
    
    func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        // 核心唤醒逻辑：只要检测到“离开”某个地方，立即拉高精度，不等 GPS 位移
        if visit.departureDate != Date.distantFuture {
            print("🚀 Visit departure detected! Waking up GPS immediately...")
            // 后台唤醒路径：确保运动传感器也重新启动（系统可能已将其暂停）
            HealthManager.shared.stopActivityTracking()
            HealthManager.shared.startActivityTracking()
            forceHighAccuracyBoost()
        }
    }
    
    // MARK: - Region Monitoring for Immediate Wakeup
    
    func applyLocationAccuracyMode() {
        if stationaryProbeTask != nil || backgroundSampleWaiter != nil {
            finishStationaryDepartureProbe()
            return
        }
        let modeRaw = UserDefaults.standard.string(forKey: LocationAccuracyMode.userDefaultsKey) ?? LocationAccuracyMode.automatic.rawValue
        let mode = LocationAccuracyMode(rawValue: modeRaw) ?? .automatic
        let wasAutomaticStationaryLowPower = isUsingAutomaticStationaryLowPower
        
        switch mode {
        case .automatic:
            if isUsingAutomaticStationaryLowPower {
                applyAutomaticStationaryDepartureWatchSettings()
            } else {
                applyContinuousLocationSettings(to: locationManager)
            }
        case .high:
            isUsingAutomaticStationaryLowPower = false
            applyContinuousLocationSettings(to: locationManager)
        case .balanced:
            isUsingAutomaticStationaryLowPower = false
            locationManager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            locationManager.distanceFilter = 10.0
            locationManager.activityType = .fitness
        case .powerSaving:
            isUsingAutomaticStationaryLowPower = false
            applyPowerSavingLocationSettings()
        }
        if wasAutomaticStationaryLowPower && mode != .automatic {
            stationaryLocationWindow.removeAll()
            stationaryLowPowerAnchor = nil
            updateRegionMonitoring(isStationary: false)
            if isTracking {
                // Changing away from Automatic must resume the standard service,
                // not only change its parameters. startTracking() intentionally
                // returns early for an existing session.
                locationManager.startUpdatingLocation()
            }
        }
        print("[LocationManager] Applied LocationAccuracyMode: \(mode.rawValue)")
    }

    private func updateRegionMonitoring(isStationary: Bool) {
        let identifier = "StationaryWakeupRegion"
        stationaryRegionUpdateTask?.cancel()
        stationaryRegionUpdateTask = nil
        let existingRegion = locationManager.monitoredRegions.first {
            $0.identifier == identifier
        } as? CLCircularRegion

        guard isStationary, isTracking, isAuthorized,
              let anchor = stationaryLowPowerAnchor ?? potentialStopStartLocation else {
            if let existingRegion {
                locationManager.stopMonitoring(for: existingRegion)
            }
            return
        }

        stationaryRegionUpdateTask = Task { @MainActor [weak self] in
            // Stored stay anchors are GCJ-02; system geofences require WGS-84.
            // Conversion and reuse-distance calculation run off the main actor.
            let prepared = await Self.prepareStationaryWakeupRegion(
                anchor: anchor, existingCenter: existingRegion?.center,
                existingRadius: existingRegion?.radius
            )
            guard !Task.isCancelled, let self, self.isTracking, self.isAuthorized else { return }
            guard !prepared.reuseExisting else { return }
            if let existingRegion {
                self.locationManager.stopMonitoring(for: existingRegion)
            }
            let region = CLCircularRegion(
                center: prepared.center, radius: prepared.radius, identifier: identifier
            )
            region.notifyOnEntry = false
            region.notifyOnExit = true
            self.locationManager.startMonitoring(for: region)
        }
    }

    @concurrent
    static func prepareStationaryWakeupRegion(
        anchor: CLLocation,
        existingCenter: CLLocationCoordinate2D?,
        existingRadius: CLLocationDistance?
    ) async -> (center: CLLocationCoordinate2D, radius: CLLocationDistance, reuseExisting: Bool) {
        let center = anchor.wgs84FromGCJ02.coordinate
        let radius = max(AppConfig.shared.stationaryWakeupRegionRadius,
                         AppConfig.shared.lowPowerDwellDistance)
        let reuseExisting: Bool
        if let existingCenter, let existingRadius {
            reuseExisting = CLLocation(latitude: existingCenter.latitude, longitude: existingCenter.longitude)
                .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude))
                < AppConfig.shared.regionReuseDistanceThreshold && existingRadius >= radius
        } else {
            reuseExisting = false
        }
        return (center, radius, reuseExisting)
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        if region.identifier == "StationaryWakeupRegion" {
            print("🚧 Exited stationary region! Waking up GPS immediately...")
            // Region exits are coarse wake signals, not a fresh departure fix.
            // Only the shared GPS confirmation path may close the stay/notify.
            stationaryRegionUpdateTask?.cancel()
            stationaryRegionUpdateTask = nil
            HealthManager.shared.stopActivityTracking()
            HealthManager.shared.startActivityTracking()
            forceHighAccuracyBoost()
            manager.stopMonitoring(for: region)
        }
    }

    private func analyzeOngoingStay(at _: CLLocation) {
        let place = matchedPlace
        
        // Set title immediately based on location instead of calling AI
        self.isAnalyzingOngoing = false
        self.ongoingTitle = place?.name ?? currentAddress
        self.saveOngoingTitle()
        self.triggerNotificationSummaryRefresh()
        
    }
    
    private func checkAndSendNewPlaceNotification(
        for footprint: Footprint,
        place: Place?,
        context: ModelContext
    ) {
        let latitude = footprint.latitude
        let longitude = footprint.longitude
        let startTime = footprint.startTime
        let placeID = place?.placeID
        let placeName = place?.name ?? footprint.address ?? currentAddress
        let footprintID = footprint.footprintID
        let container = context.container

        // 新地点：历史上从未在该地点（或周边 200m）生成过足迹。
        // 由于 SwiftData Predicate 不支持计算属性 (latitude/longitude)，我们在此使用内存过滤
        // The full-history scan runs on a background context; the footprint
        // was saved by the caller, and only the notification is sent on main.
        Task.detached(priority: .utility) {
            let context = ModelContext(container)
            let location = CLLocation(latitude: latitude, longitude: longitude)
            let descriptor = FetchDescriptor<Footprint>()
            let allFootprints = (try? context.fetch(descriptor)) ?? []

            let hasHistory = allFootprints.contains { fp in
                // 排除当前及之后的（以防万一）
                if fp.startTime >= startTime { return false }

                // 如果有匹配地点，优先按地点 ID 匹配
                if let pid = placeID, fp.placeID == pid {
                    return true
                }

                // 否则按距离匹配 (200m 范围内视为同一地点)
                let fpLoc = CLLocation(latitude: fp.latitude, longitude: fp.longitude)
                return location.distance(from: fpLoc) < 200
            }

            guard !hasHistory else { return }

            await MainActor.run {
                NotificationManager.shared.sendNewFootprintActivityNotification(
                    title: "新地点足迹",
                    body: "你第一次在「\(placeName)」留下足迹。",
                    footprintID: footprintID,
                    date: startTime
                )
            }
        }
    }

    private func saveOngoingTitle() {
        if let title = ongoingTitle {
            UserDefaults.standard.set(title, forKey: "pending_title")
        } else {
            UserDefaults.standard.removeObject(forKey: "pending_title")
        }
    }
    
    /// 辅助方法：判断特定坐标匹配到的地点
     private func matchedPlaceFor(coordinate: CLLocationCoordinate2D) -> Place? {
         Self.matchedPlace(for: coordinate, in: allPlaces)
     }

     /// The stay anchor rarely changes while fixes arrive every few seconds;
     /// reuse its match until the anchor or the place list changes.
     private func matchedPlaceForStopAnchor(_ anchor: CLLocation) -> Place? {
         if let cached = stopAnchorPlaceMatch, cached.anchor === anchor { return cached.place }
         let place = matchedPlaceFor(coordinate: anchor.coordinate)
         stopAnchorPlaceMatch = (anchor, place)
         return place
     }

     /// Context-independent matcher shared by main-actor callers (allPlaces)
     /// and background passes (places fetched from their own context).
     nonisolated static func matchedPlace(for coordinate: CLLocationCoordinate2D, in allPlaces: [Place]) -> Place? {
         let loc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
         
         // 第一波：优先寻找重要地点，匹配门槛放宽至 radius + 150m 以应对 GPS 漂移
         let importantMatches = allPlaces.filter { place in
             guard place.isUserDefined && !place.isIgnored else { return false }
             let placeLocation = CLLocation(latitude: place.latitude, longitude: place.longitude)
             let distance = loc.distance(from: placeLocation)
             return distance <= Double(place.radius) + 150.0
         }.sorted { p1, p2 in
             let d1 = loc.distance(from: CLLocation(latitude: p1.latitude, longitude: p1.longitude))
             let d2 = loc.distance(from: CLLocation(latitude: p2.latitude, longitude: p2.longitude))
             return d1 < d2
         }
         
         if let bestImportant = importantMatches.first {
             return bestImportant
         }
         
         // 第二波：普通地点，半径门槛从严 (radius + 50m)
         let otherMatches = allPlaces.filter { place in
             guard !place.isUserDefined && !place.isIgnored else { return false }
             let placeLocation = CLLocation(latitude: place.latitude, longitude: place.longitude)
             let distance = loc.distance(from: placeLocation)
             return distance <= Double(place.radius) + 50.0
         }.sorted { p1, p2 in
             // 在普通地点中，依然可以考虑 isPriority 权重
             if p1.isPriority != p2.isPriority { return p1.isPriority }
             let d1 = loc.distance(from: CLLocation(latitude: p1.latitude, longitude: p1.longitude))
             let d2 = loc.distance(from: CLLocation(latitude: p2.latitude, longitude: p2.longitude))
             return d1 < d2
         }
         
         return otherMatches.first
     }

    /// 核心算法：识别习惯活动 (基于时间窗口或历史频率)
    /// 规则：如果当前时间落在历史某活动的窗口内，则 1 次即可判定；否则需要该地点历史累计 3 次以上
    private func findFrequentActivityType(for placeID: UUID, at time: Date, context: ModelContext) -> String? {
        return LocationManager.resolveFrequentActivityType(
            for: placeID,
            at: time,
            context: context,
            window: habitTimeWindow,
            threshold: habitFrequencyThreshold
        )
    }

    /// Resolves the habitual activity on a background context and assigns it
    /// (including nil, as the synchronous lookup did) on the main actor.
    private func applyFrequentActivityType(to footprint: Footprint, placeID: UUID, at time: Date, context: ModelContext) {
        let container = context.container
        let window = habitTimeWindow
        let threshold = habitFrequencyThreshold
        Task { @MainActor in
            let value = await Task.detached(priority: .utility) {
                LocationManager.resolveFrequentActivityType(
                    for: placeID,
                    at: time,
                    context: ModelContext(container),
                    window: window,
                    threshold: threshold
                )
            }.value
            guard !footprint.isDeleted, footprint.activityTypeValue != value else { return }
            footprint.activityTypeValue = value
            if let ownerContext = footprint.modelContext {
                try? ownerContext.save()
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
        }
    }

    func suggestFrequentActivityType(for placeID: UUID, at time: Date) -> String? {
        guard let context = modelContext else { return nil }
        return LocationManager.resolveFrequentActivityType(
            for: placeID,
            at: time,
            context: context,
            window: habitTimeWindow,
            threshold: habitFrequencyThreshold
        )
    }

    /// 核心算法：识别习惯活动 (静态版本以便于后台任务调用)
    nonisolated private static func resolveFrequentActivityType(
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
        let targetTotal = calendar.component(.hour, from: time) * 60 + calendar.component(.minute, from: time)
        
        var countsInWindow: [String: Int] = [:]
        var countsTotal: [String: Int] = [:]
        
        for fp in history {
            guard let type = fp.activityTypeValue else { continue }
            countsTotal[type, default: 0] += 1
            
            let fpTotal = calendar.component(.hour, from: fp.startTime) * 60 + calendar.component(.minute, from: fp.startTime)
            let diff = abs(targetTotal - fpTotal)
            if min(diff, 1440 - diff) <= window {
                countsInWindow[type, default: 0] += 1
            }
        }
        
        // 1. 优先判定窗口内的习惯：只要出现过 (1次就够)，就自动判定为该类型
        if let bestInWindow = countsInWindow.sorted(by: { $0.value > $1.value }).first {
            return bestInWindow.key
        }
        
        // 2. 其次判定该地点的整体习惯：如果历史上该地点某种类型出现超过阈值 (默认3次)
        if let bestTotal = countsTotal.sorted(by: { $0.value > $1.value }).first, 
           bestTotal.value >= threshold {
            return bestTotal.key
        }
        
        return nil
    }

    /// 后台扫描缺失活动类型的足迹并根据习惯自动补齐，同时将需要 AI 生成标题的足迹加入队列
    public func autoFillMissingActivityTypes(for date: Date) {
        guard let container = modelContext?.container else { return }
        let window = habitTimeWindow
        let threshold = habitFrequencyThreshold
        
        Task.detached(priority: .background) {
            let context = ModelContext(container)
            // 仅扫描指定日期的足迹
            let startOfDay = Calendar.current.startOfDay(for: date)
            let endOfDay = startOfDay.addingTimeInterval(86400)
            
            let fetchDescriptor = FetchDescriptor<Footprint>(
                predicate: #Predicate<Footprint> { 
                    $0.startTime >= startOfDay && $0.startTime < endOfDay && $0.statusValue != "ignored" 
                }
            )
            
            guard let footprints = try? context.fetch(fetchDescriptor), !footprints.isEmpty else { return }
            
            var activityUpdateCount = 0
            var footprintsToAnalyze: [UUID] = []
            
            for fp in footprints {
                // 1. 自动关联活动类型 (仅补齐缺失的，且跳过人工修改过的)
                if fp.activityTypeValue == nil && fp.statusValue != "manual" {
                    if let pid = fp.placeID {
                        if let type = LocationManager.resolveFrequentActivityType(
                            for: pid,
                            at: fp.startTime,
                            context: context,
                            window: window,
                            threshold: threshold
                        ) {
                            fp.activityTypeValue = type
                            activityUpdateCount += 1
                        }
                    }
                }
                
                // 2. 检查是否需要 AI 辅助生成标题及备注 (跳过已分析过和用户手动编辑过的)
                // 同时也跳过已经确定不需要 AI 的 (aiAnalyzed == true)
                if !fp.aiAnalyzed && !fp.isAddressEditedByHand {
                    footprintsToAnalyze.append(fp.footprintID)
                }
            }
            
            if activityUpdateCount > 0 {
                try? context.save()
                await MainActor.run {
                    NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
                }
            }
            
            // 批量加入 AI 分析队列
            let toAnalyze = footprintsToAnalyze
            if !toAnalyze.isEmpty {
                await MainActor.run {
                    for id in toAnalyze {
                        self.analyzeFootprintByID(id)
                    }
                }
            }
        }
    }

    private func handleNewCandidateFootprint(_ candidate: CandidateFootprint,
                                  isHistorical: Bool = false,
                                  context: ModelContext? = nil) {
        let activeContext = context ?? self.modelContext
        guard let context = activeContext else { return }

        // Persist every calendar-day segment before advancing ingestion for
        // the original candidate. Clipping only the first day used to discard
        // everything after midnight while marking that interval processed.
        let boundedDayStart = Calendar.current.startOfDay(for: candidate.startTime)
        guard let boundedDayEnd = Calendar.current.date(byAdding: .day, value: 1, to: boundedDayStart) else { return }
        if candidate.endTime > boundedDayEnd {
            for interval in PersistentTimelineBuilder.calendarDayIntervals(
                start: candidate.startTime, end: candidate.endTime
            ) {
                handleNewCandidateFootprint(CandidateFootprint(
                    startTime: interval.start, endTime: interval.end,
                    centerCoordinate: candidate.centerCoordinate,
                    duration: interval.end.timeIntervalSince(interval.start),
                    rawLocations: candidate.rawLocations
                ), isHistorical: true, context: context)
            }
            finishCandidateFootprint(candidate, isHistorical: isHistorical, context: context)
            return
        }
        let boundedStart = max(candidate.startTime, boundedDayStart)
        let boundedEnd = min(max(candidate.endTime, boundedStart), boundedDayEnd)
        guard boundedEnd > boundedStart else { return }

        let boundedRawLocations = candidate.rawLocations.filter {
            $0.timestamp >= boundedStart && $0.timestamp <= boundedEnd
        }
        let effectiveRawLocations = boundedRawLocations.isEmpty ? candidate.rawLocations : boundedRawLocations
        let effectiveCenterCoordinate = FootprintProcessor.shared.calculateCenter(effectiveRawLocations)
        let boundedCandidate = CandidateFootprint(
            startTime: boundedStart,
            endTime: boundedEnd,
            centerCoordinate: effectiveCenterCoordinate,
            duration: boundedEnd.timeIntervalSince(boundedStart),
            rawLocations: effectiveRawLocations
        )

        // All accepted candidates, including an already-owned replay, must
        // advance ingestion and publish updates through the same completion path.
        defer { finishCandidateFootprint(candidate, isHistorical: isHistorical, context: context) }

        let matchedPlace = self.matchedPlaceFor(coordinate: boundedCandidate.centerCoordinate)
        let effectivePlace = ongoingPlaceOverrideID.flatMap { overrideID in
            allPlaces.first(where: { $0.placeID == overrideID })
        } ?? matchedPlace

        if Footprint.extendActivityEditedStay(start: boundedStart, end: boundedEnd,
                                              coordinate: boundedCandidate.centerCoordinate, context: context) {
            return // defer saves, advances ingestion and publishes the update
        }
        let available = Footprint.automaticStayIntervals(start: boundedStart, end: boundedEnd, context: context)
        if available.count != 1 || available.first?.start != boundedStart || available.first?.end != boundedEnd {
            for interval in available where interval.end.timeIntervalSince(interval.start) >= AppConfig.shared.stayDurationThreshold {
                let points = effectiveRawLocations.filter { $0.timestamp >= interval.start && $0.timestamp <= interval.end }
                guard !points.isEmpty else { continue }
                handleNewCandidateFootprint(CandidateFootprint(
                    startTime: interval.start, endTime: interval.end,
                    centerCoordinate: FootprintProcessor.shared.calculateCenter(points),
                    duration: interval.end.timeIntervalSince(interval.start), rawLocations: points
                ), isHistorical: isHistorical, context: context)
            }
            return
        }

        // 检查是否需要合并之前的记录
        let targetStart = Calendar.current.startOfDay(for: boundedCandidate.startTime)
        let targetEnd = targetStart.addingTimeInterval(86400)
        
        var fetchDescriptor = FetchDescriptor<Footprint>(
            predicate: #Predicate { $0.startTime >= targetStart && $0.startTime < targetEnd },
            sortBy: [SortDescriptor(\.startTime, order: .reverse)]
        )
        fetchDescriptor.fetchLimit = 1
        
        let existingFootprints = try? context.fetch(fetchDescriptor)
        if let last = existingFootprints?.first,
           shouldMergeExistingFootprint(last, with: boundedCandidate, matchedPlace: effectivePlace) {
            // 合并逻辑：确保时间范围正确延伸，不重复生成重叠记录
            let oldEndTime = last.endTime
            let oldStartTime = last.startTime
            
            last.endTime = min(max(last.endTime, boundedCandidate.endTime), targetEnd)
            last.startTime = max(min(last.startTime, boundedCandidate.startTime), targetStart)
            last.date = Calendar.current.startOfDay(for: last.startTime)
            
            // 仅在有明显新轨迹或时间延伸时追加坐标，避免无限堆积重叠坐标
            if last.endTime > oldEndTime || last.startTime < oldStartTime {
                var currentPath = last.footprintLocations
                currentPath.append(contentsOf: boundedCandidate.rawLocations.map { $0.coordinate })
                last.footprintLocations = currentPath
            }
            
            // 重新匹配地点（以防合并过程中位置偏移导致匹配变化）
            if let mPlace = effectivePlace {
                if last.placeID != mPlace.placeID {
                    last.placeID = mPlace.placeID
                }
                if last.isAddressEditedByHand || ongoingPlaceOverrideID == mPlace.placeID || (last.address ?? "").isEmpty {
                    last.address = ongoingPlaceOverrideAddress ?? mPlace.name
                    last.isAddressEditedByHand = last.isAddressEditedByHand || ongoingPlaceOverrideID == mPlace.placeID
                }
            }
            
            if !isHistorical {
                analyzeFootprint(last, context: context)
            }
        } else {
            // 创建新足迹。重要的：日期应归于足迹开始的那一天，而非生成时的这一秒
            let newFootprint = Footprint(
                date: Calendar.current.startOfDay(for: boundedCandidate.startTime),
                startTime: boundedCandidate.startTime,
                endTime: boundedCandidate.endTime,
                footprintLocations: boundedCandidate.rawLocations.map { $0.coordinate },
                locationHash: "TBD",
                duration: boundedCandidate.duration,
                status: .confirmed,
                address: (isHistorical || currentAddress == "正在解析位置..." || currentAddress == "未知位置") ? nil : currentAddress
            )
            
            if let mPlace = effectivePlace {
                let pid = mPlace.placeID
                newFootprint.placeID = pid
                newFootprint.isAddressEditedByHand = ongoingPlaceOverrideID == pid
                
                // --- 自动关联习惯活动类型 ---
                // 只有同一地点、同一时间段出现过3次以上才关联
                // The history scan runs off main and is applied once known.
                self.applyFrequentActivityType(to: newFootprint, placeID: pid, at: boundedCandidate.startTime, context: context)
                
                // Address 优先使用地点名称，解决“标题对地点(地址)不对”的问题
                newFootprint.address = ongoingPlaceOverrideAddress ?? mPlace.name
                
                // Title uses the custom name (User preference: "Title uses name")
                
                // --- 自动补充地点分类 ---
                if mPlace.category == nil {
                    Task { [mPlace] in
                        let request = MKLocalSearch.Request()
                        request.naturalLanguageQuery = mPlace.name
                        request.region = MKCoordinateRegion(center: mPlace.coordinate, latitudinalMeters: 200, longitudinalMeters: 200)
                        let search = MKLocalSearch(request: request)
                        if let resp = try? await search.start(), let item = resp.mapItems.first {
                            mPlace.category = item.pointOfInterestCategory?.rawValue
                        }
                    }
                }
                
                // --- 标记忽略地点 ---
                if mPlace.isIgnored {
                    newFootprint.status = .ignored
                }
            }
            
            context.insert(newFootprint)
            try? context.save()

            // A detail can only be opened after the footprint has been saved.  Attach its ID
            // to the highlight notification so tapping it opens this footprint directly.
            if !isHistorical {
                checkAndSendNewPlaceNotification(
                    for: newFootprint,
                    place: effectivePlace,
                    context: context
                )
            }
            
            // 核心修复：重置或历史回溯时也要触发分析逻辑，以补全地址和标题
            analyzeFootprint(newFootprint, context: context)
        }
        
    }

    private func finishCandidateFootprint(_ candidate: CandidateFootprint, isHistorical: Bool, context: ModelContext) {
        // 处理完一个段后，更新进度
        if isHistorical {
            // 背景处理不直接操作 trackingPoints 镜像，仅记录最后处理时间
            // 实时处理时主线程再同步
        } else if !candidate.rawLocations.isEmpty {
            let threeDaysAgo = Date().addingTimeInterval(-3 * 24 * 3600)
            trackingPoints.removeAll { $0.timestamp < threeDaysAgo }
            self.lastProcessedTimestamp = candidate.endTime
            
            // A newly finalized stay is the authoritative current state while
            // the latest observation remains inside it. Previously this only
            // restored the stay anchor, leaving uiIsMoving and the previous
            // transport speed alive; the timeline could already show "家" while
            // the current card still said "正在移动". A later home fix is still
            // a stay; only a point outside the stay may keep movement alive.
            if let lastLoc = candidate.rawLocations.last {
                self.potentialStopStartLocation = lastLoc
                let latestStillAtCompletedStay = lastLocation.map {
                    $0.distance(from: lastLoc) <= AppConfig.shared.stayDistanceThreshold
                } ?? false
                if latestStillAtCompletedStay {
                    // Finalizing a snapshot does not begin a new visit. The
                    // first stay time owns the live duration, not its last fix.
                    let recognizedAnchor = CLLocation(
                        coordinate: lastLoc.coordinate, altitude: lastLoc.altitude,
                        horizontalAccuracy: lastLoc.horizontalAccuracy,
                        verticalAccuracy: lastLoc.verticalAccuracy,
                        course: lastLoc.course, speed: lastLoc.speed,
                        timestamp: candidate.startTime
                    )
                    adoptRecognizedStay(recognizedAnchor)
                    reconcileContinuousStayStart()
                    checkLiveActivity(forceContentUpdate: true)
                }
                savePotentialStop()
                clearOngoingPlaceOverride()
            }
        }

        try? context.save()

        // Location updates can keep the iPhone app running in the background. Publish the
        // saved footprint here instead of waiting for an app lifecycle change.
        if !isHistorical {
            WatchSyncManager.shared.syncSnapshot()
        }

        if !isHistorical {
            Task { @MainActor in
                // RawLocationStore.saveLocation also schedules a sift after the
                // write completes. Join that existing coalescing path instead
                // of starting a second syncDay against a stale raw-point
                // snapshot; otherwise the second request is discarded by the
                // per-day lock and the stay only appears after manual rebuild.
                await self.triggerTimelineSift(requiresFreshRun: true)
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
                self.triggerNotificationSummaryRefresh()
            }
        }
    }

    /// Live merges run before syncDay has turned the interval between two stays
    /// into a transport (a stationary sift is debounced for many minutes). A gap
    /// that syncDay would examine may be a real round trip, so it must stay open
    /// until gap processing has run; syncDay's own footprint merging then joins
    /// the two stays only when no transport was found, matching a full rebuild.
    nonisolated static func liveMergeWouldHideUnsyncedGap(timeGap: TimeInterval) -> Bool {
        timeGap > AppConfig.shared.gapFillingThreshold
    }

    private func shouldMergeExistingFootprint(_ last: Footprint, with candidate: CandidateFootprint, matchedPlace: Place?) -> Bool {
        // 实时候选足迹同样不能跨越用户手动拆分出的边界。
        // `isUserModifiedForDailySummary` 也会把自动生成的 `.confirmed`
        // 足迹视为可用于日报，不能用于这里的合并保护；手动时间线编辑
        // 才会写入 `.manual`。
        guard last.status != .manual else { return false }
        guard !Self.liveMergeWouldHideUnsyncedGap(
            timeGap: candidate.startTime.timeIntervalSince(last.endTime)
        ) else { return false }
        if let placeID = matchedPlace?.placeID, last.placeID == placeID {
            let timeGap = candidate.startTime.timeIntervalSince(last.endTime)
            return timeGap < max(AppConfig.shared.liveStayMergeTimeThreshold, AppConfig.shared.samePlaceMergeGapThreshold)
        }
        return FootprintProcessor.shared.shouldMerge(lastFootprint: last, newCandidate: candidate)
    }

    func analyzeFootprintByID(_ id: UUID) {
        guard let context = modelContext else { return }
        let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate { $0.footprintID == id })
        guard let footprint = try? context.fetch(descriptor).first else { return }
        analyzeFootprint(footprint, context: context)
    }

    func linkPhotos(to footprint: Footprint, context: ModelContext) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return }
        
        // 核心修复：即使照片在本地有效，如果缺失云端元数据（导致无法同步），也必须继续执行以补全元数据。
        let storedAssetIDs = footprint.photoAssetIDs
        let hasMetadataForAll = storedAssetIDs.allSatisfy { id in
            footprint.photoMetadata.contains(where: { $0.localIdentifier == id && $0.cloudIdentifier != nil })
        }
        
        // 时间线行是根据存储记录生成的 UI 副本（未入库）。这里只读取它的值，
        // 读写都按 footprintID 回查存储记录，因此副本同样可以触发关联；
        // 找不到对应存储记录时不会写入。
        let id = footprint.footprintID
        let startTime = footprint.startTime
        let endTime = footprint.endTime
        let coordinate = CLLocationCoordinate2D(latitude: footprint.latitude, longitude: footprint.longitude)
        
        Task { @MainActor in
        // PHAsset validation runs off main before deciding whether to rescan.
        if !storedAssetIDs.isEmpty && hasMetadataForAll,
           await PhotoService.shared.validateAssetIDsAsync(storedAssetIDs) {
            return
        }

        PhotoService.shared.fetchAssets(
            startTime: startTime,
            endTime: endTime,
            near: coordinate,
            maxDistance: AppConfig.shared.photoLinkingMaxDistance
        ) { assets in
            let autoIDs = assets.map { $0.localIdentifier }
            
            Task {
                // 强制触发一次 CloudKit 数据拉取脉冲
                CloudSettingsManager.shared.triggerDataSyncPulse()
                
                // 先在主线程获取当前状态
                let currentPhotos: ([String], [PhotoMetadata])? = await MainActor.run {
                    let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate { $0.footprintID == id })
                    guard let fp = try? context.fetch(descriptor).first,
                          fp.startTime == startTime, fp.endTime == endTime else { return nil }
                    return (fp.photoAssetIDs, fp.photoMetadata)
                }
                guard let (currentIDs, currentMetadata) = currentPhotos else { return }
                
                if currentIDs.isEmpty && autoIDs.isEmpty { return }
                
                var workingIDs = currentIDs
                var workingMetadata = currentMetadata
                var hasChanged = false
                
                // 1. 同步本地 -> 云端 (后台执行)
                let idsMissingCloud = workingIDs.filter { id in
                    !workingMetadata.contains(where: { $0.localIdentifier == id && $0.cloudIdentifier != nil })
                }
                if !idsMissingCloud.isEmpty {
                    let mappings = await PhotoService.shared.getCloudIdentifiers(for: idsMissingCloud)
                    for (localID, cloudID) in mappings {
                        if let idx = workingMetadata.firstIndex(where: { $0.localIdentifier == localID }) {
                            workingMetadata[idx].cloudIdentifier = cloudID
                        } else {
                            workingMetadata.append(PhotoMetadata(localIdentifier: localID, cloudIdentifier: cloudID))
                        }
                        hasChanged = true
                    }
                }
                
                // 2. 云端 -> 本机只写入设备内解析缓存。PHAsset 的
                // localIdentifier 在不同设备上不同，绝不能回写共享数据。
                var invalidLocalWithCloud: [PhotoMetadata] = []
                for meta in workingMetadata where meta.cloudIdentifier != nil {
                    if !(await PhotoService.shared.validateAssetIDsAsync([meta.localIdentifier])) {
                        invalidLocalWithCloud.append(meta)
                    }
                }
                
                if !invalidLocalWithCloud.isEmpty {
                    let cloudIDs = invalidLocalWithCloud.compactMap { $0.cloudIdentifier }
                    let mappings = await PhotoService.shared.getLocalIdentifiers(for: cloudIDs)
                    var resolvedByStoredIdentifier: [String: String] = [:]
                    for (cloudID, localID) in mappings {
                        if let meta = invalidLocalWithCloud.first(where: { $0.cloudIdentifier == cloudID }) {
                            resolvedByStoredIdentifier[meta.localIdentifier] = localID
                        }
                    }
                    PhotoService.shared.cacheResolvedAssetIdentifiers(resolvedByStoredIdentifier)
                }
                
                // 3. 自动关联补充与基于云端 ID 的去重
                var newFoundIDs: [String] = []
                if !autoIDs.isEmpty {
                    // 获取扫描到的照片的云端 ID
                    let autoMappings = await PhotoService.shared.getCloudIdentifiers(for: autoIDs)
                    
                    for (localID, cloudID) in autoMappings {
                        // 检查这个云端 ID 是否已经存在于我们的元数据中（即使本地 ID 不同）
                        if let existingMetaIdx = workingMetadata.firstIndex(where: {
                            $0.cloudIdentifier == cloudID || $0.localIdentifier == localID
                        }) {
                            let oldLocalID = workingMetadata[existingMetaIdx].localIdentifier
                            if oldLocalID != localID {
                                // 已有云端身份可能是另一台设备的本地 ID，
                                // 仅缓存本机映射。若该 ID 已被用户从列表移除，
                                // metadata 作为排除标记可阻止自动关联把它加回来。
                                PhotoService.shared.cacheResolvedAssetIdentifiers([oldLocalID: localID])
                            }
                        } else {
                            // 这是一个全新的照片
                            newFoundIDs.append(localID)
                        }
                    }
                }
                
                // 合并剩余的真正新发现的 ID
                if !newFoundIDs.isEmpty {
                    let combinedIDs = NSMutableOrderedSet(array: workingIDs)
                    combinedIDs.addObjects(from: newFoundIDs)
                    let newMergedIDs = combinedIDs.array as? [String] ?? workingIDs
                    
                    if newMergedIDs != workingIDs {
                        workingIDs = newMergedIDs
                        hasChanged = true

                        // 为新发现的 ID 补充元数据
                        let autoMappings = await PhotoService.shared.getCloudIdentifiers(for: newFoundIDs)
                        for (localID, cloudID) in autoMappings {
                            workingMetadata.append(PhotoMetadata(localIdentifier: localID, cloudIdentifier: cloudID))
                        }
                    }
                }

                // Repair duplicate references left by the old cross-device
                // mechanism. The same iCloud photo can have several device-
                // local IDs; keep the first persisted identity for each cloud
                // ID and let PhotoService resolve it per device.
                let cloudIdentifierByStoredID = Dictionary(
                    workingMetadata.compactMap { metadata in
                        metadata.cloudIdentifier.map { (metadata.localIdentifier, $0) }
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                var seenStoredIDs = Set<String>()
                var seenCloudIDs = Set<String>()
                let deduplicatedIDs = workingIDs.filter { storedID in
                    guard seenStoredIDs.insert(storedID).inserted else { return false }
                    guard let cloudID = cloudIdentifierByStoredID[storedID] else { return true }
                    return seenCloudIDs.insert(cloudID).inserted
                }
                if deduplicatedIDs != workingIDs {
                    workingIDs = deduplicatedIDs
                    hasChanged = true
                }

                var seenMetadataLocalIDs = Set<String>()
                var seenMetadataCloudIDs = Set<String>()
                let deduplicatedMetadata = workingMetadata.filter { metadata in
                    guard seenMetadataLocalIDs.insert(metadata.localIdentifier).inserted else { return false }
                    guard let cloudID = metadata.cloudIdentifier else { return true }
                    return seenMetadataCloudIDs.insert(cloudID).inserted
                }
                if deduplicatedMetadata != workingMetadata {
                    workingMetadata = deduplicatedMetadata
                    hasChanged = true
                }
                
                // 3.5 清理仍然无效且没有云端 ID 的残留 ID（可选，增加鲁棒性）
                // 如果一个 ID 既不能在本地找到，又没有云端 ID 记录，且我们已经有了其他有效的扫描结果，可以考虑清理它。
                // 但为了安全，目前先保留，仅靠上面的替换逻辑解决占位符优先问题。
                
                // 4. 回写主线程
                if hasChanged {
                    await MainActor.run {
                        let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate { $0.footprintID == id })
                        // A split/time edit may finish while Photos/iCloud is
                        // resolving. Never attach results for the old interval.
                        if let fp = try? context.fetch(descriptor).first,
                           fp.startTime == startTime, fp.endTime == endTime {
                            fp.photoAssetIDs = workingIDs
                            fp.photoMetadata = workingMetadata
                            try? context.save()
                            print("[\(Date())] PhotoLinker: Finished CloudID sync and auto-link for \(id)")
                            // 时间线显示的是存储记录的副本，需重建才能显示新关联的照片。
                            NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
                        }
                    }
                }
            }
        }
        }
    }

    private func analyzeFootprint(_ footprint: Footprint, context: ModelContext) {
        if footprint.status == .ignored { return }
        
        // 核心修复：必须是受管理的持久化模型才能进行后续 AI 分析并保存
        guard footprint.modelContext != nil else { return }

        enrichGeographicHierarchy(for: footprint)
        
        // 核心检查：使用显式标识判断是否已分析
        if footprint.aiAnalyzed {
            // 即便 AI 分析过了，也顺便检查下照片，确保重启或漏掉的照片能关联上
            linkPhotos(to: footprint, context: context)
            return
        }
        
        // 关联照片
        linkPhotos(to: footprint, context: context)

        // --- 逻辑重构：立即进行本地 POI 丰富 ---
        // 不再调用 AI，仅尝试通过本地已存地点或反地理编码来校准地址
        if !footprint.isAddressEditedByHand {
            let fpCoord = CLLocationCoordinate2D(latitude: footprint.latitude, longitude: footprint.longitude)
            if let matchedPOI = matchedPlaceFor(coordinate: fpCoord) {
                // 1. 优先使用本地已匹配的地点
                footprint.address = matchedPOI.name
            } else if (footprint.address ?? "").isEmpty || footprint.address == "地点记录" || footprint.address == "正在解析位置..." || footprint.address == "此处" {
                // 2. 如果没有匹配地点，且地址是通用的，则尝试反地理编码
                let location = CLLocation(latitude: footprint.latitude, longitude: footprint.longitude)
                let footprintID = footprint.footprintID
                
                geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let name: String?
                        if let placemark = placemarks?.first {
                            let resolved = await TimelineBuilder.resolveProminentPOI(coordinate: location.coordinate, placemark: placemark)
                            if resolved.isEmpty {
                                name = await OpenStreetMapGeocoder.shared.lookup(coordinate: location.coordinate)?.placeName
                            } else {
                                name = resolved
                            }
                        } else {
                            // Apple has no overseas placemark: use the shared
                            // OpenStreetMap fallback before leaving this footprint
                            // as a generic “地点记录”.
                            name = await OpenStreetMapGeocoder.shared.lookup(coordinate: location.coordinate)?.placeName
                        }

                        guard let name, !name.isEmpty else { return }
                        // 在主线程重新获取该对象，确保线程安全
                        if let mainContext = self.modelContext?.container.mainContext {
                            let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate { $0.footprintID == footprintID })
                            if let mainFp = try? mainContext.fetch(descriptor).first {
                                mainFp.address = name
                                try? mainContext.save()
                            }
                        }
                    }
                }
            }
        }

        footprint.aiAnalyzed = true
    }

    private func enrichGeographicHierarchy(for footprint: Footprint) {
        guard footprint.countryCode == nil || footprint.cityName == nil else { return }
        let location = CLLocation(latitude: footprint.latitude, longitude: footprint.longitude)
        let footprintID = footprint.footprintID
        // Snapshot before crossing into the completion handler: Footprint is a
        // SwiftData model and not Sendable, so nothing beyond this point may
        // read from `footprint` directly. The later write re-fetches by ID
        // from mainContext instead, the same pattern used everywhere else here.
        let persistedAddress = footprint.address

        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            Task { @MainActor [weak self] in
                var countryCode: String?
                var countryName: String?
                var cityName: String?
                if let placemark = placemarks?.first {
                    countryCode = placemark.isoCountryCode
                    countryName = countryCode.flatMap {
                        Locale(identifier: "zh_Hans_CN").localizedString(forRegionCode: $0)
                    } ?? placemark.country
                    cityName = placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea
                }
                if countryCode == nil || countryName?.isEmpty != false || cityName?.isEmpty != false,
                   let overseas = await OpenStreetMapGeocoder.shared.lookupInternationalHierarchy(coordinate: location.coordinate) {
                    countryCode = overseas.countryCode ?? countryCode
                    countryName = overseas.countryName ?? countryName
                    cityName = overseas.cityName ?? cityName
                }
                if (countryCode == nil || countryName?.isEmpty != false || cityName?.isEmpty != false),
                   let savedHierarchy = DFKGeographicHierarchy.fromPersistedForeignAddress(persistedAddress) {
                    countryCode = savedHierarchy.countryCode
                    countryName = savedHierarchy.countryName
                    cityName = savedHierarchy.cityName
                }
                countryName = countryName?.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? countryName
                cityName = cityName?.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? cityName
                guard let countryCode,
                      let countryName, !countryName.isEmpty,
                      let cityName, !cityName.isEmpty else {
                    return
                }
                guard let mainContext = self?.modelContext?.container.mainContext,
                      let current = try? mainContext.fetch(FetchDescriptor<Footprint>(predicate: #Predicate { $0.footprintID == footprintID })).first else {
                    return
                }
                current.countryCode = countryCode
                current.countryName = countryName
                current.cityName = cityName
                try? mainContext.save()
            }
        }
    }

    
    @discardableResult
    func triggerNotificationSummaryRefresh(prepareAI: Bool = false, allowEarlyAI: Bool = false) -> Task<Void, Never>? {
        guard let container = modelContext?.container else { return nil }
        
        let targetDate = Calendar.current.startOfDay(for: Date())
        let tomorrowStart = targetDate.addingTimeInterval(86400)
        
        // Build the notification exclusively from persisted timeline facts.
        // Raw samples and inferred straight lines between stays are not trips.
        // Fetches and counting run on a background context.
        return Task.detached(priority: .background) {
            let context = ModelContext(container)
            let fetchDescriptor = FetchDescriptor<Footprint>(
                predicate: #Predicate { $0.startTime < tomorrowStart && $0.endTime >= targetDate },
                sortBy: [SortDescriptor(\.startTime, order: .forward)]
            )

            guard let todayFootprints = try? context.fetch(fetchDescriptor) else { return }

            // Filter out ignored footprints and include ongoing stay
            let validFootprints = todayFootprints.filter { $0.status != .ignored }
            // A daily notification counts places, so repeated visits to one place
            // contribute only once. Prefer the displayed place name because the
            // same place can have separate Place records after timeline edits.
            let placeCount = Set(validFootprints.map { footprint -> String in
                let name = footprint.address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !name.isEmpty && !["正在解析位置...", "未知位置", "地点记录", "此处"].contains(name) {
                    return "name:\(name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))"
                }
                if let placeID = footprint.placeID { return "place:\(placeID.uuidString)" }
                return "coordinate:\(Int((footprint.latitude * 1000).rounded())),\(Int((footprint.longitude * 1000).rounded()))"
            }).count
            let transportDescriptor = FetchDescriptor<TransportRecord>(
                predicate: #Predicate { $0.startTime < tomorrowStart && $0.endTime > targetDate && $0.statusRaw == "active" },
                sortBy: [SortDescriptor(\.startTime, order: .forward)]
            )
            let fetchedTodayTransports = (try? context.fetch(transportDescriptor)) ?? []
            // A legacy automatic record can be active while carrying a zero-length
            // or otherwise non-moving route.  It must not become an AI "ride" fact
            // merely because it has a transport type.
            let todayTransports = fetchedTodayTransports.filter {
                $0.manualTypeRaw != nil || PersistentTimelineBuilder.hasMinimumAutomaticTransportSpan($0)
            }
            // OpenAIService refetches by ID in its own context; pass only the
            // identifiers so these background-context models stay on this task.
            let footprintIDs = validFootprints.map(\.footprintID)
            let transportIDs = todayTransports.map(\.recordID)
            let transportCount = todayTransports.count
            let mileage = todayTransports.reduce(0.0) { $0 + max(0, $1.distance) }

            let insightDescriptor = FetchDescriptor<DailyInsight>(predicate: #Predicate {
                $0.date == targetDate
            })
            let savedInsight = (try? context.fetch(insightDescriptor))?.first
            let savedOverview = savedInsight?.aiGenerated == true ? savedInsight?.content : nil

            // Publish factual counts before any AI status check or network request.
            // The notification must retain its basic data even if AI is unavailable,
            // times out, or the background execution window closes early.
            await MainActor.run {
                if Calendar.current.isDateInToday(targetDate) {
                    NotificationManager.shared.refreshDailySummary(
                        placeCount: placeCount,
                        mileage: mileage,
                        transportCount: transportCount,
                        overviewSummary: savedOverview
                    )
                }
            }

            let resolvedOverview: String?
            let hasCompletedSummary = NotificationManager.shared.hasCompletedDailySummary(for: targetDate)
            if (prepareAI || hasCompletedSummary), (placeCount > 0 || transportCount > 0) {
                resolvedOverview = await withCheckedContinuation { continuation in
                    Task { @MainActor in
                        let status = await withCheckedContinuation { authorization in
                            NotificationManager.shared.getAuthorizationStatus {
                                authorization.resume(returning: $0)
                            }
                        }
                        guard status == .authorized || status == .provisional || status == .ephemeral,
                              OpenAIService.shared.modelContainer != nil else {
                            continuation.resume(returning: savedOverview)
                            return
                        }
                        OpenAIService.shared.dailyOverviewStatus(
                            for: targetDate,
                            footprintIDs: footprintIDs,
                            transportIDs: transportIDs
                        ) { needsNetworkRequest, currentSummary, fingerprint in
                            guard needsNetworkRequest else {
                                if prepareAI, let currentSummary, !currentSummary.isEmpty {
                                    NotificationManager.shared.finishDailySummaryPreparation(
                                        for: targetDate,
                                        summary: currentSummary
                                    )
                                }
                                continuation.resume(returning: currentSummary ?? savedOverview)
                                return
                            }
                            let isRegeneration = hasCompletedSummary
                            guard NotificationManager.shared.claimDailySummaryPreparation(
                                for: targetDate,
                                allowEarly: allowEarlyAI || isRegeneration,
                                allowingCompletedSummary: isRegeneration,
                                fingerprint: fingerprint
                            ) else {
                                continuation.resume(returning: savedOverview)
                                return
                            }
                            OpenAIService.shared.currentDailyOverviewSummary(
                                for: targetDate,
                                footprintIDs: footprintIDs,
                                transportIDs: transportIDs
                            ) { summary in
                                NotificationManager.shared.finishDailySummaryPreparation(
                                    for: targetDate, summary: summary
                                )
                                continuation.resume(returning: summary)
                            }
                        }
                    }
                }
            } else {
                // Before the first preparation, ordinary refreshes only update factual stats.
                resolvedOverview = savedOverview
            }

            await MainActor.run {
                if Calendar.current.isDateInToday(targetDate) {
                    NotificationManager.shared.refreshDailySummary(
                        placeCount: placeCount,
                        mileage: mileage,
                        transportCount: transportCount,
                        overviewSummary: resolvedOverview
                    )
                }

                Task { await WidgetDataSyncManager.shared.syncTodayOnly() }
                self.updateSharedWidgetRegion()
            }
        }
    }
    
    /// 同步今日所有点位的包围盒给小组件，避免小组件去读 CSV 导致超时
    @ObservationIgnored private var widgetRegionGeneration = 0

    private func updateSharedWidgetRegion() {
        let points = self.allTodayPoints
        guard !points.isEmpty else { return }
        // The bounding box scans every point of the day; compute it off main
        // and write only the latest request's result.
        widgetRegionGeneration += 1
        let generation = widgetRegionGeneration
        Task.detached(priority: .utility) { [weak self] in
            var minLat = points[0].coordinate.latitude
            var maxLat = minLat
            var minLon = points[0].coordinate.longitude
            var maxLon = minLon

            for point in points {
                let p = point.coordinate
                minLat = min(minLat, p.latitude)
                maxLat = max(maxLat, p.latitude)
                minLon = min(minLon, p.longitude)
                maxLon = max(maxLon, p.longitude)
            }

            let latDelta = max(0.005, (maxLat - minLat) * 1.4)
            let lonDelta = max(0.005, (maxLon - minLon) * 1.4)
            let centerLat = (minLat + maxLat) / 2
            let centerLon = (minLon + maxLon) / 2

            await self?.applySharedWidgetRegion(
                generation: generation,
                centerLat: centerLat, centerLon: centerLon,
                latDelta: latDelta, lonDelta: lonDelta
            )
        }
    }

    private func applySharedWidgetRegion(generation: Int, centerLat: Double, centerLon: Double,
                                         latDelta: Double, lonDelta: Double) {
        guard generation == widgetRegionGeneration else { return }
        let sharedDefaults = widgetSharedDefaults()
        sharedDefaults.set(centerLat, forKey: "widgetRegionCenterLat")
        sharedDefaults.set(centerLon, forKey: "widgetRegionCenterLon")
        sharedDefaults.set(latDelta, forKey: "widgetRegionLatDelta")
        sharedDefaults.set(lonDelta, forKey: "widgetRegionLonDelta")
    }

    private func widgetSharedDefaults() -> UserDefaults {
#if targetEnvironment(simulator)
        return .standard
#else
        let groupID = AppConfig.shared.appGroupID
        return UserDefaults(suiteName: groupID) ?? .standard
#endif
    }


    private func savePotentialStop() {
        if let loc = potentialStopStartLocation {
            let ts = loc.timestamp.timeIntervalSince1970
            UserDefaults.standard.set(loc.coordinate.latitude, forKey: "pending_lat")
            UserDefaults.standard.set(loc.coordinate.longitude, forKey: "pending_lng")
            UserDefaults.standard.set(ts, forKey: "pending_time")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "pending_time_local_updated")
            
            // 同步至 KVS 以便多设备即时看到“正在停留”状态
            let status: [String: Any] = [
                "lat": loc.coordinate.latitude,
                "lng": loc.coordinate.longitude,
                "start": ts,
                "update": Date().timeIntervalSince1970,
                "device": deviceID
            ]
            UserDefaults.standard.set(status, forKey: "liveStayStatus")
        } else {
            UserDefaults.standard.removeObject(forKey: "pending_lat")
            UserDefaults.standard.removeObject(forKey: "pending_lng")
            UserDefaults.standard.removeObject(forKey: "pending_time")
            UserDefaults.standard.removeObject(forKey: "liveStayStatus")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "pending_time_local_updated")
        }
    }

    /// 从云端 KVS 恢复其他设备的实时停留状态
    private func syncOngoingStayFromCloud() {
        guard let status = UserDefaults.standard.dictionary(forKey: "liveStayStatus"),
              let lat = status["lat"] as? Double,
              let lng = status["lng"] as? Double,
              let startTS = status["start"] as? Double,
              let updateTS = status["update"] as? Double,
              let device = status["device"] as? String else { return }
        
        // 只同步来自其他设备的信息
        if device != deviceID {
            let localUpdate = UserDefaults.standard.double(forKey: "pending_time_local_updated")
            // 只有当云端状态比本地已知的更新时间更晚时才进行覆盖
            if updateTS > localUpdate {
                let loc = CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                    altitude: 0, horizontalAccuracy: 50, verticalAccuracy: 50,
                    timestamp: Date(timeIntervalSince1970: startTS)
                )
                
                DispatchQueue.main.async {
                    // 只有当本设备当前没有处于正在记录的活跃状态时，才显示其他设备的活跃状态
                    if !self.isTracking || self.potentialStopStartLocation == nil {
                         self.potentialStopStartLocation = loc
                    }
                }
            }
        }
    }

    private func loadPotentialStop() {
        let lat = UserDefaults.standard.double(forKey: "pending_lat")
        let lng = UserDefaults.standard.double(forKey: "pending_lng")
        let time = UserDefaults.standard.double(forKey: "pending_time")
        if lat != 0 && lng != 0 {
            let timestamp = Date(timeIntervalSince1970: time)
            // 允许恢复 30 天内的状态，不再激进地清除长达数天的“宅家”状态
            if abs(Date().timeIntervalSince(timestamp)) < 30 * 24 * 3600 {
                potentialStopStartLocation = CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                    altitude: 0,
                    horizontalAccuracy: 50,
                    verticalAccuracy: 50,
                    timestamp: timestamp
                )
                ongoingTitle = UserDefaults.standard.string(forKey: "pending_title")
            } else {
                // 清理过时状态
                clearOngoingStayState()
            }
        }
    }
    
    // --- 今日总计持久化 ---
    private func loadTodayTotalPoints() {
        let lastDate = UserDefaults.standard.string(forKey: "points_total_date") ?? ""
        let today = Date().formatted(date: .numeric, time: .omitted)
        if lastDate == today {
            let count = UserDefaults.standard.integer(forKey: "points_total_count")
            Task { @MainActor in
                self.todayTotalPointsCount = count
            }
        } else {
            Task { @MainActor in
                self.todayTotalPointsCount = 0
            }
            UserDefaults.standard.set(today, forKey: "points_total_date")
            UserDefaults.standard.set(0, forKey: "points_total_count")
        }
    }
    
    private func updateTodayTotalPoints() {
        let lastDate = UserDefaults.standard.string(forKey: "points_total_date") ?? ""
        let today = Date().formatted(date: .numeric, time: .omitted)
        
        if lastDate != today {
            todayTotalPointsCount = 1
            UserDefaults.standard.set(today, forKey: "points_total_date")
        } else {
            todayTotalPointsCount += 1
        }
        UserDefaults.standard.set(todayTotalPointsCount, forKey: "points_total_count")
    }

    nonisolated static func mergingRestoredLocations(_ restored: [CLLocation], live: [CLLocation]) -> [CLLocation] {
        var byTimestamp: [Date: CLLocation] = [:]
        for point in restored { byTimestamp[point.timestamp] = point }
        for point in live { byTimestamp[point.timestamp] = point }
        return byTimestamp.values.sorted { $0.timestamp < $1.timestamp }
    }

    func loadPointsFromStore() async {
        storeLoadRevision += 1
        let loadRevision = storeLoadRevision
        let liveRevisionAtStart = locationUpdateRevision
        let savedWatermarkAtStart = lastRawLocationSaveTimestamp
        await RawLocationStore.shared.waitForPendingWrites()
        guard loadRevision == storeLoadRevision else { return }
        let now = Date()
        let today = Calendar.current.startOfDay(for: now)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        
        // 1. 在后台加载数据
        let result = await Task.detached(priority: .userInitiated) {
            // 从本地存储恢复今日点，用于 UI 流水显示 (包含所有同步过来的设备)
            let todayPoints = RawLocationStore.shared.loadAllDevicesLocations(for: today)
            
            // 从本地存储恢复滑动窗口，用于足迹识别。包含昨日 24h 前的点 (跨设备同步)
            let yesterdayPoints = RawLocationStore.shared.loadAllDevicesLocations(for: yesterday)
            let lookbackStart = now.addingTimeInterval(-24 * 3600)
            
            let recent = (yesterdayPoints + todayPoints).filter { $0.timestamp >= lookbackStart }
            
            // 预处理 healing 逻辑
            var healingPotentialStop: CLLocation? = nil
            if let last = recent.last {
                var foundStart = last
                for i in (0..<recent.count).reversed() {
                    let p = recent[i]
                    if p.distance(from: last) < 200.0 {
                        foundStart = p
                    } else {
                        break
                    }
                }
                
                let fileDuration = last.timestamp.timeIntervalSince(foundStart.timestamp)
                // 注意：这里无法直接访问 potentialStopStartLocation，通过返回值带回
                healingPotentialStop = foundStart
                return (todayPoints, recent, healingPotentialStop, fileDuration)
            }
            return (todayPoints, recent, nil, 0.0)
        }.value
        
        guard loadRevision == storeLoadRevision else { return }
        // Writes can still be queued while the disk snapshot is read. Merge the
        // accepted in-memory samples off main, retrying only the merge if a fix
        // arrives during it; never replace them with an older file snapshot.
        while true {
            let revision = locationUpdateRevision
            let liveToday = allTodayPoints
            let liveRecent = trackingPoints
            let merged = await Task.detached(priority: .utility) {
                (Self.mergingRestoredLocations(result.0, live: liveToday.filter {
                     $0.timestamp >= today && $0.timestamp > savedWatermarkAtStart
                 }),
                 Self.mergingRestoredLocations(result.1, live: liveRecent.filter {
                     $0.timestamp >= now.addingTimeInterval(-24 * 3600)
                         && $0.timestamp > savedWatermarkAtStart
                 }))
            }.value
            guard loadRevision == storeLoadRevision else { return }
            guard revision == locationUpdateRevision else { continue }
            allTodayPoints = merged.0
            todayTotalPointsCount = merged.0.count
            trackingPoints = merged.1
            break
        }
        let lastLocInFile = result.1.last

        // Cached history cannot reset the watchdog or undo a live departure.
        await MainActor.run {
            guard loadRevision == self.storeLoadRevision else { return }
            if self.locationUpdateRevision == liveRevisionAtStart,
               let last = lastLocInFile,
               self.lastLocation.map({ $0.timestamp < last.timestamp }) ?? true {
                self.lastLocation = last
                
                // 仅当文件中的停留时长明显长于当前内存中的时长时才执行 healing
                let currentDuration = potentialStopStartLocation.map { last.timestamp.timeIntervalSince($0.timestamp) } ?? 0
                if let healing = result.2, result.3 > currentDuration + 300 {
                    self.potentialStopStartLocation = healing
                    self.uiIsMoving = false
                    self.lastMovingEvidenceTime = .distantPast
                    savePotentialStop()
                }
            }
            
            // 重要：模型上下文访问必须在主线程执行，否则会闪退
            if let context = self.modelContext {
                var fetchDescriptor = FetchDescriptor<Footprint>(
                    sortBy: [SortDescriptor(\.endTime, order: .reverse)]
                )
                fetchDescriptor.fetchLimit = 1
                if let lastFp = try? context.fetch(fetchDescriptor).first {
                    self.lastProcessedTimestamp = max(self.lastProcessedTimestamp ?? .distantPast, lastFp.endTime)
                }
            }
            
            // 数据加载完成后，后台扫描并补全缺失的活动类型
            self.autoFillMissingActivityTypes(for: today)
            self.checkLiveActivity()
        }
    }

    @MainActor
    func refreshForRecordingDeviceChange() async {
        TimelineBuilder.timelineCache.removeAll()
        refreshAvailableRawDates()
        await loadPointsFromStore()
        lastRawDataUpdateTrigger = Date()
        NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
    }
    
    /// 简单的点抽稀逻辑 (Douglas-Peucker 简化版或采样)
    nonisolated public static func simplifyCoordinates(_ coords: [CLLocationCoordinate2D], tolerance: Double) -> [CLLocationCoordinate2D] {
        guard coords.count > 2000 else { return coords } // 2000 点以下不抽稀，保证精度
        
        var simplified: [CLLocationCoordinate2D] = []
        simplified.append(coords.first!)
        
        var lastAdded = coords.first!
        for i in 1..<coords.count - 1 {
            let curr = coords[i]
            let dist = abs(curr.latitude - lastAdded.latitude) + abs(curr.longitude - lastAdded.longitude)
            if dist > tolerance {
                simplified.append(curr)
                lastAdded = curr
            }
        }
        
        simplified.append(coords.last!)
        return simplified
    }

    /// 重建所有有轨迹日期的足迹数据
    @MainActor
    func rebuildAllData() {
        guard let context = modelContext else { return }
        let dates = availableRawDates.sorted(by: <)
        guard !dates.isEmpty else { return }
        
        rebuildTask?.cancel()
        isRebuildingAll = true
        rebuildProgress = 0
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        
        rebuildTask = Task {
            let total = Double(dates.count)
            var current = 0.0
            
            for date in dates {
                if Task.isCancelled { break }
                
                let startOfDay = Calendar.current.startOfDay(for: date)
                let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay)!
                
                // 清理当天缓存
                TimelineBuilder.timelineCache.removeValue(forKey: startOfDay)
                
                // 物理清空当天所有相关记录（保留照片足迹）。必须按时间交集清理，
                // 否则昨天开始、今天结束的跨天足迹会漏删，重建后继续出现在今天。
                if context.hasChanges { try? context.save() }
                let container = context.container
                await Task.detached(priority: .userInitiated) {
                    LocationManager.clearRebuildableRecords(from: startOfDay, to: endOfDay, in: ModelContext(container))
                }.value
                
                // 调用新引擎重新构建
                await PersistentTimelineBuilder.syncDay(date: date, in: context)
                
                current += 1
                let p = current / total
                await MainActor.run {
                    self.rebuildProgress = p
                }
            }
            
            await MainActor.run {
                self.isRebuildingAll = false
                self.rebuildProgress = 1.0
                self.lastRawDataUpdateTrigger = Date()
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
        }
    }
    
    /// Deletes the automatically generated records of one day before a rebuild
    /// (photo, manual and manually typed records are kept). Runs on a
    /// background context.
    nonisolated static func clearRebuildableRecords(from startOfDay: Date, to endOfDay: Date, in context: ModelContext) {
        let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay
        })
        let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfDay && $0.endTime > startOfDay
        })
        let insightDesc = FetchDescriptor<DailyInsight>(predicate: #Predicate { $0.date == startOfDay })

        if let fps = try? context.fetch(fpDesc) {
            for fp in fps {
                if fp.photoAssetIDs.isEmpty, fp.status != .manual {
                    context.delete(fp)
                }
            }
        }
        if let tps = try? context.fetch(tpDesc) {
            for tp in tps where tp.manualTypeRaw == nil {
                context.delete(tp)
            }
        }
        if let insights = try? context.fetch(insightDesc) { for i in insights { context.delete(i) } }

        try? context.save()
    }

    @MainActor
    func cancelRebuild() {
        rebuildTask?.cancel()
        rebuildTask = nil
        isRebuildingAll = false
        rebuildProgress = 0
    }

    /// 计算路径总长度 (所有点之间的距离之和)
    nonisolated public static func calculatePathDistance(_ points: [CLLocation]) -> Double {
        guard points.count >= 2 else { return 0 }
        var distance: Double = 0
        for i in 0..<points.count - 1 {
            distance += points[i].distance(from: points[i+1])
        }
        return distance
    }
    
    /// 补对并持久化历史间隙中的足迹 (Gap Filling -> Persistence)
    /// 该方法会扫描指定日期的所有足迹，并分析现有足迹之间的间隙是否包含符合条件的停留。
    public func backfillGaps(for date: Date) {
        let startOfDay = Calendar.current.startOfDay(for: date)
        let endOfDay = startOfDay.addingTimeInterval(86400)
        
        guard let container = modelContext?.container else { return }
        Task {
            // Raw-point loading, occupied-range fetches and gap scanning run on a
            // background context; only persistence below returns to main.
            let gapsToInsert = await Task.detached(priority: .utility) { () -> [(start: Date, end: Date, center: CLLocationCoordinate2D, points: [CLLocationCoordinate2D], duration: TimeInterval)] in
                // 1. 获取当天的原始点
                let rawPoints = RawLocationStore.shared.loadAllDevicesLocations(for: date)

                guard !rawPoints.isEmpty else { return [] }
                
                // 2. 获取当天现有的足迹与交通覆盖区间，避免在交通上再回填一个足迹
                let currentContext = ModelContext(container)
                let footprintDescriptor = FetchDescriptor<Footprint>(
                    predicate: #Predicate { $0.startTime < endOfDay && $0.endTime >= startOfDay },
                    sortBy: [SortDescriptor(\.startTime)]
                )
                let transportDescriptor = FetchDescriptor<TransportRecord>(
                    predicate: #Predicate { $0.statusRaw != "ignored" && $0.startTime < endOfDay && $0.endTime >= startOfDay },
                    sortBy: [SortDescriptor(\.startTime)]
                )
                
                let footprintRanges = ((try? currentContext.fetch(footprintDescriptor)) ?? []).map { ($0.startTime, $0.endTime) }
                let transportRanges = ((try? currentContext.fetch(transportDescriptor)) ?? []).map { ($0.startTime, $0.endTime) }
                let occupiedRanges: [(start: Date, end: Date)] = (footprintRanges + transportRanges).sorted { $0.start < $1.start }

                // 3. 寻找间隙并在后台处理
                var currentTime = startOfDay
                var gapsToInsert: [(start: Date, end: Date, center: CLLocationCoordinate2D, points: [CLLocationCoordinate2D], duration: TimeInterval)] = []

                for range in occupiedRanges {
                    if range.start > currentTime.addingTimeInterval(120) {
                        if let gap = LocationManager.identifyGapStay(from: currentTime, to: range.start, rawPoints: rawPoints) {
                            gapsToInsert.append(gap)
                        }
                    }
                    currentTime = max(currentTime, range.end)
                }

                let now = Date()
                let isToday = Calendar.current.isDateInToday(date)
                let lastDataTime = rawPoints.last?.timestamp
                let dayLimit: Date
                if isToday {
                    dayLimit = now
                } else {
                    // 对于历史日期，止于最后一条数据的时间点，不再强行补齐到翌日0点
                    dayLimit = lastDataTime.map { min(endOfDay, $0) } ?? currentTime
                }

                // 4. 处理最后一个间隙（直至当前时间点）
                if dayLimit > currentTime.addingTimeInterval(AppConfig.shared.ongoingStayGracePeriod) {
                    if let gap = LocationManager.identifyGapStay(from: currentTime, to: dayLimit, rawPoints: rawPoints) {
                        // Use the same insertion/extension checks as interior gaps.
                        // The old GAP_STAY shortcut bypassed manual time boundaries.
                        gapsToInsert.append(gap)
                    }
                }
                return gapsToInsert
            }.value
            
            // 4. 回到主线程执行持久化
            if !gapsToInsert.isEmpty {
                let itemsToInsert = gapsToInsert
                await MainActor.run {
                    guard let context = self.modelContext else { return }
                    var insertedFootprints: [Footprint] = []
                    let transportDescriptor = FetchDescriptor<TransportRecord>(
                        predicate: #Predicate { $0.statusRaw != "ignored" && $0.startTime < endOfDay && $0.endTime >= startOfDay },
                        sortBy: [SortDescriptor(\.startTime)]
                    )
                    let transportRanges = ((try? context.fetch(transportDescriptor)) ?? []).map { ($0.startTime, $0.endTime) }
                    for gap in itemsToInsert {
                        let overlapsTransport = transportRanges.contains { range in
                            let overlapStart = max(range.0, gap.start)
                            let overlapEnd = min(range.1, gap.end)
                            return overlapEnd.timeIntervalSince(overlapStart) > 60
                        }
                        if overlapsTransport { continue }

                        if Footprint.extendActivityEditedStay(start: gap.start, end: gap.end, coordinate: gap.center, context: context) {
                            continue
                        }
                        let available = Footprint.automaticStayIntervals(start: gap.start, end: gap.end, context: context)
                        guard available.count == 1, available.first?.start == gap.start,
                              available.first?.end == gap.end else { continue }

                        let matchedPlace = self.matchedPlaceFor(coordinate: gap.center)
                        let candidate = CandidateFootprint(
                            startTime: gap.start,
                            endTime: gap.end,
                            centerCoordinate: gap.center,
                            duration: gap.duration,
                            rawLocations: []
                        )
                        let gapEnd = gap.end

                        var previousDescriptor = FetchDescriptor<Footprint>(
                            predicate: #Predicate {
                                $0.statusValue != "ignored" && $0.endTime > startOfDay && $0.endTime <= gapEnd
                            },
                            sortBy: [SortDescriptor(\.endTime, order: .reverse)]
                        )
                        previousDescriptor.fetchLimit = 1

                        if let lastFp = (try? context.fetch(previousDescriptor))?.first,
                           !transportRanges.contains(where: { range in
                               range.1 > lastFp.endTime && range.0 < gap.start
                           }),
                           self.shouldMergeExistingFootprint(lastFp, with: candidate, matchedPlace: matchedPlace) {
                            lastFp.endTime = max(lastFp.endTime, gap.end)

                            var mergedLocations = lastFp.footprintLocations
                            mergedLocations.append(contentsOf: gap.points)
                            lastFp.footprintLocations = mergedLocations

                            if lastFp.placeID == nil, let matchedPlace {
                                lastFp.placeID = matchedPlace.placeID
                            }
                            if !lastFp.isAddressEditedByHand, let matchedPlace {
                                lastFp.address = matchedPlace.name
                            }

                            insertedFootprints.append(lastFp)
                            continue
                        }

                        let newFp = Footprint(
                            date: Calendar.current.startOfDay(for: gap.start),
                            startTime: gap.start,
                            endTime: gap.end,
                            footprintLocations: gap.points,
                            locationHash: "GAP_STAY",
                            duration: gap.duration
                        )
                        context.insert(newFp)

                        if let mPlace = matchedPlace {
                            let pid = mPlace.placeID
                            newFp.placeID = pid
                            newFp.address = mPlace.name
                            
                            // --- 自动关联历史习惯 ---（history scan runs off main）
                            self.applyFrequentActivityType(to: newFp, placeID: pid, at: gap.start, context: context)
                        }
                        insertedFootprints.append(newFp)
                    }
                    // 后刷入数据库以获得正式 ID
                    try? context.save()

                    // 再触发分析
                    for fp in insertedFootprints {
                        self.analyzeFootprint(fp, context: context)
                    }

                    // 提醒小组件更新历史回填数据
                    Task { await WidgetDataSyncManager.shared.syncTodayOnly() }
                }
            }
        }
    }
    
    nonisolated private static func identifyGapStay(from start: Date, to end: Date, rawPoints: [CLLocation]) -> (start: Date, end: Date, center: CLLocationCoordinate2D, points: [CLLocationCoordinate2D], duration: TimeInterval)? {
        let gapPoints = TimelineBuilder.extractPoints(from: rawPoints, start: start, end: end)
        guard !gapPoints.isEmpty else { return nil }
        
        let duration = end.timeIntervalSince(start)
        let diameter = calculateMaxDiameter(gapPoints)
        
        if diameter < 150 && duration >= 120 {
            let avgLat = gapPoints.map { $0.coordinate.latitude }.reduce(0, +) / Double(gapPoints.count)
            let avgLon = gapPoints.map { $0.coordinate.longitude }.reduce(0, +) / Double(gapPoints.count)
            let center = CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon)
            
            return (start: start, end: end, center: center, points: gapPoints.map { $0.coordinate }, duration: duration)
        }
        return nil
    }
    
    nonisolated private static func calculateMaxDiameter(_ points: [CLLocation]) -> Double {
        guard points.count > 1 else { return 0 }
        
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

    // MARK: - Ignore Location Logic
    
    func ignoreLocation(for footprint: Footprint) {
        guard let context = modelContext else { return }
        
        // 1. 查找或创建地点
        let place: Place
        if let existingPlaceID = footprint.placeID,
           let existingPlace = allPlaces.first(where: { $0.placeID == existingPlaceID }) {
            place = existingPlace
        } else {
            // 创建一个新地点
            // 当用户忽略地点时，我们应该以“地址”作为地点的标识，而不应混入特定单次足迹的“标题”。
            // 忽略地点应针对坐标/地址，后续所有该地的记录都应被忽略。
            let name = (footprint.address ?? "未命名地点").isEmpty ? "已忽略地点" : (footprint.address ?? "已忽略地点")
            place = Place(
                name: name,
                coordinate: CLLocationCoordinate2D(latitude: footprint.latitude, longitude: footprint.longitude),
                radius: 100, // 默认 100m 忽略半径
                address: footprint.address,
                isUserDefined: false
            )
            place.isIgnored = true
            context.insert(place)
        }
        
        // 2. 标记为忽略
        place.isIgnored = true
        
        // 3. 立即将该地点及其周边的足迹全部忽略
        let placeID = place.placeID
        let center = CLLocation(latitude: place.latitude, longitude: place.longitude)
        let threshold = Double(place.radius) + 100.0
        
        func applyIgnore(to fp: Footprint) {
            if fp.placeID == placeID {
                fp.status = .ignored
            } else {
                let fpLoc = CLLocation(latitude: fp.latitude, longitude: fp.longitude)
                if fpLoc.distance(from: center) <= threshold {
                    fp.status = .ignored
                    fp.placeID = placeID
                }
            }
        }
        // The chosen footprint updates immediately; the full-history scan runs
        // on a background context after the place is committed.
        applyIgnore(to: footprint)
        try? context.save()

        let container = context.container
        Task { @MainActor in
            let changed = await Task.detached(priority: .userInitiated) { () -> Bool in
                let context = ModelContext(container)
                let descriptor = FetchDescriptor<Footprint>()
                guard let all = try? context.fetch(descriptor) else { return false }
                for fp in all {
                    if fp.placeID == placeID {
                        fp.status = .ignored
                    } else {
                        let fpLoc = CLLocation(latitude: fp.latitude, longitude: fp.longitude)
                        if fpLoc.distance(from: center) <= threshold {
                            fp.status = .ignored
                            fp.placeID = placeID
                        }
                    }
                }
                guard context.hasChanges else { return false }
                try? context.save()
                return true
            }.value
            if changed {
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
        }
    }
    
    /// 智能重构：仅删除受影响（包含被删时间戳）的交通记录，并重新填补空缺，不影响当天的其他足迹和交通。
    @MainActor
    func rebuildAffectedTimeline(for date: Date, deletedTimestamps: [Double]) {
        guard let context = modelContext, !deletedTimestamps.isEmpty else { return }

        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!

        Task {
            // 找出所有在范围内的 TransportRecord
            let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
                $0.startTime < endOfDay && $0.endTime > startOfDay
            })
            
            var anyDeleted = false
            if let tps = try? context.fetch(tpDesc) {
                for tp in tps where tp.manualTypeRaw == nil {
                    for ts in deletedTimestamps {
                        let pointDate = Date(timeIntervalSince1970: ts)
                        // 如果删除的原始点时间落在该交通段内
                        if pointDate >= tp.startTime && pointDate <= tp.endTime {
                            tp.statusRaw = "ignored"
                            anyDeleted = true
                            break
                        }
                    }
                }
            }
            
            if anyDeleted {
                try? context.save()
                
                // 仅填补被删除交通段产生的空白（同步当天的其余轨迹，并保留原有不变的）
                await PersistentTimelineBuilder.syncDay(date: date, in: context)
                
                await MainActor.run {
                    self.lastRawDataUpdateTrigger = Date()
                    NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
                    Task { await WidgetDataSyncManager.shared.syncTodayOnly() }
                }
            }
        }
    }

    /// 重置并重新生成指定日期的足迹数据
    @MainActor
    func resetData(for date: Date, allowingSparseRawPoints: Bool = false) {
        guard !isResettingData, let context = modelContext else { return }

        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)!

        resetDataError = nil
        resetDataConfirmationDate = nil
        isResettingData = true
        do {
            if context.hasChanges { try context.save() }
        } catch {
            isResettingData = false
            resetDataError = "无法保存当前修改，已停止重新生成。请稍后重试。"
            return
        }
        let container = context.container
        Task {
            // Validate on the same background context before deleting or clearing UI references.
            let resetIssue = await Task.detached(priority: .userInitiated) { () async -> (message: String, canProceed: Bool)? in
                let context = ModelContext(container)
                context.autosaveEnabled = false
                let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate {
                    $0.startTime < endOfDay && $0.endTime > startOfDay
                })
                let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate {
                    $0.startTime < endOfDay && $0.endTime > startOfDay
                })
                let insightDesc = FetchDescriptor<DailyInsight>(predicate: #Predicate { $0.date == startOfDay })

                // 同步清理当天的手动删除标记（与 resetToday() 保持一致）：否则用户此前手动
                // 删除过的交通段会一直残留在 TransportManualSelection 里，syncDay 重建时
                // 会把重叠的缺口当作"已排除"整段跳过，导致哪怕原始 GPS 点还在，重建出来
                // 也是空的——只清空了旧数据，看起来像是"重新生成"没有真正执行。
                let manualDesc = FetchDescriptor<TransportManualSelection>(predicate: #Predicate {
                    $0.startTime >= startOfDay && $0.startTime < endOfDay
                })
                do {
                    let fps = try context.fetch(fpDesc)
                    let tps = try context.fetch(tpDesc)
                    let insights = try context.fetch(insightDesc)
                    let manuals = try context.fetch(manualDesc)
                    if !allowingSparseRawPoints,
                       let warning = PersistentTimelineBuilder.rebuildWarning(for: date) {
                        return (warning, true)
                    }
                    await MainActor.run {
                        TimelineBuilder.timelineCache.removeValue(forKey: startOfDay)
                        NotificationCenter.default.post(
                            name: NSNotification.Name("FootprintDataWillReset"), object: nil,
                            userInfo: ["date": startOfDay]
                        )
                        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                    }
                    for fp in fps { context.delete(fp) }
                    for tp in tps { context.delete(tp) }
                    for insight in insights { context.delete(insight) }
                    for manual in manuals { context.delete(manual) }
                    try context.save()
                    return nil
                } catch {
                    context.rollback()
                    return ("无法读取或保存本日数据，已停止重新生成。已有数据未改动，请稍后重试。", false)
                }
            }.value
            if let resetIssue {
                self.resetDataError = resetIssue.message
                self.resetDataConfirmationDate = resetIssue.canProceed ? startOfDay : nil
                self.isResettingData = false
                return
            }

            // 2. 调用新引擎重新构建
            // syncDay 内部有防重入锁：如果这一天恰好被别的触发源（例如实时定位
            // 处理、午夜跨天刷新）同时同步，这次调用会被直接跳过并返回 false，
            // 真正的重建其实发生在那个没被我们等待的并发调用里。如果只 await
            // 一次就收工，loading 提示会在数据其实还没重建完时提前消失。这里
            // 循环重试，直到确认这次调用真的执行了同步（或等待超时）为止。
            var didSync = await PersistentTimelineBuilder.syncDay(date: date, in: context)
            var retriesRemaining = 20
            while !didSync && retriesRemaining > 0 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                didSync = await PersistentTimelineBuilder.syncDay(date: date, in: context)
                retriesRemaining -= 1
            }

            await MainActor.run {
                self.isResettingData = false
                // 显式触动 UI 刷新，重置是用户主动发起的，安全可控
                self.lastRawDataUpdateTrigger = Date()
                // 核心修复：必须直接发这个通知——否则界面刷新只能依赖
                // NSPersistentStoreRemoteChange 那条被 debounce 了5秒的备用通道
                // （见 startObservingRemoteChanges 附近），导致提示已经消失、
                // 但时间线还要再等3-5秒才刷新出新内容。resetToday()/
                // rebuildAffectedTimeline() 都会发这个通知，这里之前漏掉了。
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)

                // 提醒小组件重置数据
                Task { await WidgetDataSyncManager.shared.syncTodayOnly() }
            }
        }
    }

    
    // --- 附近地点建议逻辑 ---
    
    // 每次建议查询会并发发出 8~9 个 MKLocalSearch，Apple 限制每 60 秒 50 次。
    // 按坐标（约 11 米精度）缓存结果，避免重复打开菜单时再次触发整批请求。
    @ObservationIgnored private var nearbySuggestionCache: [String: (date: Date, results: [LocationSuggestion])] = [:]
    private let nearbySuggestionCacheLifetime: TimeInterval = 600

    /// 获取当前坐标附近的建议地点（包含已保存地点和 POI）
    func fetchNearbySuggestions(at coordinate: CLLocationCoordinate2D) async -> [LocationSuggestion] {
        let key = String(format: "%.4f,%.4f", coordinate.latitude, coordinate.longitude)
        if let cached = nearbySuggestionCache[key],
           Date().timeIntervalSince(cached.date) < nearbySuggestionCacheLifetime {
            return cached.results
        }
        let results = await loadNearbySuggestions(at: coordinate)
        if !results.isEmpty {
            nearbySuggestionCache[key] = (Date(), results)
        }
        return results
    }

    private func loadNearbySuggestions(at coordinate: CLLocationCoordinate2D) async -> [LocationSuggestion] {
        let center = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var allFound: [LocationSuggestion] = []
        
        // 1. 获取已保存的附近地点 (1.5km内)
        // Distance filtering runs off main on a value snapshot of the places.
        let placeSnapshot = allPlaces.map {
            (name: $0.name, coordinate: $0.coordinate, placeID: $0.placeID, category: $0.category)
        }
        let saved = await Task.detached(priority: .userInitiated) { () -> [LocationSuggestion] in
            placeSnapshot.compactMap { place -> (LocationSuggestion, Double)? in
                let loc = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
                let dist = center.distance(from: loc)
                guard dist < 1500 else { return nil }
                return (LocationSuggestion(
                    id: UUID(),
                    name: place.name,
                    address: place.name,
                    coordinate: place.coordinate,
                    isExistingPlace: true,
                    placeID: place.placeID,
                    category: place.category
                ), dist)
            }.map { $0.0 }
        }.value
        allFound.append(contentsOf: saved)
        
        // 2. 先进行反地理编码，获取当前所在的街道、区域和地标潜力名
        let geocoder = CLGeocoder()
        let placemarks = try? await geocoder.reverseGeocodeLocation(center)
        let firstMark = placemarks?.first
        
        let street = firstMark?.thoroughfare
        let subLocality = firstMark?.subLocality
        let nameMark = firstMark?.name
        
        // 3. 优化分级搜索 (降低 API 并发，提高响应速度与电池效能)
        // A. 系统级基础探测
        async let poisFromPOI = performPOIRequest(at: coordinate, radius: 1000)
        async let poisFromGeneral = performNaturalLanguageSearch(at: coordinate, query: "附近 周边 地点", radius: 1000)
        
        // B. 日常大型设施与社区公共空间。刻意不以奶茶、咖啡、便利店等
        // 小商户作为候选主力，避免自动地点列表看起来像沿街店铺清单。
        async let poisFromLife = performNaturalLanguageSearch(at: coordinate, query: "大厦 写字楼 中心 商务 SOHO CBD 国际中心 园区 社区 市民中心 政务服务 图书馆 文化宫 菜市场 农贸市场 超市 百货", radius: 2000)
        
        // C. 文体、商业与公共空间 (综合商场、剧院、体育、公园、城市空间 - 半径 2.5km)
        async let poisFromVenuesPublic = performNaturalLanguageSearch(at: coordinate, query: "商场 购物中心 商业中心 城市广场 百货 奥特莱斯 万象城 大悦城 恒隆 公园 游乐场 广场 园 林 绿地 湖 岛 湾 滩 漫步道 步道 骑行 体育馆 运动场 网球馆 游泳馆 场馆 剧院 剧场 电影院 影城 音乐厅 艺术中心 展览馆 美术馆 科技馆", radius: 2500)
        
        // D. 宏大地标、交通、医疗、教育和文旅 (半径 5km)
        async let poisFromLandmarksLandscale = performNaturalLanguageSearch(at: coordinate, query: "机场 航站楼 车站 火车站 高铁站 地铁站 客运站 交通枢纽 总站 码头 港 医院 医学中心 妇幼 保健院 急救中心 大学 学院 学校 校区 图书馆 博物馆 文化馆 景区 景点 故居 寺 庙 遗址 古镇 纪念碑 雕像 祠 宫 塔", radius: 5000)
        
        // E. 区域 AOI 定向深挖 (针对反地理编码结果进行精准确认)
        async let poisFromAOITask: [LocationSuggestion] = {
            guard let aois = firstMark?.areasOfInterest, !aois.isEmpty else { return [] }
            var results: [LocationSuggestion] = []
            for aoi in aois {
                let aoiResults = await performNaturalLanguageSearch(at: coordinate, query: aoi, radius: 1500)
                results.append(contentsOf: aoiResults)
            }
            return results
        }()
        
        // F. 基础地址辅助搜索 (街道、具体名称、区县)
        async let poisFromStreet = street != nil ? performNaturalLanguageSearch(at: coordinate, query: street!, radius: 1000) : []
        async let poisFromName = (nameMark != nil && nameMark != street) ? performNaturalLanguageSearch(at: coordinate, query: nameMark!, radius: 1000) : []
        async let poisFromDistrict = subLocality != nil ? performNaturalLanguageSearch(at: coordinate, query: subLocality!, radius: 1500) : []

        // 4. 合并所有结果
        allFound.append(contentsOf: await poisFromPOI)
        allFound.append(contentsOf: await poisFromGeneral)
        allFound.append(contentsOf: await poisFromStreet)
        allFound.append(contentsOf: await poisFromName)
        allFound.append(contentsOf: await poisFromDistrict)
        allFound.append(contentsOf: await poisFromLife)
        allFound.append(contentsOf: await poisFromVenuesPublic)
        allFound.append(contentsOf: await poisFromLandmarksLandscale)
        allFound.append(contentsOf: await poisFromAOITask)
        
        // 补充反向地理编码自身带有的 AOI (直接对应的地标)
        if let aois = firstMark?.areasOfInterest {
            for aoi in aois {
                allFound.append(LocationSuggestion(
                    id: UUID(),
                    name: aoi,
                    address: (firstMark?.thoroughfare ?? firstMark?.subLocality) ?? "",
                    coordinate: coordinate,
                    isExistingPlace: false,
                    placeID: nil
                ))
            }
        }
        
        // 5. 兜底添加当前位置的具体地名/门牌号
        if let name = firstMark?.name, !name.isEmpty, !allFound.contains(where: { $0.name == name }) {
            allFound.append(LocationSuggestion(
                id: UUID(),
                name: name,
                address: firstMark?.thoroughfare ?? firstMark?.subLocality ?? "",
                coordinate: coordinate,
                isExistingPlace: false,
                placeID: nil
            ))
        }
        

        
        // 5. 去重、质量分层后按距离排序。大型公共设施、综合商业体和
        // 用户保存地点优先；沿街小店仅在附近没有更合适地点时才补充。
        var seenNames = Set<String>()
        var unique: [LocationSuggestion] = []
        for suggestion in allFound {
            let key = suggestion.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, !seenNames.contains(key) else { continue }
            seenNames.insert(key)
            unique.append(suggestion)
        }

        func distance(to suggestion: LocationSuggestion) -> CLLocationDistance {
            center.distance(from: CLLocation(latitude: suggestion.coordinate.latitude, longitude: suggestion.coordinate.longitude))
        }
        func sortByDistance(_ suggestions: [LocationSuggestion]) -> [LocationSuggestion] {
            suggestions.sorted {
                let firstDistance = distance(to: $0)
                let secondDistance = distance(to: $1)
                if abs(firstDistance - secondDistance) > 1 { return firstDistance < secondDistance }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }

        let meaningfulPlaces = sortByDistance(unique.filter { nearbySuggestionQuality($0) >= 0 })
        let smallBusinessFallback = sortByDistance(unique.filter { nearbySuggestionQuality($0) < 0 })
        return Array((meaningfulPlaces + smallBusinessFallback).prefix(25))
    }

    /// Positive/neutral candidates are useful for an automatic footprint
    /// title. Negative candidates are ordinary small storefronts and are only
    /// retained as a fallback when a neighbourhood has little else to offer.
    private func nearbySuggestionQuality(_ suggestion: LocationSuggestion) -> Int {
        if suggestion.isExistingPlace { return 3 }
        let name = suggestion.name.lowercased()
        let category = suggestion.category?.lowercased() ?? ""

        let smallBusinessTerms = ["便利店", "小卖部", "烟酒", "美发", "美容", "美甲", "洗车", "快递", "菜鸟", "维修", "彩票", "五金", "水果店", "服装店", "眼镜店", "打印", "复印", "奶茶", "咖啡", "茶饮", "小吃", "烧烤", "面馆"]
        if smallBusinessTerms.contains(where: { name.contains($0) }) { return -1 }

        let majorVenueTerms = ["购物中心", "商业中心", "商场", "百货", "奥特莱斯", "广场", "医院", "医学中心", "保健院", "大学", "学院", "校区", "机场", "航站楼", "火车站", "高铁站", "地铁站", "客运站", "交通枢纽", "码头", "公园", "景区", "博物馆", "美术馆", "图书馆", "文化馆", "艺术中心", "剧院", "体育馆", "体育场", "游泳馆", "科技馆", "市民中心", "政务服务", "社区", "园区", "写字楼"]
        if majorVenueTerms.contains(where: { name.contains($0) }) { return 2 }

        let majorCategories = ["airport", "amusementpark", "beach", "campground", "hospital", "library", "marina", "museum", "nationalpark", "park", "publictransport", "school", "stadium", "theater", "university", "zoo"]
        if majorCategories.contains(where: { category.contains($0) }) { return 2 }

        if category.contains("shopping") || category.contains("store") { return 1 }
        return 0
    }
    
    private func performPOIRequest(at coordinate: CLLocationCoordinate2D, radius: Double) async -> [LocationSuggestion] {
        let req = MKLocalPointsOfInterestRequest(center: coordinate, radius: radius)
        let search = MKLocalSearch(request: req)
        guard let response = try? await search.start() else { return [] }
        return response.mapItems.map { item in
            LocationSuggestion(
                id: UUID(), 
                name: item.name ?? "未知地点", 
                address: item.placemark.title ?? "", 
                coordinate: item.placemark.coordinate, 
                isExistingPlace: false, 
                placeID: nil,
                category: item.pointOfInterestCategory?.rawValue
            )
        }
    }
    
    private func performNaturalLanguageSearch(at coordinate: CLLocationCoordinate2D, query: String, radius: Double) async -> [LocationSuggestion] {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        req.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: radius, longitudinalMeters: radius)
        let search = MKLocalSearch(request: req)
        guard let response = try? await search.start() else { return [] }
        return response.mapItems.map { item in
            LocationSuggestion(
                id: UUID(), 
                name: item.name ?? "未知地点", 
                address: item.placemark.title ?? "", 
                coordinate: item.placemark.coordinate, 
                isExistingPlace: false, 
                placeID: nil,
                category: item.pointOfInterestCategory?.rawValue
            )
        }
    }
    
    /// 用户选择建议地点后的处理
    func selectSuggestion(_ suggestion: LocationSuggestion, forOngoing: Bool, footprint: Footprint? = nil, isDraft: Bool = false) {
        // Import-preview candidates are disposable. Do not create or modify a
        // persistent Place while editing one; only carry the chosen display
        // value into the draft, which is inserted solely by the Import button.
        if isDraft, !forOngoing, let fp = footprint {
            fp.address = suggestion.name
            fp.placeID = suggestion.placeID
            fp.isAddressEditedByHand = true
            return
        }

        let targetPlace = updateOrCreatePlaceAsPriority(suggestion)
        
        // 如果是“重要地点”（用户定义），展示地址而非名称（因为名称会在标签/标题里展示）
        // 如果是普通的 POI点位，则依然展示名称
        let displayValue = (targetPlace.isUserDefined && !(targetPlace.address ?? "").isEmpty) ? (targetPlace.address ?? suggestion.name) : suggestion.name
        
        if forOngoing {
            self.ongoingPlaceOverrideID = targetPlace.placeID
            self.ongoingPlaceOverrideAddress = displayValue
            self.currentAddress = displayValue
            ongoingTitle = displayValue
            saveOngoingTitle()
            triggerNotificationSummaryRefresh()
            if let loc = lastLocation ?? potentialStopStartLocation {
                analyzeOngoingStay(at: loc)
            }
        } else if let fp = footprint {
            // A non-manual activity (or no activity at all) belongs to the
            // previous automatic place match.  Once the user picks a different
            // place, resolve it again using the new place's history.  A manual,
            // non-empty activity is an explicit user choice and must survive a
            // place correction.
            let shouldRematchActivity = fp.activityTypeValue == nil || fp.status != .manual

            if !isDraft {
                if let context = modelContext {
                    // 确保足迹已受管理 (针对 GAP_STAY 产生的幻影足迹)
                    if fp.modelContext == nil {
                        context.insert(fp)
                        if fp.locationHash == "GAP_STAY" {
                            fp.locationHash = "MANUAL_STAY"
                        }
                    }
                }
            }
            
            fp.address = suggestion.name
            fp.placeID = targetPlace.placeID
            fp.isAddressEditedByHand = true

            if shouldRematchActivity, let context = modelContext {
                applyFrequentActivityType(
                    to: fp,
                    placeID: targetPlace.placeID,
                    at: fp.startTime,
                    context: context
                )
            }
            
            if !isDraft {
                if let context = modelContext {
                    // 重新分析足迹内容
                    analyzeFootprint(fp, context: context)
                }
            }
        }
        
        if !isDraft {
            try? modelContext?.save()
        }
    }

    private func clearOngoingPlaceOverride() {
        ongoingPlaceOverrideID = nil
        ongoingPlaceOverrideAddress = nil
    }
    
    @discardableResult
    private func updateOrCreatePlaceAsPriority(_ suggestion: LocationSuggestion) -> Place {
        // 先重置该区域其他地点的优先状态
        let center = CLLocation(latitude: suggestion.coordinate.latitude, longitude: suggestion.coordinate.longitude)
        for p in allPlaces {
            let pLoc = CLLocation(latitude: p.latitude, longitude: p.longitude)
            if pLoc.distance(from: center) < 200 {
                p.isPriority = false
            }
        }
        
        if let pid = suggestion.placeID, let existing = allPlaces.first(where: { $0.placeID == pid }) {
            existing.isPriority = true
            return existing
        } else if let existing = allPlaces.first(where: { $0.name == suggestion.name }) {
            existing.isPriority = true
            return existing
        } else {
            let newPlace = Place(
                name: suggestion.name,
                coordinate: suggestion.coordinate,
                radius: 100,
                address: suggestion.address,
                isUserDefined: false,
                category: suggestion.category
            )
            newPlace.isPriority = true
            modelContext?.insert(newPlace)
            allPlaces.append(newPlace)
            return newPlace
        }
    }
    
}

// MARK: - 坐标系转换扩展 (WGS-84 -> GCJ-02)
extension CLLocation {
    /// Invert the existing map transform for system APIs. Call off main.
    /// The fixed iterations are numerical refinement, not a business threshold.
    nonisolated var wgs84FromGCJ02: CLLocation {
        var estimate = coordinate
        for _ in 0..<6 {
            let mapped = CLLocation(latitude: estimate.latitude, longitude: estimate.longitude).gcj02.coordinate
            estimate.latitude += coordinate.latitude - mapped.latitude
            estimate.longitude += coordinate.longitude - mapped.longitude
        }
        return CLLocation(
            coordinate: estimate, altitude: altitude,
            horizontalAccuracy: horizontalAccuracy, verticalAccuracy: verticalAccuracy,
            course: course, speed: speed, timestamp: timestamp
        )
    }

    nonisolated var gcj02: CLLocation {
        let a = 6378245.0
        let ee = 0.00669342162296594323
        
        func transformLat(_ x: Double, _ y: Double) -> Double {
            var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
            ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
            ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
            ret += (160.0 * sin(y / 12.0 * .pi) + 320 * sin(y * .pi / 30.0)) * 2.0 / 3.0
            return ret
        }
        
        func transformLon(_ x: Double, _ y: Double) -> Double {
            var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
            ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
            ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
            ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
            return ret
        }

        let coord = self.coordinate
        if coord.longitude < 72.004 || coord.longitude > 137.8347 || coord.latitude < 0.8293 || coord.latitude > 55.8271 {
            return self
        }
        
        var dLat = transformLat(coord.longitude - 105.0, coord.latitude - 35.0)
        var dLon = transformLon(coord.longitude - 105.0, coord.latitude - 35.0)
        let radLat = coord.latitude / 180.0 * .pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)
        
        return CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: coord.latitude + dLat, longitude: coord.longitude + dLon),
            altitude: self.altitude,
            horizontalAccuracy: self.horizontalAccuracy,
            verticalAccuracy: self.verticalAccuracy,
            course: self.course,
            speed: self.speed,
            timestamp: self.timestamp
        )
    }
}

extension TimeInterval {
    var formattedStayDuration: String {
        let totalMinutes = Int(self / 60)
        
        if totalMinutes >= 1440 {
            let days = totalMinutes / 1440
            let hours = (totalMinutes % 1440) / 60
            
            var components: [String] = ["\(days) 天"]
            if hours > 0 {
                components.append("\(hours) 小时")
            }
            return components.joined(separator: " ")
        } else if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            if minutes > 0 {
                return "\(hours) 小时 \(minutes) 分钟"
            } else {
                return "\(hours) 小时"
            }
        } else {
            return "\(max(1, totalMinutes)) 分钟"
        }
    }
}

#if canImport(ActivityKit)
import ActivityKit
import SwiftData

enum CurrentLiveActivitySettings {
    static let enabledKey = "isCurrentLiveActivityEnabled"
    static let footprintEnabledKey = "isFootprintLiveActivityEnabled"
    static let transportEnabledKey = "isTransportLiveActivityEnabled"
    static let tripProgressEnabledKey = "isTripProgressLiveActivityEnabled"

    static var isEnabled: Bool {
        enabled(forKey: enabledKey)
    }

    static var isTripProgressEnabled: Bool {
        isEnabled && enabled(forKey: tripProgressEnabledKey)
    }

    static func isEnabled(for kind: CurrentTrackingActivityKind) -> Bool {
        guard isEnabled else { return false }
        switch kind {
        case .footprint:
            return enabled(forKey: footprintEnabledKey)
        case .transport:
            return enabled(forKey: transportEnabledKey)
        }
    }

    private static func enabled(forKey key: String) -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
}

@available(iOS 16.1, *)
@MainActor
final class CurrentLiveActivityManager {
    static let shared = CurrentLiveActivityManager()
    private static let layoutSessionPrefix = "current-layout-v3-"
    private static let recoveryEpisodeKey = "currentLiveActivityRecoveryEpisode"
    struct RecoveryNotificationState {
        var submittedEpisode: String?
        private(set) var pendingEpisode: String?
        private var lastAttemptEpisode: String?
        private var lastAttemptAt = Date.distantPast

        init(submittedEpisode: String? = nil) {
            self.submittedEpisode = submittedEpisode
        }

        mutating func begin(_ episode: String, now: Date = Date()) -> Bool {
            guard pendingEpisode == nil, submittedEpisode != episode else { return false }
            if lastAttemptEpisode == episode,
               now.timeIntervalSince(lastAttemptAt) < AppConfig.shared.liveActivityRecoveryRetryInterval {
                return false
            }
            lastAttemptEpisode = episode
            lastAttemptAt = now
            pendingEpisode = episode
            return true
        }

        mutating func complete(_ episode: String, submitted: Bool) {
            guard pendingEpisode == episode else { return }
            pendingEpisode = nil
            if submitted { submittedEpisode = episode }
        }
    }

    private var recoveryNotificationState = RecoveryNotificationState(
        submittedEpisode: UserDefaults.standard.string(forKey: CurrentLiveActivityManager.recoveryEpisodeKey)
    )

    private struct TodaySummary: Sendable {
        var placeKeys: Set<String>
        let distance: Double
    }

    private var currentActivity: Activity<CurrentTrackingActivityAttributes>?
    private var lastState: CurrentTrackingActivityAttributes.ContentState?
    private var lastMapLocation: CLLocation?
    private var lastMapUpdate = Date.distantPast
    private var mapRevision = 0
    private var lastPhotoSignature: String?
    private var photoRevision = 0
    private var isReconciling = false
    private var pendingUpdate: (location: CLLocation, modelContext: ModelContext?, forceContentUpdate: Bool)?
    private var lifecycleRevision = 0
    private var assetUpdateTask: Task<Void, Never>?
    private var assetBackgroundTask = UIBackgroundTaskIdentifier.invalid
    private var assetUpdateKey: String?
    private var assetUpdateGeneration = 0
    private var completedAssets: (key: String, state: CurrentTrackingActivityAttributes.ContentState)?
    private var provisionalTransportStartedAt: Date?
    private var provisionalTransportStartLocation: String?

    private init() {}

    private var isEnabled: Bool {
        CurrentLiveActivitySettings.isEnabled
    }

    func updateLiveActivity(
        location: CLLocation,
        modelContext: ModelContext?,
        forceContentUpdate: Bool = false
    ) {
        // A location/region callback can wake the app only briefly. Keep that
        // window alive until ActivityKit has received the state transition.
        let backgroundTask = UIApplication.shared.applicationState == .active
            ? UIBackgroundTaskIdentifier.invalid
            : UIApplication.shared.beginBackgroundTask(
                withName: "CurrentLiveActivityUpdate",
                expirationHandler: nil
            )
        Task { @MainActor in
            await enqueueUpdate(
                location: location,
                modelContext: modelContext,
                forceContentUpdate: forceContentUpdate
            )
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
        }
    }

    func stop() {
        Task { @MainActor in
            lifecycleRevision += 1
            pendingUpdate = nil
            await endAll()
        }
    }

    func notifyIfMissingForConfirmedMovement() {
        notifyIfMissingForCurrentState()
    }

    nonisolated static func recoveryEpisode(kind: CurrentTrackingActivityKind, startedAt: Date) -> String {
        "\(kind.rawValue):\(startedAt.timeIntervalSince1970)"
    }

    /// Both the confirmed-departure callback and normal reconciliation use one
    /// recovery path. A previously published kind does not prove that an
    /// activity is still visible, or that a notification was ever submitted.
    private func notifyIfMissingForCurrentState() {
        let manager = LocationManager.shared
        guard manager.isTracking,
              UIApplication.shared.applicationState == .background,
              let startedAt = manager.currentStatusStartedAt else { return }
        let kind: CurrentTrackingActivityKind = manager.isCurrentlyMoving ? .transport : .footprint
        guard CurrentLiveActivitySettings.isEnabled(for: kind) else { return }
        let canDisplayActivities = ActivityAuthorizationInfo().areActivitiesEnabled
        let hasDisplayableActivity = canDisplayActivities
            && Activity<CurrentTrackingActivityAttributes>.activities.contains {
                $0.attributes.sessionID.hasPrefix(Self.layoutSessionPrefix)
                    && ($0.activityState == .active || $0.activityState == .stale)
            }
        guard !hasDisplayableActivity else { return }
        let episode = Self.recoveryEpisode(kind: kind, startedAt: startedAt)
        guard recoveryNotificationState.begin(episode) else { return }
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "LiveActivityRecoveryNotification", expirationHandler: nil)
        NotificationManager.shared.sendLiveActivityRecoveryNotification(isMoving: kind == .transport) { [weak self] submitted in
            Task { @MainActor in
                if submitted {
                    UserDefaults.standard.set(episode, forKey: Self.recoveryEpisodeKey)
                }
                self?.recoveryNotificationState.complete(episode, submitted: submitted)
                if backgroundTask != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                }
            }
        }
    }

    private func enqueueUpdate(
        location: CLLocation,
        modelContext: ModelContext?,
        forceContentUpdate: Bool
    ) async {
        if let pendingUpdate {
            self.pendingUpdate = (
                location,
                modelContext,
                pendingUpdate.forceContentUpdate || forceContentUpdate
            )
        } else {
            pendingUpdate = (location, modelContext, forceContentUpdate)
        }
        guard !isReconciling else { return }

        isReconciling = true
        defer { isReconciling = false }
        while let update = pendingUpdate {
            pendingUpdate = nil
            let revision = lifecycleRevision
            await reconcile(
                location: update.location,
                modelContext: update.modelContext,
                forceContentUpdate: update.forceContentUpdate,
                lifecycleRevision: revision
            )
        }
    }

    private func reconcile(
        location: CLLocation,
        modelContext: ModelContext?,
        forceContentUpdate: Bool,
        lifecycleRevision expectedLifecycleRevision: Int
    ) async {
        guard isEnabled, LocationManager.shared.isTracking else {
            await endAll()
            return
        }

        let activeActivities = Activity<CurrentTrackingActivityAttributes>.activities
        let activitiesAuthorized = ActivityAuthorizationInfo().areActivitiesEnabled
        let compatibleActivity = activeActivities.first {
            activitiesAuthorized
                && $0.attributes.sessionID.hasPrefix(Self.layoutSessionPrefix)
                && ($0.activityState == .active || $0.activityState == .stale)
        }

        // A location event commonly relaunches the app in the background before
        // SwiftData has opened. Detecting a confirmed moving/stationary transition
        // does not need the database, so notify before the model-context guard.
        // Otherwise the exact case this fallback is meant for returns early and
        // never tells the user that the missing Live Activity needs reopening.
        if compatibleActivity == nil, UIApplication.shared.applicationState == .background {
            let manager = LocationManager.shared
            let currentKind: CurrentTrackingActivityKind = manager.isCurrentlyMoving
                ? .transport
                : .footprint
            guard CurrentLiveActivitySettings.isEnabled(for: currentKind) else {
                await endAll()
                return
            }
            notifyIfMissingForCurrentState()
            for activity in activeActivities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            currentActivity = nil
            print("[CurrentLiveActivity] no active activity in background; recovery notification handled")
            return
        }

        guard activitiesAuthorized else {
            await endAll()
            return
        }
        // A location event can relaunch the app in the background before
        // SwiftData has finished opening. That is not an instruction to end a
        // valid Live Activity: once ended, ActivityKit won't let this ordinary
        // background wake recreate it. Keep it alive and retry when the app root
        // binds the context.
        guard let context = modelContext else {
            print("[CurrentLiveActivity] waiting for model context; preserving active activity")
            return
        }
        guard let resolved = await resolveState(location: location, context: context) else {
            // Recognition briefly has no persisted model while a departure is
            // being rebuilt. Keep the current activity alive; an explicit stop,
            // disabled setting, or the next resolved state owns termination.
            print("[CurrentLiveActivity] waiting for recognized current state")
            return
        }
        guard CurrentLiveActivitySettings.isEnabled(for: resolved.state.kind) else {
            await endAll()
            return
        }

        // ActivityKit is the source of truth. A retained Activity instance can
        // already be ended/dismissed by the system; reusing it makes updates
        // silently target an object that is no longer visible.
        var existingActivity = compatibleActivity
        currentActivity = existingActivity
        if let activity = existingActivity,
           !activity.attributes.sessionID.hasPrefix(Self.layoutSessionPrefix) {
            await activity.end(nil, dismissalPolicy: .immediate)
            currentActivity = nil
            existingActivity = nil
            lastState = nil
            lastMapLocation = nil
            lastMapUpdate = .distantPast
            lastPhotoSignature = nil
            mapRevision = 0
            photoRevision = 0
        }
        for duplicate in activeActivities where duplicate.id != existingActivity?.id {
            await duplicate.end(nil, dismissalPolicy: .immediate)
        }
        let sessionID = existingActivity?.attributes.sessionID
            ?? Self.layoutSessionPrefix + UUID().uuidString
        let hadExistingActivity = existingActivity != nil
        // After a background relaunch this manager has no in-memory cache, but
        // ActivityKit still owns the last published content. Preserve its asset
        // revisions instead of briefly replacing the visible map with revision 0.
        let previousState = lastState ?? existingActivity?.content.state
        var state = resolved.state
        let assetKey = sessionID + "|" + state.recordID
        if let assetUpdateKey, assetUpdateKey != assetKey {
            cancelAssetUpdate()
        }
        // Stationary coordinates, place text, and metrics can remain byte-for-byte
        // identical for hours. Make the state advance every five minutes so a
        // background Core Location callback cannot be discarded by the equality
        // guard below. Moving content already changes continuously, but a one-
        // minute bucket also provides a deterministic fallback there.
        let durationRefreshInterval: TimeInterval = state.kind == .transport ? 60 : 5 * 60
        state.durationUpdateBucket = Int(Date().timeIntervalSince1970 / durationRefreshInterval)

        // Publish the new coordinates/text/metrics before doing any MapKit or
        // Photos work. Snapshot generation can outlive the short background
        // execution window; previously that meant the ActivityKit update was
        // never reached even though a fresh location had already arrived.
        state.mapRevision = previousState?.mapRevision ?? mapRevision
        state.photoRevision = previousState?.photoRevision ?? photoRevision
        state.photoCount = previousState?.photoCount ?? resolved.photoAssetIDs.count
        state.photoThumbnailCount = previousState?.photoThumbnailCount ?? 0
        if let completedAssets, completedAssets.key == assetKey {
            state.mapRevision = completedAssets.state.mapRevision
            state.photoRevision = completedAssets.state.photoRevision
            state.photoCount = completedAssets.state.photoCount
            state.photoThumbnailCount = completedAssets.state.photoThumbnailCount
        }
        guard expectedLifecycleRevision == lifecycleRevision,
              isEnabled,
              LocationManager.shared.isTracking else { return }
        let immediateContent = ActivityContent(state: state, staleDate: nil)
        if let activity = existingActivity {
            currentActivity = activity
            if forceContentUpdate || state != previousState {
                print("[CurrentLiveActivity] publishing update: kind=\(state.kind.rawValue), forced=\(forceContentUpdate), changed=\(state != previousState)")
                await activity.update(immediateContent)
            }
        } else {
            do {
                let activity = try Activity.request(
                    attributes: CurrentTrackingActivityAttributes(sessionID: sessionID),
                    content: immediateContent,
                    pushType: nil
                )
                currentActivity = activity
                existingActivity = activity
            } catch {
                print("[CurrentLiveActivity] request failed: \(error)")
                // State/assets resolution can cross the foreground -> background
                // boundary. Use the same recovery path if creation lost that race.
                notifyIfMissingForCurrentState()
                return
            }
        }
        lastState = state

        let movedEnough = lastMapLocation.map { location.distance(from: $0) >= 100 } ?? true
        let needsMap = !hadExistingActivity
            || previousState?.recordID != state.recordID
            || Date().timeIntervalSince(lastMapUpdate) >= 60
            || movedEnough

        let photoSignature = ([state.kind.rawValue, state.recordID] + resolved.photoAssetIDs)
            .joined(separator: "|")
        guard assetUpdateTask == nil,
              needsMap || photoSignature != lastPhotoSignature else { return }
        assetUpdateGeneration += 1
        let generation = assetUpdateGeneration
        assetUpdateKey = assetKey
        // The state queue's background assertion ends after ActivityKit has
        // received the text. Rendering needs its own lifetime, including when
        // the user locks the phone immediately after this job starts.
        assetBackgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "CurrentLiveActivityAssets"
        ) { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.assetUpdateGeneration else { return }
                self.cancelAssetUpdate()
            }
        }
        // End the state-update queue here. MapKit/Photos can remain suspended
        // during background execution and must never hold the next departure
        // or arrival behind their continuations.
        assetUpdateTask = Task { @MainActor [weak self] in
            await self?.refreshAssets(
                sessionID: sessionID,
                assetKey: assetKey,
                generation: generation,
                state: state,
                location: location,
                route: resolved.route,
                photoAssetIDs: resolved.photoAssetIDs,
                photoSignature: photoSignature,
                needsMap: needsMap
            )
        }
    }

    @MainActor
    private func refreshAssets(
        sessionID: String,
        assetKey: String,
        generation: Int,
        state initialState: CurrentTrackingActivityAttributes.ContentState,
        location: CLLocation,
        route: [CodableCoordinate],
        photoAssetIDs: [String],
        photoSignature: String,
        needsMap: Bool
    ) async {
        guard !Task.isCancelled, generation == assetUpdateGeneration else { return }
        defer {
            if generation == assetUpdateGeneration {
                assetUpdateTask = nil
                endAssetBackgroundTask()
            }
        }
        var state = initialState
        if needsMap {
            mapRevision += 1
            let revision = mapRevision
            let didWriteMap = await WidgetDataSyncManager.shared.writeCurrentActivityMapSnapshots(
                sessionID: sessionID,
                revision: revision,
                kind: state.kind,
                coordinate: location.coordinate,
                routeCoordinates: route,
                retainingRevision: initialState.mapRevision
            )
            guard !Task.isCancelled, generation == assetUpdateGeneration else { return }
            if didWriteMap {
                state.mapRevision = revision
                lastMapLocation = location
                lastMapUpdate = Date()
                // A slow Photos/iCloud request must not hold a finished map.
                publishReadyAssets(state, sessionID: sessionID, assetKey: assetKey)
            }
        }

        if photoSignature != lastPhotoSignature {
            photoRevision += 1
            state.photoRevision = photoRevision
            state.photoCount = photoAssetIDs.count
            state.photoThumbnailCount = await WidgetDataSyncManager.shared.writeCurrentActivityPhotoThumbnails(
                sessionID: sessionID,
                revision: photoRevision,
                assetIDs: photoAssetIDs
            )
            guard !Task.isCancelled, generation == assetUpdateGeneration else { return }
            lastPhotoSignature = photoSignature
        }

        guard !Task.isCancelled, generation == assetUpdateGeneration else { return }
        publishReadyAssets(state, sessionID: sessionID, assetKey: assetKey)
    }

    private func publishReadyAssets(
        _ state: CurrentTrackingActivityAttributes.ContentState,
        sessionID: String,
        assetKey: String
    ) {
        guard
              currentActivity?.attributes.sessionID == sessionID,
              let latestState = lastState, latestState.recordID == state.recordID else { return }
        completedAssets = (assetKey, state)
        // Re-enter the same state queue with the current location and current
        // recognition. Never publish the old state captured before rendering.
        if state.mapRevision != latestState.mapRevision
            || state.photoRevision != latestState.photoRevision
            || state.photoCount != latestState.photoCount
            || state.photoThumbnailCount != latestState.photoThumbnailCount {
            LocationManager.shared.checkLiveActivity(forceContentUpdate: true)
        }
    }

    private func cancelAssetUpdate() {
        assetUpdateGeneration += 1
        assetUpdateTask?.cancel()
        assetUpdateTask = nil
        assetUpdateKey = nil
        completedAssets = nil
        endAssetBackgroundTask()
    }

    private func endAssetBackgroundTask() {
        guard assetBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assetBackgroundTask)
        assetBackgroundTask = .invalid
    }

    private typealias ResolvedState = (
        state: CurrentTrackingActivityAttributes.ContentState,
        route: [CodableCoordinate],
        photoAssetIDs: [String]
    )

    /// Main-actor values read once per update; the state itself is computed
    /// on a background context from this snapshot.
    private struct ResolveInput: @unchecked Sendable {
        let location: CLLocation
        let now: Date
        let isTracking: Bool
        let isCurrentlyMoving: Bool
        let uiMovingStartedAt: Date?
        let allTodayPoints: [CLLocation]
        let currentAddress: String
        let ongoingTitle: String?
        let potentialStopStartLocation: CLLocation?
        let matchedPlaceID: UUID?
        let matchedPlaceName: String?
        let provisionalTransportStartedAt: Date?
        let provisionalTransportStartLocation: String?
        let lastStateKind: CurrentTrackingActivityKind?
        let lastStatePlaceName: String?
        let mapRevision: Int
        let prefersDarkMap: Bool
    }

    private struct ResolveOutput: @unchecked Sendable {
        let resolved: ResolvedState
        let provisionalTransportStartedAt: Date?
        let provisionalTransportStartLocation: String?
    }

    private func resolveState(
        location: CLLocation,
        context: ModelContext
    ) async -> ResolvedState? {
        let manager = LocationManager.shared
        let input = ResolveInput(
            location: location,
            now: Date(),
            isTracking: manager.isTracking,
            isCurrentlyMoving: manager.isCurrentlyMoving,
            uiMovingStartedAt: manager.uiMovingStartedAt,
            allTodayPoints: manager.allTodayPoints,
            currentAddress: manager.currentAddress,
            ongoingTitle: manager.ongoingTitle,
            potentialStopStartLocation: manager.potentialStopStartLocation,
            matchedPlaceID: manager.matchedPlace?.placeID,
            matchedPlaceName: manager.matchedPlace.flatMap { $0.isIgnored ? nil : $0.name },
            provisionalTransportStartedAt: provisionalTransportStartedAt,
            provisionalTransportStartLocation: provisionalTransportStartLocation,
            lastStateKind: lastState?.kind,
            lastStatePlaceName: lastState?.placeName,
            mapRevision: mapRevision,
            prefersDarkMap: currentInterfacePrefersDarkMap
        )
        // The background context reads the store; commit pending UI edits first.
        if context.hasChanges { try? context.save() }
        let container = context.container
        guard let output = await Task.detached(priority: .userInitiated, operation: { () -> ResolveOutput? in
            Self.computeState(input, context: ModelContext(container))
        }).value else { return nil }
        provisionalTransportStartedAt = output.provisionalTransportStartedAt
        provisionalTransportStartLocation = output.provisionalTransportStartLocation
        return output.resolved
    }

    nonisolated private static func computeState(_ input: ResolveInput, context: ModelContext) -> ResolveOutput? {
        let location = input.location
        let now = input.now
        var todaySummary = Self.todaySummary(context: context, now: now)

        // Use exactly the same state that makes the current timeline row show
        // “正在移动”. Do not independently infer transport for Live Activity.
        if input.isCurrentlyMoving {
            let transport = WatchSyncManager.currentTransportRecord(
                in: context,
                now: now,
                isCurrentlyMoving: input.isCurrentlyMoving,
                movingStartedAt: input.uiMovingStartedAt
            )
            if transport == nil {
                return provisionalTransportState(input: input, todaySummary: todaySummary)
            }
            guard let transport else { return nil }
            let startedAt = transport.startTime
            let startLocation = input.provisionalTransportStartLocation ?? transport.startLocation
            let type = TransportType(rawValue: transport.manualTypeRaw ?? transport.typeRaw) ?? .slow
            let route = (try? JSONDecoder().decode([CodableCoordinate].self, from: transport.pointsData)) ?? []
            let averageSpeed = WatchSyncManager.currentMovementAverageSpeed(
                persistedAverageSpeed: transport.averageSpeed,
                locations: input.allTodayPoints,
                movingStartedAt: input.uiMovingStartedAt,
                now: now,
                isCurrentlyMoving: input.isCurrentlyMoving
            )
            let placeName = normalizedPlaceName(input.currentAddress, fallback: "当前位置")
            return ResolveOutput(
                resolved: (
                    CurrentTrackingActivityAttributes.ContentState(
                        kind: .transport,
                        recordID: transport.recordID.uuidString,
                        startedAt: transport.startTime,
                        title: type.localizedName,
                        icon: type.sfSymbol,
                        colorHex: nil,
                        placeName: placeName,
                        address: nil,
                        startLocation: transport.startLocation,
                        distance: transport.distance > 0 ? transport.distance : nil,
                        averageSpeed: averageSpeed,
                        latitude: location.coordinate.latitude,
                        longitude: location.coordinate.longitude,
                        mapRevision: input.mapRevision,
                        prefersDarkMap: input.prefersDarkMap,
                        todayPlaceCount: todaySummary.placeKeys.count,
                        todayDistance: todaySummary.distance
                    ),
                    route,
                    []
                ),
                provisionalTransportStartedAt: startedAt,
                provisionalTransportStartLocation: startLocation
            )
        }

        guard let stayAnchor = input.potentialStopStartLocation else { return nil }
        let activePlaceID = input.matchedPlaceID
        // Same conditions as LocationManager.currentStayFootprint(in:now:).
        let footprint: Footprint? = input.isTracking && !input.isCurrentlyMoving
            ? WatchSyncManager.currentStayFootprint(
                in: context, anchor: stayAnchor, placeID: activePlaceID,
                now: now, distanceThreshold: AppConfig.shared.stayDistanceThreshold
            )
            : nil
        let stayStart = stayAnchor.timestamp
        let activities = (try? context.fetch(FetchDescriptor<ActivityType>())) ?? []
        let activity = footprint?.getActivityType(from: activities)
        let matchedPlaceName = input.matchedPlaceName
        let ongoingName = normalizedPlaceName(input.ongoingTitle, fallback: "")
        let footprintName = normalizedPlaceName(footprint?.address, fallback: "")
        let placeName = matchedPlaceName
            ?? (ongoingName.isEmpty ? nil : ongoingName)
            ?? (footprintName.isEmpty ? nil : footprintName)
            ?? normalizedPlaceName(input.currentAddress, fallback: "正在停留")
        let currentAddress = normalizedPlaceName(input.currentAddress, fallback: "")
        let address = currentAddress.isEmpty || currentAddress == placeName ? nil : currentAddress
        if footprint == nil {
            todaySummary.placeKeys.insert(
                placeSummaryKey(
                    name: placeName,
                    placeID: activePlaceID,
                    coordinate: stayAnchor.coordinate
                )
            )
        }
        return ResolveOutput(
            resolved: (
                CurrentTrackingActivityAttributes.ContentState(
                    kind: .footprint,
                    recordID: footprint?.footprintID.uuidString
                        ?? "ongoing-\(Int(stayStart.timeIntervalSince1970))",
                    startedAt: stayStart,
                    title: activity?.name ?? "停留",
                    icon: activity?.icon ?? FootprintIconDefaults.card,
                    colorHex: activity?.colorHex,
                    placeName: placeName,
                    address: address,
                    startLocation: nil,
                    distance: nil,
                    averageSpeed: nil,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    mapRevision: input.mapRevision,
                    prefersDarkMap: input.prefersDarkMap,
                    todayPlaceCount: todaySummary.placeKeys.count,
                    todayDistance: todaySummary.distance
                ),
                [],
                footprint?.photoAssetIDs ?? []
            ),
            provisionalTransportStartedAt: nil,
            provisionalTransportStartLocation: nil
        )
    }

    nonisolated private static func provisionalTransportState(
        input: ResolveInput,
        todaySummary: TodaySummary
    ) -> ResolveOutput {
        let location = input.location
        let now = Date()
        let freshLocationStart = abs(location.timestamp.timeIntervalSince(now))
            < AppConfig.shared.currentLocationFreshnessThreshold
            ? location.timestamp
            : now
        let detectedMovementAt = input.uiMovingStartedAt ?? freshLocationStart
        var startEvidence = input.allTodayPoints.filter {
            $0.timestamp <= now && CLLocationCoordinate2DIsValid($0.coordinate)
        }
        if startEvidence.last.map({ location.timestamp > $0.timestamp }) ?? true {
            startEvidence.append(location)
        }
        let inferredStart = PersistentTimelineBuilder.inferredTransportStart(
            locations: startEvidence,
            detectedMovementAt: detectedMovementAt
        )
        let startedAt = input.provisionalTransportStartedAt ?? inferredStart
        var startLocation = input.provisionalTransportStartLocation
        if input.provisionalTransportStartedAt == nil {
            startLocation = input.lastStateKind == .footprint
                ? input.lastStatePlaceName
                : normalizedPlaceName(input.currentAddress, fallback: "出发地")
        }

        var routePoints = input.allTodayPoints.filter {
            $0.timestamp >= startedAt && $0.timestamp <= now &&
            CLLocationCoordinate2DIsValid($0.coordinate)
        }
        if routePoints.last.map({ location.timestamp > $0.timestamp }) ?? true {
            routePoints.append(location)
        }
        if routePoints.isEmpty {
            routePoints = [location]
        }

        let distance = TimelineBuilder.calculateDistance(routePoints)
        let averageSpeed = WatchSyncManager.currentMovementAverageSpeed(
            persistedAverageSpeed: nil,
            locations: routePoints,
            movingStartedAt: startedAt,
            now: now,
            isCurrentlyMoving: input.isCurrentlyMoving
        )
        return ResolveOutput(
            resolved: (
                CurrentTrackingActivityAttributes.ContentState(
                    kind: .transport,
                    recordID: "provisional-\(Int(startedAt.timeIntervalSince1970))",
                    startedAt: startedAt,
                    title: "移动",
                    icon: "location.north.line.fill",
                    colorHex: nil,
                    placeName: normalizedPlaceName(input.currentAddress, fallback: "移动中"),
                    address: nil,
                    startLocation: startLocation,
                    distance: distance > 0 ? distance : nil,
                    averageSpeed: averageSpeed,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    mapRevision: input.mapRevision,
                    prefersDarkMap: input.prefersDarkMap,
                    todayPlaceCount: todaySummary.placeKeys.count,
                    todayDistance: todaySummary.distance + distance
                ),
                routePoints.map {
                    CodableCoordinate(
                        lat: $0.coordinate.latitude,
                        lon: $0.coordinate.longitude,
                        timestamp: $0.timestamp
                    )
                },
                []
            ),
            provisionalTransportStartedAt: startedAt,
            provisionalTransportStartLocation: startLocation
        )
    }

    nonisolated private static func todaySummary(context: ModelContext, now: Date) -> TodaySummary {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(86_400)
        let footprintDescriptor = FetchDescriptor<Footprint>(predicate: #Predicate {
            $0.startTime < endOfToday && $0.endTime >= startOfToday && $0.statusValue != "ignored"
        })
        let transportDescriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate {
            $0.startTime < endOfToday && $0.endTime > startOfToday && $0.statusRaw == "active"
        })
        let footprints = (try? context.fetch(footprintDescriptor)) ?? []
        let transports = ((try? context.fetch(transportDescriptor)) ?? []).filter {
            $0.manualTypeRaw != nil || PersistentTimelineBuilder.hasMinimumAutomaticTransportSpan($0)
        }
        let placeKeys = Set(footprints.map {
            placeSummaryKey(
                name: $0.address,
                placeID: $0.placeID,
                coordinate: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
            )
        })
        return TodaySummary(
            placeKeys: placeKeys,
            distance: transports.reduce(0) { $0 + max(0, $1.distance) }
        )
    }

    nonisolated private static func placeSummaryKey(
        name: String?,
        placeID: UUID?,
        coordinate: CLLocationCoordinate2D
    ) -> String {
        let normalizedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !normalizedName.isEmpty,
           !["正在解析位置...", "未知位置", "地点记录", "此处"].contains(normalizedName) {
            return "name:\(normalizedName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))"
        }
        if let placeID { return "place:\(placeID.uuidString)" }
        return "coordinate:\(Int((coordinate.latitude * 1000).rounded())),\(Int((coordinate.longitude * 1000).rounded()))"
    }

    nonisolated private static func normalizedPlaceName(_ value: String?, fallback: String) -> String {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty || text == "正在解析位置..." || text == "未知位置" {
            return fallback
        }
        return text
    }

    private var currentInterfacePrefersDarkMap: Bool {
#if WIDGET_EXTENSION
        return false
#else
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first
        // A task's UITraitCollection.current and the lock-screen host's
        // colorScheme are not the phone's system appearance. Scene/screen
        // traits follow the system setting, independent of the widget host.
        let style = scene?.traitCollection.userInterfaceStyle
            ?? UIScreen.main.traitCollection.userInterfaceStyle
        return style == .dark
#endif
    }

    private func endAll() async {
        cancelAssetUpdate()
        let activities = Activity<CurrentTrackingActivityAttributes>.activities
        currentActivity = nil
        lastState = nil
        lastMapLocation = nil
        lastMapUpdate = .distantPast
        lastPhotoSignature = nil
        provisionalTransportStartedAt = nil
        provisionalTransportStartLocation = nil
        for activity in activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif

#endif

struct PastFootprintMemory: Sendable {
    let startTime: Date
    let endTime: Date
    let year: Int
    let yearsAgo: Int
    let title: String
    let address: String?
    let assetIDs: [String]
    let latitude: Double
    let longitude: Double

    static func load(for date: Date, container: ModelContainer) async -> Self? {
        await Task.detached(priority: .utility) { () -> Self? in
            let context = ModelContext(container)
            let calendar = Calendar.current
            let today = calendar.dateComponents([.year, .month, .day], from: date)
            var oldest = FetchDescriptor<Footprint>(sortBy: [SortDescriptor(\.startTime)])
            oldest.fetchLimit = 1
            guard let first = try? context.fetch(oldest).first,
                  let currentYear = today.year else { return nil }
            let firstYear = calendar.component(.year, from: first.startTime)
            guard firstYear < currentYear,
                  let places = try? context.fetch(FetchDescriptor<Place>()) else { return nil }
            for year in firstYear..<currentYear {
                var anniversary = today
                anniversary.year = year
                guard let start = calendar.date(from: anniversary),
                      calendar.component(.day, from: start) == today.day,
                      let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
                let query = FetchDescriptor<Footprint>(
                    predicate: #Predicate { $0.startTime >= start && $0.startTime < end && $0.statusValue != "ignored" },
                    sortBy: [SortDescriptor(\.startTime)]
                )
                for footprint in (try? context.fetch(query)) ?? [] {
                    guard let id = footprint.placeID, !(footprint.activityTypeValue ?? "").isEmpty else { continue }
                    let place = places.first { $0.placeID == id }
                    guard place?.isPriority != true else { continue }
                    let title = [place?.name, footprint.address].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
                    return Self(startTime: footprint.startTime, endTime: footprint.endTime,
                                year: year, yearsAgo: currentYear - year, title: title ?? "这个地方",
                                address: footprint.address, assetIDs: footprint.photoAssetIDs,
                                latitude: footprint.latitude, longitude: footprint.longitude)
                }
            }
            return nil
        }.value
    }
}
