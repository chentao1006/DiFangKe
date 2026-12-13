import Foundation

struct ConfiguredTripCity: Decodable {
    let scope: String, group: String, cityName: String, countryCode: String, countryName: String
    let latitude: Double, longitude: Double, timeZoneIdentifier: String
    let searchAliases: [String]?
}

struct RawDeletionPeriod: Decodable, Hashable {
    let label: String
    let day: Int?
    let month: Int?

    func cutoff(on date: Date) -> Date? {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: date)
        if let month, month > 0 { return calendar.date(byAdding: .month, value: -month, to: today) }
        if let day, day > 0 { return calendar.date(byAdding: .day, value: -day, to: today) }
        return nil
    }
}

class AppConfig {
    static let shared = AppConfig()
    
    private var config: [String: Any] = [:]
    
    private init() {
        loadConfig()
    }
    
    private func loadConfig() {
        var mergedConfig: [String: Any] = [:]
        
        // 1. 优先加载 Config.plist (公开配置)
        if let path = Bundle.main.path(forResource: "Config", ofType: "plist"),
           let dict = NSDictionary(contentsOfFile: path) as? [String: Any] {
            mergedConfig.merge(dict) { (_, new) in new }
        } else {
            print("⚠️ AppConfig: Failed to load Config.plist")
        }
        
        // 2. 然后加载 Secrets.plist 并覆盖配置 (私密配置，本地开发用)
        if let secretPath = Bundle.main.path(forResource: "Secrets", ofType: "plist"),
           let secretDict = NSDictionary(contentsOfFile: secretPath) as? [String: Any] {
            mergedConfig.merge(secretDict) { (_, new) in new }
        } else {
            print("⚠️ AppConfig: Secrets.plist not found, using Config.plist only")
        }
        
        self.config = mergedConfig
    }
    
    func string(forKey key: String) -> String {
        return config[key] as? String ?? ""
    }
    
    func double(forKey key: String) -> Double {
        if let val = config[key] as? Double {
            return val
        }
        if let val = config[key] as? Float {
            return Double(val)
        }
        return 0.0
    }
    
    func int(forKey key: String) -> Int {
        return config[key] as? Int ?? 0
    }

    func stringArray(forKey key: String) -> [String] {
        config[key] as? [String] ?? []
    }
    
    func randomShareBrandSlogan() -> String {
        stringArray(forKey: "SHARE_BRAND_SLOGANS").randomElement() ?? ""
    }

    func uint64(forKey key: String) -> UInt64 {
        if let val = config[key] as? NSNumber {
            return val.uint64Value
        }
        return 0
    }

    lazy var rawDeletionPeriods: [RawDeletionPeriod] = {
        guard let periods = config["RAW_DELETION_PERIODS"],
              let data = try? PropertyListSerialization.data(fromPropertyList: periods, format: .binary, options: 0)
        else { return [] }
        return (try? PropertyListDecoder().decode([RawDeletionPeriod].self, from: data)) ?? []
    }()

    lazy var tripMajorCities: [ConfiguredTripCity] = {
        guard let url = Bundle.main.url(forResource: "trip_major_cities", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let cities = try? JSONDecoder().decode([ConfiguredTripCity].self, from: data) else { return [] }
        return cities
    }()
    
    // --- 算法专用便捷访问属性 ---
    
    var stayDistanceThreshold: Double {
        double(forKey: "STAY_DISTANCE_THRESHOLD")
    }
    
    var mergeDistanceThreshold: Double {
        double(forKey: "MERGE_DISTANCE_THRESHOLD")
    }
    
    var stayMergeGapThreshold: Double {
        double(forKey: "STAY_MERGE_GAP_THRESHOLD")
    }
    
    var stayDurationThreshold: Double {
        double(forKey: "STAY_DURATION_THRESHOLD")
    }
    
    var transportMinDistanceThreshold: Double {
        double(forKey: "TRANSPORT_MIN_DISTANCE_THRESHOLD")
    }
    
    var transportMinDurationThreshold: Double {
        double(forKey: "TRANSPORT_MIN_DURATION_THRESHOLD")
    }
    
    var gapFillingThreshold: Double {
        double(forKey: "GAP_FILLING_THRESHOLD")
    }
    
    var serviceSecret: String {
        string(forKey: "SERVICE_SECRET")
    }
    
    var publicServiceUrl: String {
        string(forKey: "PUBLIC_SERVICE_URL")
    }

    var tencentMapKey: String {
        string(forKey: "TENCENT_MAP_KEY")
    }

    var tencentMapSecret: String {
        string(forKey: "TENCENT_MAP_SECRET")
    }

    var transportInferredRouteTimeGap: Double { double(forKey: "TRANSPORT_INFERRED_ROUTE_TIME_GAP") }
    var transportRouteCompletionEndpointTolerance: Double { double(forKey: "TRANSPORT_ROUTE_COMPLETION_ENDPOINT_TOLERANCE") }
    var transportRouteCompletionMaxDetourRatio: Double { double(forKey: "TRANSPORT_ROUTE_COMPLETION_MAX_DETOUR_RATIO") }
    var transportRouteCompletionDurationRatio: Double { double(forKey: "TRANSPORT_ROUTE_COMPLETION_DURATION_RATIO") }
    var transportRouteCompletionRetryInterval: Double { double(forKey: "TRANSPORT_ROUTE_COMPLETION_RETRY_INTERVAL") }
    var transportRouteCompletionRequestInterval: Double { double(forKey: "TRANSPORT_ROUTE_COMPLETION_REQUEST_INTERVAL") }
    var transportRouteCompletionFailureLimit: Int { int(forKey: "TRANSPORT_ROUTE_COMPLETION_FAILURE_LIMIT") }
    var transportRouteCompletionMemoryLimit: Int { int(forKey: "TRANSPORT_ROUTE_COMPLETION_MEMORY_LIMIT") }
    var transportLearnedRouteEndpointTolerance: Double { double(forKey: "TRANSPORT_LEARNED_ROUTE_ENDPOINT_TOLERANCE") }
    var transportRouteAnimationTimeScale: Double { double(forKey: "TRANSPORT_ROUTE_ANIMATION_TIME_SCALE") }
    var transportRouteAnimationMinDuration: Double { double(forKey: "TRANSPORT_ROUTE_ANIMATION_MIN_DURATION") }
    var transportRouteAnimationMaxDuration: Double { double(forKey: "TRANSPORT_ROUTE_ANIMATION_MAX_DURATION") }
    var transportRouteAnimationEndPause: Double { double(forKey: "TRANSPORT_ROUTE_ANIMATION_END_PAUSE") }
    var mapRoutePlaybackFrameRate: Double { double(forKey: "MAP_ROUTE_PLAYBACK_FRAME_RATE") }
    var routeVideoExportWidth: Int { int(forKey: "ROUTE_VIDEO_EXPORT_WIDTH") }
    var routeVideoExportHeight: Int { int(forKey: "ROUTE_VIDEO_EXPORT_HEIGHT") }
    var routeVideoExportFrameRate: Int { int(forKey: "ROUTE_VIDEO_EXPORT_FRAME_RATE") }
    var routeVideoExportBitRate: Int { int(forKey: "ROUTE_VIDEO_EXPORT_BIT_RATE") }
    var routeVideoExportRegionPaddingRatio: Double { double(forKey: "ROUTE_VIDEO_EXPORT_REGION_PADDING_RATIO") }
    var routeVideoExportOverviewPaddingRatio: Double { double(forKey: "ROUTE_VIDEO_EXPORT_OVERVIEW_PADDING_RATIO") }
    var routeVideoExportMapSnapshotScale: Double { double(forKey: "ROUTE_VIDEO_EXPORT_MAP_SNAPSHOT_SCALE") }
    var routeVideoExportMarkerScale: Double { double(forKey: "ROUTE_VIDEO_EXPORT_MARKER_SCALE") }
    var routeVideoExportRouteLineScale: Double { double(forKey: "ROUTE_VIDEO_EXPORT_ROUTE_LINE_SCALE") }
    var routeVideoExportCinematicTransitionDuration: Double { double(forKey: "ROUTE_VIDEO_EXPORT_CINEMATIC_TRANSITION_DURATION") }
    var routeVideoSnapshotTimeout: TimeInterval { double(forKey: "ROUTE_VIDEO_SNAPSHOT_TIMEOUT_SECONDS") }
    var routeVideoExportShotSnapshotMaxEdge: Double { double(forKey: "ROUTE_VIDEO_EXPORT_SHOT_SNAPSHOT_MAX_EDGE") }
    var routeVideoExportShotSnapshotMaxDownscale: Double { double(forKey: "ROUTE_VIDEO_EXPORT_SHOT_SNAPSHOT_MAX_DOWNSCALE") }
    var dayRoutePlaybackTransportCameraSpanRatio: Double { double(forKey: "DAY_ROUTE_PLAYBACK_TRANSPORT_CAMERA_SPAN_RATIO") }
    var dayRoutePlaybackStopCameraSpanRatio: Double { double(forKey: "DAY_ROUTE_PLAYBACK_STOP_CAMERA_SPAN_RATIO") }

    var dailySummaryPreparationLeadTime: TimeInterval {
        double(forKey: "DAILY_SUMMARY_PREPARATION_LEAD_TIME")
    }

    var dailySummaryMaxPreparationAttempts: Int { int(forKey: "DAILY_SUMMARY_MAX_PREPARATION_ATTEMPTS") }
    var dailySummaryRetryInterval: TimeInterval { double(forKey: "DAILY_SUMMARY_RETRY_INTERVAL") }
    var dailySummaryRequestTimeout: TimeInterval { double(forKey: "DAILY_SUMMARY_REQUEST_TIMEOUT") }
    var dailySummaryBackgroundPreparationLeadTime: TimeInterval { double(forKey: "DAILY_SUMMARY_BACKGROUND_PREPARATION_LEAD_TIME") }
    
    var habitTimeWindow: Int {
        int(forKey: "HABIT_TIME_WINDOW_MINUTES")
    }
    
    var habitFrequencyThreshold: Int {
        int(forKey: "HABIT_FREQUENCY_THRESHOLD")
    }
    
    // --- Live tracking specific parameters ---
    var liveStayMergeTimeThreshold: Double {
        double(forKey: "LIVE_STAY_MERGE_TIME_THRESHOLD")
    }
    
    var liveStayMergeDistanceThreshold: Double {
        double(forKey: "LIVE_STAY_MERGE_DISTANCE_THRESHOLD")
    }
    
    var liveStayMinDurationThreshold: Double {
        double(forKey: "LIVE_STAY_MIN_DURATION_THRESHOLD")
    }
    
    var transportAlignmentThreshold: Double {
        double(forKey: "TRANSPORT_ALIGNMENT_THRESHOLD")
    }

    // --- 更多算法微调参数 ---
    var minStayDurationCorrection: Double {
        double(forKey: "MIN_STAY_DURATION_CORRECTION")
    }
    
    var tinyStayThreshold: Double {
        double(forKey: "TINY_STAY_THRESHOLD")
    }
    
    var ongoingStayGracePeriod: Double {
        double(forKey: "ONGOING_STAY_GRACE_PERIOD")
    }
    
    var snapTimeBuffer: Double {
        double(forKey: "SNAP_TIME_BUFFER")
    }
    
    var duplicatePointBuffer: Double {
        double(forKey: "DUPLICATE_POINT_BUFFER")
    }
    
    var midPointSamplingOffset: Double {
        double(forKey: "MID_POINT_SAMPLING_OFFSET")
    }
    
    var habitAnalysisLookbackDays: Int {
        int(forKey: "HABIT_ANALYSIS_LOOKBACK_DAYS")
    }

    var tripScanBatchDays: Int {
        max(1, int(forKey: "TRIP_SCAN_BATCH_DAYS"))
    }

    var tripScanIntervalHours: Int {
        max(1, int(forKey: "TRIP_SCAN_INTERVAL_HOURS"))
    }

    var tripMaximumDurationDays: Int {
        max(1, int(forKey: "TRIP_MAXIMUM_DURATION_DAYS"))
    }

    var tripPlanArrivalRadiusMeters: Double {
        double(forKey: "TRIP_PLAN_ARRIVAL_RADIUS_METERS")
    }

    var tripAIRequestTimeout: TimeInterval { double(forKey: "TRIP_AI_REQUEST_TIMEOUT") }
    var tripAIHistoryMessageLimit: Int { max(0, int(forKey: "TRIP_AI_HISTORY_MESSAGE_LIMIT")) }
    var tripAITemperature: Double { double(forKey: "TRIP_AI_TEMPERATURE") }
    var tripAIStreamRefreshInterval: TimeInterval { double(forKey: "TRIP_AI_STREAM_REFRESH_INTERVAL") }
    var tripPopularPlacesRadiusKm: Double { double(forKey: "TRIP_POPULAR_PLACES_RADIUS_KM") }
    var tripPopularPlacesLimit: Int { int(forKey: "TRIP_POPULAR_PLACES_LIMIT") }
    var tripPOIRequestTimeout: Double { double(forKey: "TRIP_POI_REQUEST_TIMEOUT") }
    var tripPopularAppleCategories: [String] { stringArray(forKey: "TRIP_POPULAR_APPLE_CATEGORIES") }
    var tripPopularOSMCategoryQuery: String { string(forKey: "TRIP_POPULAR_OSM_CATEGORY_QUERY") }
    var tripMapPOIMatchRadiusMeters: Double { double(forKey: "TRIP_MAP_POI_MATCH_RADIUS_METERS") }
    var tripPlaceMapInitialSpanKm: Double { double(forKey: "TRIP_PLACE_MAP_INITIAL_SPAN_KM") }
    var tripPlaceSearchRadiusKm: Double { double(forKey: "TRIP_PLACE_SEARCH_RADIUS_KM") }
    var tripAIPlaceMatchMaxDistanceKm: Double { double(forKey: "TRIP_AI_PLACE_MATCH_MAX_DISTANCE_KM") }
    var tripAIWalkingMaxKm: Double { double(forKey: "TRIP_AI_WALKING_MAX_KM") }
    var tripAICyclingMaxKm: Double { double(forKey: "TRIP_AI_CYCLING_MAX_KM") }
    var tripAIPlaceNameMinContainedLength: Int { int(forKey: "TRIP_AI_PLACE_NAME_MIN_CONTAINED_LENGTH") }
    var tripLodgingNameKeywords: [String] { stringArray(forKey: "TRIP_LODGING_NAME_KEYWORDS") }
    var tripLodgingPOICategories: [String] { stringArray(forKey: "TRIP_LODGING_POI_CATEGORIES") }

    /// Farthest planned leg that is reasonable for a self-powered transport
    /// type; nil when the type has no such limit.
    func tripAIMaxLegKm(for type: TransportType) -> Double? {
        let limit: Double
        switch type {
        case .slow, .running: limit = tripAIWalkingMaxKm
        case .bicycle, .ebike: limit = tripAICyclingMaxKm
        default: return nil
        }
        return limit > 0 ? limit : nil
    }

    var ridiculousAccuracyThreshold: Double {
        double(forKey: "RIDICULOUS_ACCURACY_THRESHOLD")
    }

    var ridiculousDistanceThreshold: Double {
        double(forKey: "RIDICULOUS_DISTANCE_THRESHOLD")
    }

    var ridiculousSpeedThreshold: Double {
        double(forKey: "RIDICULOUS_SPEED_THRESHOLD")
    }

    var locationLookbackHours: Double {
        double(forKey: "LOCATION_LOOKBACK_HOURS")
    }

    var locationLookbackMaxHours: Double {
        double(forKey: "LOCATION_LOOKBACK_MAX_HOURS")
    }

    var driftSpeedThreshold: Double {
        double(forKey: "DRIFT_SPEED_THRESHOLD")
    }

    var driftSpeedMaxPossible: Double {
        double(forKey: "DRIFT_SPEED_MAX_POSSIBLE")
    }

    var driftAccuracyThreshold: Double {
        double(forKey: "DRIFT_ACCURACY_THRESHOLD")
    }

    var driftDistanceGap: Double {
        double(forKey: "DRIFT_DISTANCE_GAP")
    }

    var cloudRawTrajectoryAutoBackupLookbackDays: Int {
        max(1, int(forKey: "CLOUD_RAW_TRAJECTORY_AUTO_BACKUP_LOOKBACK_DAYS"))
    }
    
    var tagInheritanceDistance: Double {
        double(forKey: "TAG_INHERITANCE_DISTANCE")
    }

    var timelineOverlapTimeTolerance: Double {
        double(forKey: "TIMELINE_OVERLAP_TIME_TOLERANCE")
    }
    
    var timelineOverlapDistanceTolerance: Double {
        double(forKey: "TIMELINE_OVERLAP_DISTANCE_TOLERANCE")
    }

    var uiDebounceIntervalNS: UInt64 {
        uint64(forKey: "UI_DEBOUNCE_INTERVAL_NS")
    }

    var gapFillingMaxDistance: Double {
        double(forKey: "GAP_FILLING_MAX_DISTANCE")
    }
    
    var habitAnalysisAccuracyThreshold: Double {
        double(forKey: "HABIT_ANALYSIS_ACCURACY_THRESHOLD")
    }
    
    var samePlaceMergeBonusThreshold: Double {
        double(forKey: "SAME_PLACE_MERGE_BONUS_THRESHOLD")
    }
    
    var samePlaceMergeGapThreshold: Double {
        double(forKey: "SAME_PLACE_MERGE_GAP_THRESHOLD")
    }

    var physicalMaxSpeedThreshold: Double {
        double(forKey: "PHYSICAL_MAX_SPEED_THRESHOLD")
    }

    var stationaryDiameterThreshold: Double {
        double(forKey: "STATIONARY_DIAMETER_THRESHOLD")
    }

    var stayExitDistanceThreshold: Double {
        double(forKey: "STAY_EXIT_DISTANCE_THRESHOLD")
    }

    var stationaryDetectionMaxDiameter: Double {
        double(forKey: "STATIONARY_DETECTION_MAX_DIAMETER")
    }

    var stationaryDetectionDurationThreshold: Double {
        double(forKey: "STATIONARY_DETECTION_DURATION_THRESHOLD")
    }

    var transportFinalizeMinDistance: Double {
        double(forKey: "TRANSPORT_FINALIZE_MIN_DISTANCE")
    }

    var speedThresholdStationary: Double {
        double(forKey: "SPEED_THRESHOLD_STATIONARY")
    }

    var transportGapBreakThreshold: Double {
        double(forKey: "TRANSPORT_GAP_BREAK_THRESHOLD")
    }

    var dormantStayMaxGapDuration: Double { double(forKey: "DORMANT_STAY_MAX_GAP_DURATION") }
    var dormantStayMinObservedDuration: Double { double(forKey: "DORMANT_STAY_MIN_OBSERVED_DURATION") }
    var dormantStayClusterRadius: Double { double(forKey: "DORMANT_STAY_CLUSTER_RADIUS") }
    var dormantStayMaxAccuracy: Double { double(forKey: "DORMANT_STAY_MAX_ACCURACY") }
    var dormantStayMaxOutliers: Int { int(forKey: "DORMANT_STAY_MAX_OUTLIERS") }

    var transportDepartureSpeedSampleDuration: Double {
        double(forKey: "TRANSPORT_DEPARTURE_SPEED_SAMPLE_DURATION")
    }

    var transportDepartureMinimumSpeed: Double {
        double(forKey: "TRANSPORT_DEPARTURE_MINIMUM_SPEED")
    }

    var transportDepartureMaximumBackfillDuration: Double {
        double(forKey: "TRANSPORT_DEPARTURE_MAXIMUM_BACKFILL_DURATION")
    }

    var transportDepartureBackfillFraction: Double {
        double(forKey: "TRANSPORT_DEPARTURE_BACKFILL_FRACTION")
    }

    var transportUnobservedMinSpeed: Double {
        double(forKey: "TRANSPORT_UNOBSERVED_MIN_SPEED")
    }

    var driftRatioThreshold: Double {
        double(forKey: "DRIFT_RATIO_THRESHOLD")
    }

    var transportDetectionSegmentDuration: Double {
        double(forKey: "TRANSPORT_DETECTION_SEGMENT_DURATION")
    }

    var transportTypeChangeDurationThreshold: Double {
        double(forKey: "TRANSPORT_TYPE_CHANGE_DURATION_THRESHOLD")
    }
    
    var photoLinkingMaxDistance: Double {
        double(forKey: "PHOTO_LINKING_MAX_DISTANCE")
    }
    
    var appGroupID: String {
        string(forKey: "APP_GROUP_ID")
    }

    var aptabaseAppKey: String {
        string(forKey: "APTABASE_APP_KEY")
    }

    var pedometerMinMovingStepDelta: Int {
        int(forKey: "PEDOMETER_MIN_MOVING_STEP_DELTA")
    }

    var pedometerStartupLookback: Double {
        double(forKey: "PEDOMETER_STARTUP_LOOKBACK")
    }

    // MARK: - LocationManager tuning

    var maxGPSAccuracyFilter: Double {
        double(forKey: "MAX_GPS_ACCURACY_FILTER")
    }

    var departureBoostDuration: Double {
        double(forKey: "DEPARTURE_BOOST_DURATION")
    }

    var footprintMinSampleInterval: Double {
        double(forKey: "FOOTPRINT_MIN_SAMPLE_INTERVAL")
    }

    var rawStationaryDuplicateDistance: Double {
        double(forKey: "RAW_STATIONARY_DUPLICATE_DISTANCE")
    }

    var rawStationaryExactDuplicateDistance: Double {
        double(forKey: "RAW_STATIONARY_EXACT_DUPLICATE_DISTANCE")
    }

    var rawStationaryMaxAccuracy: Double {
        double(forKey: "RAW_STATIONARY_MAX_ACCURACY")
    }

    var rawStationaryHeartbeatInterval: Double {
        double(forKey: "RAW_STATIONARY_HEARTBEAT_INTERVAL")
    }

    var reportedHighSpeedThreshold: Double {
        double(forKey: "REPORTED_HIGH_SPEED_THRESHOLD")
    }

    var driftAccuracyDegradationRatio: Double {
        double(forKey: "DRIFT_ACCURACY_DEGRADATION_RATIO")
    }

    var driftAccuracyAbsoluteFloor: Double {
        double(forKey: "DRIFT_ACCURACY_ABSOLUTE_FLOOR")
    }

    var stationaryDwellDuration: Double {
        double(forKey: "STATIONARY_DWELL_DURATION")
    }

    var stationaryDwellDistance: Double {
        double(forKey: "STATIONARY_DWELL_DISTANCE")
    }

    var stationaryDwellSpeed: Double {
        double(forKey: "STATIONARY_DWELL_SPEED")
    }

    var lowPowerDwellDuration: Double {
        double(forKey: "LOW_POWER_DWELL_DURATION")
    }

    var lowPowerDwellDistance: Double {
        double(forKey: "LOW_POWER_DWELL_DISTANCE")
    }

    var lowPowerSampleInterval: Double {
        double(forKey: "LOW_POWER_SAMPLE_INTERVAL")
    }

    var lowPowerWindowGracePeriod: Double {
        double(forKey: "LOW_POWER_WINDOW_GRACE_PERIOD")
    }

    var lowPowerClusterFraction: Double {
        double(forKey: "LOW_POWER_CLUSTER_FRACTION")
    }

    var automaticStationaryWatchAccuracy: Double { double(forKey: "AUTOMATIC_STATIONARY_WATCH_ACCURACY") }
    var automaticStationaryWatchDistanceFilter: Double { double(forKey: "AUTOMATIC_STATIONARY_WATCH_DISTANCE_FILTER") }
    var lowPowerDepartureSpeed: Double { double(forKey: "LOW_POWER_DEPARTURE_SPEED") }
    var lowPowerDepartureAccuracy: Double { double(forKey: "LOW_POWER_DEPARTURE_ACCURACY") }
    var lowPowerDepartureDistanceFloor: Double { double(forKey: "LOW_POWER_DEPARTURE_DISTANCE_FLOOR") }
    var lowPowerDepartureAccuracyRatio: Double { double(forKey: "LOW_POWER_DEPARTURE_ACCURACY_RATIO") }

    var currentStayRefreshInterval: Double {
        double(forKey: "CURRENT_STAY_REFRESH_INTERVAL")
    }

    var liveActivityRecoveryRetryInterval: Double {
        double(forKey: "LIVE_ACTIVITY_RECOVERY_RETRY_INTERVAL")
    }

    var stationaryLocationProbeDuration: Double {
        double(forKey: "STATIONARY_LOCATION_PROBE_DURATION")
    }

    var stationaryLocationSampleInterval: Double {
        double(forKey: "STATIONARY_LOCATION_SAMPLE_INTERVAL")
    }

    var lowPowerStrictDwellDuration: Double {
        double(forKey: "LOW_POWER_STRICT_DWELL_DURATION")
    }

    var lowPowerStrictDwellDistance: Double {
        double(forKey: "LOW_POWER_STRICT_DWELL_DISTANCE")
    }

    var lowPowerStrictClusterFraction: Double {
        double(forKey: "LOW_POWER_STRICT_CLUSTER_FRACTION")
    }

    var uiMovingHoldDuration: Double {
        double(forKey: "UI_MOVING_HOLD_DURATION")
    }

    var currentLocationFreshnessThreshold: Double {
        double(forKey: "CURRENT_LOCATION_FRESHNESS_THRESHOLD")
    }

    var activityContinuationTolerance: Double {
        double(forKey: "ACTIVITY_CONTINUATION_TOLERANCE")
    }

    var currentTransportLookback: Double {
        double(forKey: "CURRENT_TRANSPORT_LOOKBACK")
    }

    var watchMovingSpeedSyncInterval: Double {
        double(forKey: "WATCH_MOVING_SPEED_SYNC_INTERVAL")
    }

    var geocodeHighSpeedThreshold: Double {
        double(forKey: "GEOCODE_HIGH_SPEED_THRESHOLD")
    }

    var geocodeThrottleDistanceHighSpeed: Double {
        double(forKey: "GEOCODE_THROTTLE_DISTANCE_HIGH_SPEED")
    }

    var geocodeThrottleDistanceNormal: Double {
        double(forKey: "GEOCODE_THROTTLE_DISTANCE_NORMAL")
    }

    var regionReuseDistanceThreshold: Double {
        double(forKey: "REGION_REUSE_DISTANCE_THRESHOLD")
    }

    var stationaryWakeupRegionRadius: Double {
        double(forKey: "STATIONARY_WAKEUP_REGION_RADIUS")
    }

    var departureHighSpeedDistance: Double {
        double(forKey: "DEPARTURE_HIGH_SPEED_DISTANCE")
    }

    var departureAccuracyThreshold: Double {
        double(forKey: "DEPARTURE_ACCURACY_THRESHOLD")
    }

    var departureDistanceThreshold: Double {
        double(forKey: "DEPARTURE_DISTANCE_THRESHOLD")
    }

    var departureLongStayDuration: Double {
        double(forKey: "DEPARTURE_LONG_STAY_DURATION")
    }

    var departureDriftResistantFloor: Double {
        double(forKey: "DEPARTURE_DRIFT_RESISTANT_FLOOR")
    }

    var departureDriftResistantRatio: Double {
        double(forKey: "DEPARTURE_DRIFT_RESISTANT_RATIO")
    }

    var departureConfirmationMinProgress: Double {
        double(forKey: "DEPARTURE_CONFIRMATION_MIN_PROGRESS")
    }

    var departureConfirmationMinInterval: Double {
        double(forKey: "DEPARTURE_CONFIRMATION_MIN_INTERVAL")
    }

    var departureConfirmationMaxInterval: Double {
        double(forKey: "DEPARTURE_CONFIRMATION_MAX_INTERVAL")
    }

    var departureConfirmationMinAverageSpeed: Double {
        double(forKey: "DEPARTURE_CONFIRMATION_MIN_AVERAGE_SPEED")
    }

    var movingRecoveryGapThreshold: Double {
        double(forKey: "MOVING_RECOVERY_GAP_THRESHOLD")
    }

    var recoveryBoostThrottleInterval: Double {
        double(forKey: "RECOVERY_BOOST_THROTTLE_INTERVAL")
    }

    var stationaryProbeMinDuration: Double {
        double(forKey: "STATIONARY_PROBE_MIN_DURATION")
    }

    var stationaryProbeInterval: Double {
        double(forKey: "STATIONARY_PROBE_INTERVAL")
    }

    var timelineSiftDebounceInterval: Double {
        double(forKey: "TIMELINE_SIFT_DEBOUNCE_INTERVAL")
    }

    var movingTimelineSiftInterval: Double {
        double(forKey: "MOVING_TIMELINE_SIFT_INTERVAL")
    }

    var liveMergeTaskDelay: Double {
        double(forKey: "LIVE_MERGE_TASK_DELAY")
    }

    var startTrackingDebounceInterval: Double {
        double(forKey: "START_TRACKING_DEBOUNCE_INTERVAL")
    }

    var mergeRecentFootprintsLookback: Double {
        double(forKey: "MERGE_RECENT_FOOTPRINTS_LOOKBACK")
    }

    var splitClusterRadiusCap: Double {
        double(forKey: "SPLIT_CLUSTER_RADIUS_CAP")
    }

    var splitClusterRadiusRatio: Double {
        double(forKey: "SPLIT_CLUSTER_RADIUS_RATIO")
    }

    var splitClusterMinPoints: Int {
        int(forKey: "SPLIT_CLUSTER_MIN_POINTS")
    }

    var ongoingAIAnalysisInterval: Double {
        double(forKey: "ONGOING_AI_ANALYSIS_INTERVAL")
    }

    var activityExtensionAccuracyThreshold: Double {
        double(forKey: "ACTIVITY_EXTENSION_ACCURACY_THRESHOLD")
    }

    var placeMatchDistanceThreshold: Double {
        double(forKey: "PLACE_MATCH_DISTANCE_THRESHOLD")
    }

    var longTimeNoSeeDays: Int {
        int(forKey: "LONG_TIME_NO_SEE_DAYS")
    }

    var newPlaceMinDuration: Double {
        double(forKey: "NEW_PLACE_MIN_DURATION")
    }

    var longTimeNoSeeMinDuration: Double {
        double(forKey: "LONG_TIME_NO_SEE_MIN_DURATION")
    }

    var pastMemoriesCheckHour: Int {
        int(forKey: "PAST_MEMORIES_CHECK_HOUR")
    }

    var pastMemoryBannerDelay: TimeInterval {
        double(forKey: "PAST_MEMORY_BANNER_DELAY_SECONDS")
    }

    var reviewMemoryLongStayMinDuration: Double {
        double(forKey: "REVIEW_MEMORY_LONG_STAY_MIN_DURATION")
    }

    var reviewMemoryPhotoMinCount: Int {
        int(forKey: "REVIEW_MEMORY_PHOTO_MIN_COUNT")
    }

    var reviewMemoryFirstVisitPhotoMinCount: Int {
        int(forKey: "REVIEW_MEMORY_FIRST_VISIT_PHOTO_MIN_COUNT")
    }

    var reviewMemoryFrequentVisitMinCount: Int {
        int(forKey: "REVIEW_MEMORY_FREQUENT_VISIT_MIN_COUNT")
    }

    var reviewMemoryUnusualDurationRatio: Double {
        double(forKey: "REVIEW_MEMORY_UNUSUAL_DURATION_RATIO")
    }

    var reviewMemoryMinimumScore: Double {
        double(forKey: "REVIEW_MEMORY_MINIMUM_SCORE")
    }

    var reviewMemoryBusyDayMinLegs: Int {
        int(forKey: "REVIEW_MEMORY_BUSY_DAY_MIN_LEGS")
    }

    var reviewMemoryBusyDayMaxStaySeconds: Double {
        double(forKey: "REVIEW_MEMORY_BUSY_DAY_MAX_STAY_SECONDS")
    }

    var reviewMemoryDailyVarietyMinCount: Int {
        int(forKey: "REVIEW_MEMORY_DAILY_VARIETY_MIN_COUNT")
    }

    var reviewMemoryMaximumCount: Int {
        int(forKey: "REVIEW_MEMORY_MAXIMUM_COUNT")
    }

    var reviewMemoryCarouselInterval: Double {
        double(forKey: "REVIEW_MEMORY_CAROUSEL_INTERVAL")
    }

    var reviewMemoryCarouselAnimationDuration: Double {
        double(forKey: "REVIEW_MEMORY_CAROUSEL_ANIMATION_DURATION")
    }

    var reviewMemoryTravelDistanceMin: Double {
        double(forKey: "REVIEW_MEMORY_TRAVEL_DISTANCE_MIN")
    }

    var reviewMemoryWalkDistanceMin: Double {
        double(forKey: "REVIEW_MEMORY_WALK_DISTANCE_MIN")
    }

    var reviewMemoryDiverseTransportMinCount: Int {
        int(forKey: "REVIEW_MEMORY_DIVERSE_TRANSPORT_MIN_COUNT")
    }

    var reviewPhotoImportSuggestionMaxFootprints: Int {
        int(forKey: "REVIEW_PHOTO_IMPORT_SUGGESTION_MAX_FOOTPRINTS")
    }

    var reviewLast7DaysCacheRefreshDays: Int {
        int(forKey: "REVIEW_LAST_7_DAYS_CACHE_REFRESH_DAYS")
    }

    var reviewLast30DaysCacheRefreshDays: Int {
        int(forKey: "REVIEW_LAST_30_DAYS_CACHE_REFRESH_DAYS")
    }

    var reviewLast90DaysCacheRefreshDays: Int {
        int(forKey: "REVIEW_LAST_90_DAYS_CACHE_REFRESH_DAYS")
    }

    var reviewLastYearCacheRefreshDays: Int {
        int(forKey: "REVIEW_LAST_YEAR_CACHE_REFRESH_DAYS")
    }

    var reviewRangeCacheMemoryCount: Int {
        int(forKey: "REVIEW_RANGE_CACHE_MEMORY_COUNT")
    }

    var reviewRangeCacheMemoryLimitBytes: Int {
        int(forKey: "REVIEW_RANGE_CACHE_MEMORY_LIMIT_MB") * 1024 * 1024
    }

    var reviewMapTrajectoryBaseCellDegrees: Double {
        double(forKey: "REVIEW_MAP_TRAJECTORY_BASE_CELL_DEGREES")
    }

    var mapTransportIconMergeDiameterRatio: Double {
        double(forKey: "MAP_TRANSPORT_ICON_MERGE_DIAMETER_RATIO")
    }

    var reviewPlacePhotoPreviewCount: Int {
        int(forKey: "REVIEW_PLACE_PHOTO_PREVIEW_COUNT")
    }

    // MARK: - TimelineBuilder tuning

    var stationaryDetectionMinPoints: Int {
        int(forKey: "STATIONARY_DETECTION_MIN_POINTS")
    }

    var stationaryDetectionSamplingInterval: Int {
        int(forKey: "STATIONARY_DETECTION_SAMPLING_INTERVAL")
    }

    var stationaryDetectionWindowSize: Int {
        int(forKey: "STATIONARY_DETECTION_WINDOW_SIZE")
    }

    var transportTypeDetectionMinPoints: Int {
        int(forKey: "TRANSPORT_TYPE_DETECTION_MIN_POINTS")
    }

    var transportTypeDetectionSamplingInterval: Int {
        int(forKey: "TRANSPORT_TYPE_DETECTION_SAMPLING_INTERVAL")
    }

    var transportTypeWindowSize: Int {
        int(forKey: "TRANSPORT_TYPE_WINDOW_SIZE")
    }

    var transportTypeWindowMinPoints: Int {
        int(forKey: "TRANSPORT_TYPE_WINDOW_MIN_POINTS")
    }

    var transportFinalizeMinPoints: Int {
        int(forKey: "TRANSPORT_FINALIZE_MIN_POINTS")
    }

    var gapMinDurationThreshold: Double {
        double(forKey: "GAP_MIN_DURATION_THRESHOLD")
    }

    var transportAutomotiveMinAverageSpeedKmh: Double {
        double(forKey: "TRANSPORT_AUTOMOTIVE_MIN_AVERAGE_SPEED_KMH")
    }

    var transportMaxReasonableSpeed: Double {
        double(forKey: "TRANSPORT_MAX_REASONABLE_SPEED")
    }

    var routeSimplifyTier1Duration: Double {
        double(forKey: "ROUTE_SIMPLIFY_TIER1_DURATION")
    }

    var routeSimplifyTier1Tolerance: Double {
        double(forKey: "ROUTE_SIMPLIFY_TIER1_TOLERANCE")
    }

    var routeSimplifyTier2Duration: Double {
        double(forKey: "ROUTE_SIMPLIFY_TIER2_DURATION")
    }

    var routeSimplifyTier2Tolerance: Double {
        double(forKey: "ROUTE_SIMPLIFY_TIER2_TOLERANCE")
    }

    var routeSimplifyTier3Duration: Double {
        double(forKey: "ROUTE_SIMPLIFY_TIER3_DURATION")
    }

    var routeSimplifyTier3Tolerance: Double {
        double(forKey: "ROUTE_SIMPLIFY_TIER3_TOLERANCE")
    }

    var routeSimplifyDefaultTolerance: Double {
        double(forKey: "ROUTE_SIMPLIFY_DEFAULT_TOLERANCE")
    }

    var gapFillReconnectDistance: Double {
        double(forKey: "GAP_FILL_RECONNECT_DISTANCE")
    }

    var pathLoopDisplacementThreshold: Double {
        double(forKey: "PATH_LOOP_DISPLACEMENT_THRESHOLD")
    }

    var pathLoopRatioThreshold: Double {
        double(forKey: "PATH_LOOP_RATIO_THRESHOLD")
    }

    var pathLoopDistanceThreshold: Double {
        double(forKey: "PATH_LOOP_DISTANCE_THRESHOLD")
    }

    var transportShortHighSpeedDuration: Double {
        double(forKey: "TRANSPORT_SHORT_HIGH_SPEED_DURATION")
    }

    var transportShortHighSpeedSpeed: Double {
        double(forKey: "TRANSPORT_SHORT_HIGH_SPEED_SPEED")
    }

    var transportMergeTimeGap: Double {
        double(forKey: "TRANSPORT_MERGE_TIME_GAP")
    }

    var transportMergeDistance: Double {
        double(forKey: "TRANSPORT_MERGE_DISTANCE")
    }

    var habitDecayHalfLifeDays: Double {
        double(forKey: "HABIT_DECAY_HALF_LIFE_DAYS")
    }

    var walkingSanityMinDistance: Double {
        double(forKey: "WALKING_SANITY_MIN_DISTANCE")
    }

    var walkingImpossibleSpeed: Double {
        double(forKey: "WALKING_IMPOSSIBLE_SPEED")
    }

    var walkingMinStepsPerMinute: Double {
        double(forKey: "WALKING_MIN_STEPS_PER_MINUTE")
    }

    var walkingMinStepCount: Int {
        int(forKey: "WALKING_MIN_STEP_COUNT")
    }

    var walkingSuspiciousSpeed: Double {
        double(forKey: "WALKING_SUSPICIOUS_SPEED")
    }

    var transportRepairFallbackPointCount: Int {
        int(forKey: "TRANSPORT_REPAIR_FALLBACK_POINT_COUNT")
    }

    var reconstructionBoundaryTolerance: Double {
        double(forKey: "RECONSTRUCTION_BOUNDARY_TOLERANCE")
    }

    var timelineRebuildMinRawPoints: Int { int(forKey: "TIMELINE_REBUILD_MIN_RAW_POINTS") }

    var overlapMinDuration: Double {
        double(forKey: "OVERLAP_MIN_DURATION")
    }

    var overlapMinRatio: Double {
        double(forKey: "OVERLAP_MIN_RATIO")
    }

    var gapSliverThreshold: Double {
        double(forKey: "GAP_SLIVER_THRESHOLD")
    }

    var fullDayCoverageGapThreshold: Double {
        double(forKey: "FULL_DAY_COVERAGE_GAP_THRESHOLD")
    }

    var transportAdjacencyTolerance: Double {
        double(forKey: "TRANSPORT_ADJACENCY_TOLERANCE")
    }

    var transportMergeGapTolerance: Double {
        double(forKey: "TRANSPORT_MERGE_GAP_TOLERANCE")
    }

    var shortGapThreshold: Double {
        double(forKey: "SHORT_GAP_THRESHOLD")
    }

    var minKeptSegmentDuration: Double {
        double(forKey: "MIN_KEPT_SEGMENT_DURATION")
    }

    var transportOverlapRatioThreshold: Double {
        double(forKey: "TRANSPORT_OVERLAP_RATIO_THRESHOLD")
    }

    var transportMatchTimeTolerance: Double {
        double(forKey: "TRANSPORT_MATCH_TIME_TOLERANCE")
    }

    var roundTripIntervalGap: Double {
        double(forKey: "ROUND_TRIP_INTERVAL_GAP")
    }

    var roundTripMinLegLength: Double {
        double(forKey: "ROUND_TRIP_MIN_LEG_LENGTH")
    }

    var roundTripEndpointTolerance: Double {
        double(forKey: "ROUND_TRIP_ENDPOINT_TOLERANCE")
    }

    var routeCoverageMinRatio: Double {
        double(forKey: "ROUTE_COVERAGE_MIN_RATIO")
    }

    var routeCoverageHighRatio: Double {
        double(forKey: "ROUTE_COVERAGE_HIGH_RATIO")
    }

    var tailClusterMinPoints: Int {
        int(forKey: "TAIL_CLUSTER_MIN_POINTS")
    }

    var maxTailDuration: Double {
        double(forKey: "MAX_TAIL_DURATION")
    }

    // MARK: - Other services tuning

    var cloudPeriodicSyncInterval: Double {
        double(forKey: "CLOUD_PERIODIC_SYNC_INTERVAL")
    }

    var widgetInferredRouteDistanceThreshold: Double {
        double(forKey: "WIDGET_INFERRED_ROUTE_DISTANCE_THRESHOLD")
    }

    var widgetTodaySyncMinInterval: Double {
        double(forKey: "WIDGET_TODAY_SYNC_MIN_INTERVAL")
    }

    var widgetHistorySyncMinInterval: Double {
        double(forKey: "WIDGET_HISTORY_SYNC_MIN_INTERVAL")
    }

    var dedupSameNameDistanceThreshold: Double {
        double(forKey: "DEDUP_SAME_NAME_DISTANCE_THRESHOLD")
    }

    var dedupTransportTimeTolerance: Double {
        double(forKey: "DEDUP_TRANSPORT_TIME_TOLERANCE")
    }
}
