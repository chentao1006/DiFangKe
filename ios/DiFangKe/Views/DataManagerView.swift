import SwiftUI
import SwiftData
import CoreLocation
import UniformTypeIdentifiers
import Aptabase

struct DataManagerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(LocationManager.self) private var locationManager
    // Export reads the whole store on a background context at export time
    // instead of keeping every record loaded through @Query.
    
    @State private var showDeleteAlert = false
    @State private var showingImportFilePicker = false
    @State private var exportURL: URL?
    @State private var showingShareSheet = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false
    @State private var isExporting = false
    @State private var showRebuildAllAlert = false
    @State private var isRebuildingAll = false
    @State private var cacheSize: Int64 = 0
    
    var body: some View {
        ZStack {
            mainContent
            
            if isExporting {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("正在准备备份文件...")
                        .font(.headline)
                        .foregroundColor(.white)
                }
                .padding(30)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .systemBackground).opacity(0.8)))
                .shadow(radius: 10)
            }
            
            if locationManager.isRebuildingAll {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                
                VStack(spacing: 24) {
                    ProgressView(value: locationManager.rebuildProgress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(.orange)
                        .frame(width: 240)
                        .scaleEffect(x: 1, y: 1.5, anchor: .center)
                    
                    VStack(spacing: 8) {
                        Text("正在重建时间轴...")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("\(Int(locationManager.rebuildProgress * 100))%")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.8))
                    }
                    
                    Button {
                        locationManager.cancelRebuild()
                    } label: {
                        Text("取消重建")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            .background(Capsule().stroke(Color.white, lineWidth: 1))
                    }
                }
                .padding(32)
                .background(.regularMaterial)
                .cornerRadius(28)
                .shadow(radius: 20)
                .transition(.opacity.combined(with: .scale))
            }
        }
    }
    
    private var mainContent: some View {
        Form {
            Section(header: Text("备份与恢复")) {
                Button {
                    prepareExport()
                } label: {
                    Label("导出备份", systemImage: "square.and.arrow.up")
                }
                
                Button {
                    showingImportFilePicker = true
                } label: {
                    Label("导入数据", systemImage: "square.and.arrow.down")
                }
            }

            
            Section(header: Text("原始轨迹"), footer: Text("所有经过脱敏处理的原始 GPS 坐标流，永久保存在本地。")) {
                let count = locationManager.allTodayPoints.count
                HStack {
                    Label("今日记录点数", systemImage: "location.circle")
                    Spacer()
                    Text("\(count) 个")
                        .foregroundColor(.secondary)
                }
                
                NavigationLink(destination: RawLogsManagerView()) {
                    Label("管理原始轨迹数据", systemImage: "doc.text.magnifyingglass")
                }
            }

            Section(header: Text("缓存管理")) {
                HStack {
                    Label("地图快照缓存", systemImage: "map")
                    Spacer()
                    Text(formatBytes(cacheSize))
                        .foregroundColor(.secondary)
                }
                
                Button(role: .destructive) {
                    clearMapCacheAndIgnoredData()
                } label: {
                    Label("清空地图缓存", systemImage: "trash")
                }
            }

            Section(header: Text("数据维护"), footer: Text("如果从 iCloud 恢复了曾经手动导入过的数据，可能会出现重复的足迹。您可以使用此功能一键合并去重。该过程也会在后台自动执行。")) {
                Button(action: {
                    runDeduplication()
                }) {
                    Label("清理重复数据", systemImage: "sparkles.rectangle.stack")
                }
            }
            
            Section(header: Text("危险操作")) {
                Button(role: .destructive, action: {
                    showRebuildAllAlert = true
                }) {
                    Label("重建所有时间轴", systemImage: "arrow.counterclockwise.circle")
                }
                .alert("确认重建", isPresented: $showRebuildAllAlert) {
                    Button("开始重建", role: .destructive) { rebuildAllTimelines() }
                    Button("取消", role: .cancel) { }
                } message: {
                    Text("这将基于所有原始轨迹点重新生成全量时间线。您手动修正过的地点或交通方式将被覆盖，此过程可能需要较长时间。")
                }

                Button(role: .destructive, action: {
                    showDeleteAlert = true
                }) {
                    Label("清空本地数据", systemImage: "trash")
                }
                .alert("确认清空", isPresented: $showDeleteAlert) {
                    Button("立即清空", role: .destructive) { deleteAllData() }
                    Button("取消", role: .cancel) { }
                } message: {
                    Text("仅清空此设备上的本地足迹、地点及配置。\n\n如果当前运行中的数据库仍连接 iCloud，应用会先关闭同步并拒绝删除；请完全退出并重新打开应用后，再执行清空本地数据。")
                }
            }
        }
        .onAppear {
            updateCacheSize()
        }
        .disabled(isExporting || locationManager.isRebuildingAll)
        .navigationTitle("数据操作")
        .sheet(isPresented: $showingShareSheet) {
            if let url = exportURL {
                ActivityView(activityItems: [url])
            }
        }
        .fileImporter(isPresented: $showingImportFilePicker, 
                      allowedContentTypes: [.json], 
                      allowsMultipleSelection: false) { result in
            importData(from: result)
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("确定", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
    }
    
    private func prepareExport() {
        Aptabase.shared.trackEvent("data_export_started")
        isExporting = true
        let container = modelContext.container
        
        Task { @MainActor in
            do {
                // Fetch, DTO mapping, encoding and the file write all run on a
                // detached background context.
                let tempURL = try await BackupService.shared.writeBackupFile(container: container)
                self.exportURL = tempURL
                self.isExporting = false
                self.showingShareSheet = true
            } catch {
                self.isExporting = false
                self.alertTitle = "导出失败"
                self.alertMessage = error.localizedDescription
                self.showAlert = true
            }
        }
    }
    
    private func importData(from result: Result<[URL], Error>) {
        Aptabase.shared.trackEvent("data_import_started")
        let url: URL
        do {
            let urls = try result.get()
            guard let first = urls.first else {
                self.alertMessage = "未选择任何文件。"
                self.showAlert = true
                return
            }
            url = first
        } catch {
            self.alertTitle = "导入失败"
            self.alertMessage = error.localizedDescription
            self.showAlert = true
            return
        }
        let container = modelContext.container

        Task { @MainActor in
            do {
                // File read, decode and per-record lookups run on a background
                // context; the data-changed notification is posted on main.
                let report = try await BackupService.shared.restoreBackup(contentsOf: url, container: container)
                if report.newFootprints == 0 && report.newPlacesUser == 0 && report.newPlacesSystem == 0 && report.newTransports == 0 {
                    self.alertTitle = "导入结果"
                    self.alertMessage = "文件中未发现任何新数据（已跳过重复项）。"
                } else {
                    self.alertTitle = "导入完成"
                    var message = ""
                    message += "• 足迹: 新增 \(report.newFootprints), 跳过 \(report.skippedFootprints)"
                    message += "\n• 交通: 新增 \(report.newTransports), 跳过 \(report.skippedTransports)"
                    message += "\n• 重要地点: 新增 \(report.newPlacesUser), 跳过 \(report.skippedPlacesUser)"
                    message += "\n• 其他地点: 新增 \(report.newPlacesSystem), 跳过 \(report.skippedPlacesSystem)"
                    message += "\n• 活动类型: 新增 \(report.newActivityTypes)"

                    self.alertMessage = message
                }
                self.showAlert = true
            } catch {
                self.alertTitle = "导入失败"
                self.alertMessage = error.localizedDescription
                self.showAlert = true
            }
        }
    }
    
    private func runDeduplication() {
        Aptabase.shared.trackEvent("data_deduplication_started")
        let container = modelContext.container
        Task { @MainActor in
            // Whole-store fetch and pairwise comparison run on a background
            // context; refresh the timeline the same way the launch pass does.
            let report = await DataDeduplicationService.run(in: container)
            if report.didChange {
                TimelineBuilder.timelineCache.removeAll()
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
            presentDeduplicationResult(report)
        }
    }

    private func presentDeduplicationResult(_ report: DataDeduplicationService.Report) {
        if report.didChange {
            self.alertTitle = "清理完成"
            let total = report.importedDuplicatesDeleted + report.footprintsDeleted
                + report.transportsDeleted + report.placesDeleted + report.activityTypesDeleted
            if report.importedDuplicatesDeleted > 0 {
                self.alertMessage = "成功合并或清理了 \(total) 条重复数据，其中 \(report.importedDuplicatesDeleted) 条来自备份与 iCloud 的重复恢复。"
            } else {
                self.alertMessage = "成功合并或清理了 \(total) 条重复数据。"
            }
        } else {
            self.alertTitle = "无需清理"
            self.alertMessage = "当前数据库中未发现重复数据。"
        }
        self.showAlert = true
    }

    
    private func deleteAllData() {
        Aptabase.shared.trackEvent("data_cleared")

        let activeContainerUsesCloudKit = UserDefaults.standard.object(forKey: "activeModelContainerUsesCloudKit") as? Bool
            ?? (UserDefaults.standard.object(forKey: "isICloudSyncEnabled") as? Bool ?? true)

        guard !activeContainerUsesCloudKit else {
            UserDefaults.standard.set(false, forKey: "isICloudSyncEnabled")
            CloudSettingsManager.shared.startSyncing()

            self.alertTitle = "已关闭 iCloud 同步"
            self.alertMessage = "为避免删除同步到其他设备，本次没有清空任何数据。请完全退出并重新打开应用，确认 iCloud 同步保持关闭后，再执行清空本地数据。"
            self.showAlert = true
            return
        }

        do {
            try modelContext.delete(model: Footprint.self)
            try modelContext.delete(model: Place.self)
            try modelContext.delete(model: ActivityType.self)
            try modelContext.delete(model: TransportManualSelection.self)
            try modelContext.delete(model: TransportRecord.self)
            try modelContext.delete(model: DailyInsight.self)
            // Retired trip-plan rows still live in the store for schema
            // compatibility; clearing local data should remove them too.
            try modelContext.delete(model: FutureTrip.self)

            try modelContext.save()
            
            locationManager.allTodayPoints = []
            locationManager.clearOngoingStayState()
            
            self.alertTitle = "本地重置成功"
            self.alertMessage = "当前数据库未连接 iCloud，已仅清空此设备上的本地数据，不会向其他设备同步删除。"
            self.showAlert = true
        } catch {
            self.alertTitle = "操作失败"
            self.alertMessage = error.localizedDescription
            self.showAlert = true
        }
    }
    
    private func clearMapCacheAndIgnoredData() {
        let container = modelContext.container
        let cache = DFKMapSnapshotCache.shared
        Task { @MainActor in
            await Task.detached(priority: .utility) {
                cache.clearCache()
            }.value
            updateCacheSize()
            let deletedCount = await Self.clearAllIgnoredData(container: container)
            if deletedCount > 0 {
                NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil)
            }
        }
    }

    /// Deletes ignored records on a background context; returns how many.
    private static func clearAllIgnoredData(container: ModelContainer) async -> Int {
        await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            var deletedCount = 0
            do {
                let fpDesc = FetchDescriptor<Footprint>(predicate: #Predicate { $0.statusValue == "ignored" })
                if let fps = try? context.fetch(fpDesc) {
                    for f in fps {
                        context.delete(f)
                        deletedCount += 1
                    }
                }

                let tpDesc = FetchDescriptor<TransportRecord>(predicate: #Predicate { $0.statusRaw == "ignored" })
                if let tps = try? context.fetch(tpDesc) {
                    for t in tps {
                        context.delete(t)
                        deletedCount += 1
                    }
                }

                try context.save()
            } catch {
                print("清理遗留 ignored 记录失败: \(error)")
                return 0
            }
            return deletedCount
        }.value
    }
    
    private func rebuildAllTimelines() {
        Aptabase.shared.trackEvent("timeline_rebuilt")
        locationManager.rebuildAllData()
    }

    private func updateCacheSize() {
        let cache = DFKMapSnapshotCache.shared
        Task { @MainActor in
            cacheSize = await Task.detached(priority: .utility) {
                cache.calculateCacheSize()
            }.value
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

struct ShareActivityImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]
    let applicationActivities: [UIActivity]? = nil

    func makeUIViewController(context: UIViewControllerRepresentableContext<ActivityView>) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: applicationActivities)
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: UIViewControllerRepresentableContext<ActivityView>) {}
}

struct JSONDocument: FileDocument {
    static var readableContentTypes: [UTType] = [.json]
    var data: Data = Data()
    
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = Data() }
    
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - Backup Service

struct BackupDTO: Codable {
    let version: Int
    let places: [PlaceDTO]
    let footprints: [FootprintDTO]
    let activityTypes: [ActivityTypeDTO]?
    let transports: [TransportDTO]?
    // Older backups may also contain a "futureTrips" array from the retired
    // trip-plan feature. JSONDecoder ignores unknown keys, so those files
    // still import; the trip entries are simply skipped.

    init(version: Int, places: [PlaceDTO], footprints: [FootprintDTO], activityTypes: [ActivityTypeDTO]?, transports: [TransportDTO]?) {
        self.version = version
        self.places = places
        self.footprints = footprints
        self.activityTypes = activityTypes
        self.transports = transports
    }
    
    struct PlaceDTO: Codable {
        let id: String
        let name: String
        let lat: Double
        let lon: Double
        let rad: Float
        let addr: String?
        let isPriority: Bool?
        let isIgnored: Bool?
        let isUserDefined: Bool?
        
        enum CodingKeys: String, CodingKey {
            case id, name, lat, lon, rad, addr
            case isPriority = "isPriority"
            case isIgnored = "isIgnored"
            case isUserDefined = "isUserDefined"
        }
    }
    
    struct FootprintDTO: Codable {
        let id: String
        let date: Date
        let start: Date
        let end: Date
        let lats: [Double]
        let lngs: [Double]
        let reason: String?
        let status: String
        let score: Float
        let placeID: String?
        let photos: [String]
        let addr: String?
        let isHighlight: Bool?
        let activityType: String?
        
        init(id: String, date: Date, start: Date, end: Date, lats: [Double], lngs: [Double], reason: String?, status: String, score: Float, placeID: String?, photos: [String], addr: String?, isHighlight: Bool?, activityType: String?) {
            self.id = id
            self.date = date
            self.start = start
            self.end = end
            self.lats = lats
            self.lngs = lngs
            self.reason = reason
            self.status = status
            self.score = score
            self.placeID = placeID
            self.photos = photos
            self.addr = addr
            self.isHighlight = isHighlight
            self.activityType = activityType
        }
        
        enum CodingKeys: String, CodingKey {
            case id, date, start, end, lats, lngs, reason, status, score, photos, addr, placeID, activityType
            case isHighlight = "isHighlight"
        }
    }

    struct ActivityTypeDTO: Codable {
        let id: String
        let name: String
        let icon: String
        let colorHex: String
        let sortOrder: Int?
    }
    
    struct TransportDTO: Codable {
        let id: String
        let day: Date
        let start: Date
        let end: Date
        let from: String
        let to: String
        let type: String
        let dist: Double
        let speed: Double
        let pts: String
        let manualType: String?
        let status: String?
    }
}

@MainActor
final class BackupService {
    static let shared = BackupService()

    /// Fetches the whole store on a detached background context (same sort
    /// order the export view's queries used), encodes it and writes the file.
    func writeBackupFile(container: ModelContainer) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            let data = try BackupService.generateBackupData(
                footprints: try context.fetch(FetchDescriptor<Footprint>(sortBy: [SortDescriptor(\.startTime, order: .reverse)])),
                places: try context.fetch(FetchDescriptor<Place>(sortBy: [SortDescriptor(\.name)])),
                activities: try context.fetch(FetchDescriptor<ActivityType>(sortBy: [SortDescriptor(\.sortOrder)])),
                transports: try context.fetch(FetchDescriptor<TransportRecord>(sortBy: [SortDescriptor(\.startTime, order: .reverse)]))
            )
            let filename = "DiFangKe_Backup_\(Date().formatted(.dateTime.year().month().day())).json"
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try data.write(to: tempURL)
            return tempURL
        }.value
    }
    
    func generateBackup(footprints: [Footprint], places: [Place], activities: [ActivityType], transports: [TransportRecord]) throws -> Data {
        try Self.generateBackupData(footprints: footprints, places: places, activities: activities, transports: transports)
    }

    nonisolated static func generateBackupData(footprints: [Footprint], places: [Place], activities: [ActivityType], transports: [TransportRecord]) throws -> Data {
        let dto = BackupDTO(
            version: 2,
            places: places.map { BackupDTO.PlaceDTO(id: $0.placeID.uuidString, name: $0.name, lat: $0.latitude, lon: $0.longitude, rad: $0.radius, addr: $0.address, isPriority: $0.isPriority, isIgnored: $0.isIgnored, isUserDefined: $0.isUserDefined) },
            footprints: footprints.map { f in
                BackupDTO.FootprintDTO(
                    id: f.footprintID.uuidString,
                    date: f.date,
                    start: f.startTime,
                    end: f.endTime,
                    lats: f.latitudeArray,
                    lngs: f.longitudeArray,
                    reason: f.reason,
                    status: f.statusValue,
                    score: f.aiScore,
                    placeID: f.placeID?.uuidString,
                    photos: f.photoAssetIDs,
                    addr: f.address,
                    isHighlight: f.isHighlight,
                    activityType: f.activityTypeValue
                )
            },
            activityTypes: activities.map { BackupDTO.ActivityTypeDTO(id: $0.id.uuidString, name: $0.name, icon: $0.icon, colorHex: $0.colorHex, sortOrder: $0.sortOrder) },
            transports: transports.map { t in
                BackupDTO.TransportDTO(
                    id: t.recordID.uuidString,
                    day: t.day,
                    start: t.startTime,
                    end: t.endTime,
                    from: t.startLocation,
                    to: t.endLocation,
                    type: t.typeRaw,
                    dist: t.distance,
                    speed: t.averageSpeed,
                    pts: String(data: t.pointsData, encoding: String.Encoding.utf8) ?? "[]",
                    manualType: t.manualTypeRaw,
                    status: t.statusRaw
                )
            }
        )
        
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .prettyPrinted
        return try encoder.encode(dto)
    }
    
    struct RestoreReport {
        let newFootprints: Int
        let skippedFootprints: Int
        let newPlacesUser: Int
        let skippedPlacesUser: Int
        let newPlacesSystem: Int
        let skippedPlacesSystem: Int
        let newTransports: Int
        let skippedTransports: Int
        let newActivityTypes: Int
    }
    
    func restoreBackup(data: Data, context: ModelContext) throws -> RestoreReport {
        let report = try Self.restoreBackupRecords(data: data, context: context)
        NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil,
                                        userInfo: ["isImport": true])
        CloudSettingsManager.shared.triggerDataSyncPulse()
        return report
    }

    /// Reads, decodes and inserts on a detached background context, then posts
    /// the same notifications on the main actor.
    func restoreBackup(contentsOf url: URL, container: ModelContainer) async throws -> RestoreReport {
        let report = try await Task.detached(priority: .userInitiated) {
            let canAccess = url.startAccessingSecurityScopedResource()
            defer { if canAccess { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            return try BackupService.restoreBackupRecords(data: data, context: ModelContext(container))
        }.value
        NotificationCenter.default.post(name: NSNotification.Name("FootprintDataChanged"), object: nil,
                                        userInfo: ["isImport": true])
        CloudSettingsManager.shared.triggerDataSyncPulse()
        return report
    }

    nonisolated static func restoreBackupRecords(data: Data, context: ModelContext) throws -> RestoreReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(BackupDTO.self, from: data)
        
        // 2. Restore Places
        var newPlacesUser = 0
        var skippedPlacesUser = 0
        var newPlacesSystem = 0
        var skippedPlacesSystem = 0
        for p in backup.places {
            if let uuid = UUID(uuidString: p.id) {
                let isUser = p.isUserDefined ?? true
                let descriptor = FetchDescriptor<Place>(predicate: #Predicate { $0.placeID == uuid })
                if (try context.fetch(descriptor).first) == nil {
                    let place = Place(
                        placeID: uuid, 
                        name: p.name, 
                        coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), 
                        radius: p.rad, 
                        address: p.addr,
                        isUserDefined: isUser
                    )
                    place.isIgnored = p.isIgnored ?? false
                    context.insert(place)
                    if isUser { newPlacesUser += 1 } else { newPlacesSystem += 1 }
                } else {
                    if isUser { skippedPlacesUser += 1 } else { skippedPlacesSystem += 1 }
                }
            }
        }
        
        // 3. Restore Footprints
        var newFootprints = 0
        var skippedFootprints = 0
        for f in backup.footprints {
            if let footprintUUID = UUID(uuidString: f.id) {
                let descriptor = FetchDescriptor<Footprint>(predicate: #Predicate { $0.footprintID == footprintUUID })
                if (try context.fetch(descriptor).first) == nil {
                    let footprint = Footprint(
                        footprintID: footprintUUID,
                        date: f.date,
                        startTime: f.start,
                        endTime: f.end,
                        footprintLocations: zip(f.lats, f.lngs).map { CLLocationCoordinate2D(latitude: $0, longitude: $1) },
                        locationHash: "RESTORED",
                        duration: f.end.timeIntervalSince(f.start),
                        reason: f.reason,
                        status: FootprintStatus(rawValue: f.status) ?? .confirmed,
                        aiScore: f.score,
                        isHighlight: f.isHighlight ?? false,
                        placeID: f.placeID != nil ? UUID(uuidString: f.placeID!) : nil,
                        photoAssetIDs: f.photos,
                        address: f.addr,
                        activityTypeValue: f.activityType
                    )
                    context.insert(footprint)
                    newFootprints += 1
                } else {
                    skippedFootprints += 1
                }
            }
        }
        
        // 4. Restore Activity Types
        var newActivityTypes = 0
        if let activityDTOs = backup.activityTypes {
            for (index, a) in activityDTOs.enumerated() {
                if let uuid = UUID(uuidString: a.id) {
                    let descriptor = FetchDescriptor<ActivityType>(predicate: #Predicate { $0.id == uuid })
                    if (try context.fetch(descriptor).first) == nil {
                        let activity = ActivityType(
                            id: uuid,
                            name: a.name,
                            icon: a.icon,
                            colorHex: a.colorHex,
                            sortOrder: a.sortOrder ?? index
                        )
                        context.insert(activity)
                        newActivityTypes += 1
                    }
                }
            }
        }
        
        // 5. Restore Transports
        var newTransports = 0
        var skippedTransports = 0
        if let transportDTOs = backup.transports {
            for t in transportDTOs {
                if let uuid = UUID(uuidString: t.id) {
                    let descriptor = FetchDescriptor<TransportRecord>(predicate: #Predicate { $0.recordID == uuid })
                    if (try context.fetch(descriptor).first) == nil {
                        let record = TransportRecord(
                            recordID: uuid,
                            day: t.day,
                            startTime: t.start,
                            endTime: t.end,
                            startLocation: t.from,
                            endLocation: t.to,
                            typeRaw: t.type,
                            distance: t.dist,
                            averageSpeed: t.speed,
                            pointsData: t.pts.data(using: String.Encoding.utf8) ?? Data()
                        )
                        record.manualTypeRaw = t.manualType
                        record.statusRaw = t.status ?? "active"
                        context.insert(record)
                        newTransports += 1
                    } else {
                        skippedTransports += 1
                    }
                }
            }
        }

        // Covers duplicates already downloaded before/during this import.
        // Later CloudKit imports run the same identity pass from LocationManager.
        _ = try DataDeduplicationService.reconcileBackupIdentities(context: context)
        try context.save()
        return RestoreReport(
            newFootprints: newFootprints, 
            skippedFootprints: skippedFootprints,
            newPlacesUser: newPlacesUser,
            skippedPlacesUser: skippedPlacesUser,
            newPlacesSystem: newPlacesSystem,
            skippedPlacesSystem: skippedPlacesSystem,
            newTransports: newTransports,
            skippedTransports: skippedTransports,
            newActivityTypes: newActivityTypes
        )
    }
}
