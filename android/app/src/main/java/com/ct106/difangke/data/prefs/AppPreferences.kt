package com.ct106.difangke.data.prefs

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.*
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.first

private val Context.dataStore: DataStore<Preferences> by preferencesDataStore(name = "dfk_prefs")

/**
 * 应用首选项（对应 iOS UserDefaults + @AppStorage）
 * 使用 DataStore Preferences 实现响应式偏好存储
 */
class AppPreferences(private val context: Context) {

    companion object {
        val KEY_IS_FIRST_LAUNCH = booleanPreferencesKey("isFirstLaunch")
        val KEY_HAS_LAUNCHED_BEFORE = booleanPreferencesKey("hasLaunchedBefore")
        val KEY_IS_TRACKING_ENABLED = booleanPreferencesKey("isTrackingEnabled")
        val KEY_IS_AI_ENABLED = booleanPreferencesKey("isAiAssistantEnabled")
        val KEY_AI_SERVICE_TYPE = stringPreferencesKey("aiServiceType")
        val KEY_CUSTOM_AI_URL = stringPreferencesKey("customAiUrl")
        val KEY_CUSTOM_AI_KEY = stringPreferencesKey("customAiKey")
        val KEY_CUSTOM_AI_MODEL = stringPreferencesKey("customAiModel")
        val KEY_IS_DAILY_NOTIFICATION_ENABLED = booleanPreferencesKey("isDailyNotificationEnabled")
        val KEY_IS_HIGHLIGHT_NOTIFICATION_ENABLED = booleanPreferencesKey("isHighlightNotificationEnabled")
        val KEY_IS_PAST_MEMORIES_NOTIFICATION_ENABLED = booleanPreferencesKey("isPastMemoriesNotificationEnabled")
        val KEY_NOTIFICATION_HOUR = intPreferencesKey("dailyNotificationHour")
        val KEY_NOTIFICATION_MINUTE = intPreferencesKey("dailyNotificationMinute")
        val KEY_HAS_SEEDED_DEFAULT_DATA = booleanPreferencesKey("hasSeededDefaultData")
        val KEY_HAS_SWIPED = booleanPreferencesKey("hasSwiped")
        val KEY_IS_GUIDE_DISMISSED = booleanPreferencesKey("isGuideDismissed")
        val KEY_IS_NOTIFICATION_GUIDE_DISMISSED = booleanPreferencesKey("isNotificationGuideDismissed")
        val KEY_LAST_MIDNIGHT_SIFT = longPreferencesKey("lastMidnightSift")
        
        // --- 正在进行的停留状态 (对应 iOS pending_lat/lng/time) ---
        val KEY_PENDING_STAY_LAT = doublePreferencesKey("pending_stay_lat")
        val KEY_PENDING_STAY_LON = doublePreferencesKey("pending_stay_lon")
        val KEY_PENDING_STAY_START_TIME = longPreferencesKey("pending_stay_start_time")
        val KEY_PENDING_STAY_ADDRESS = stringPreferencesKey("pending_stay_address")
        val KEY_PENDING_STAY_PLACE_OVERRIDE_ID = stringPreferencesKey("pending_stay_place_override_id")
        
        val KEY_LOCATION_ACCURACY_MODE = stringPreferencesKey("locationAccuracyMode")
        val KEY_IS_LIVE_NOTIFICATION_ENABLED = booleanPreferencesKey("isLiveNotificationEnabled")
        val KEY_TRIP_INTRO_COMPLETED = booleanPreferencesKey("tripIntroductionCompleted")
        val KEY_REVIEW_INTRO_COMPLETED = booleanPreferencesKey("reviewIntroductionCompleted")
        val KEY_REVIEW_PHOTO_IMPORT_SUGGESTION_SHOWN = booleanPreferencesKey("reviewPhotoImportSuggestionShown")
        /** Identifier of the past-memory card the user explicitly hid. */
        val KEY_REVIEW_DISMISSED_PAST_MEMORY_ID = stringPreferencesKey("reviewDismissedPastMemoryID")
        val KEY_TRIP_AUTOMATIC_RECOGNITION = booleanPreferencesKey("tripAutomaticRecognitionEnabled")
        val KEY_TRIP_SCAN_RUNNING = booleanPreferencesKey("tripScanRunning")
        val KEY_TRIP_SCAN_CURSOR = longPreferencesKey("tripScanCursor")
        val KEY_TRIP_SCAN_PENDING = stringPreferencesKey("tripScanPendingAwaySegment")
        val KEY_TRIP_SUPPRESSED_RANGES = stringPreferencesKey("tripSuppressedAutomaticDateRanges")
    }

    // ── Flows（响应式读取）──────────────────────────────────────────
    val isTrackingEnabled: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_TRACKING_ENABLED] ?: true
    }
    val locationAccuracyMode: Flow<String> = context.dataStore.data.map {
        it[KEY_LOCATION_ACCURACY_MODE] ?: "automatic"
    }
    val isAiEnabled: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_AI_ENABLED] ?: false
    }
    val aiServiceType: Flow<String> = context.dataStore.data.map {
        it[KEY_AI_SERVICE_TYPE] ?: "public"
    }
    val isDailyNotificationEnabled: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_DAILY_NOTIFICATION_ENABLED] ?: true
    }
    val isHighlightNotificationEnabled: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_HIGHLIGHT_NOTIFICATION_ENABLED] ?: true
    }
    val isPastMemoriesNotificationEnabled: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_PAST_MEMORIES_NOTIFICATION_ENABLED] ?: true
    }
    val notificationHour: Flow<Int> = context.dataStore.data.map {
        it[KEY_NOTIFICATION_HOUR] ?: 21
    }
    val notificationMinute: Flow<Int> = context.dataStore.data.map {
        it[KEY_NOTIFICATION_MINUTE] ?: 0
    }
    val hasSwiped: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_HAS_SWIPED] ?: false
    }
    val isGuideDismissed: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_GUIDE_DISMISSED] ?: false
    }
    val isNotificationGuideDismissed: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_NOTIFICATION_GUIDE_DISMISSED] ?: false
    }
    val tripIntroductionCompleted: Flow<Boolean> = context.dataStore.data.map { it[KEY_TRIP_INTRO_COMPLETED] ?: false }
    val reviewIntroductionCompleted: Flow<Boolean> = context.dataStore.data.map { it[KEY_REVIEW_INTRO_COMPLETED] ?: false }
    val reviewPhotoImportSuggestionShown: Flow<Boolean> = context.dataStore.data.map { it[KEY_REVIEW_PHOTO_IMPORT_SUGGESTION_SHOWN] ?: false }
    val reviewDismissedPastMemoryID: Flow<String?> = context.dataStore.data.map { it[KEY_REVIEW_DISMISSED_PAST_MEMORY_ID] }
    val tripAutomaticRecognitionEnabled: Flow<Boolean> = context.dataStore.data.map { it[KEY_TRIP_AUTOMATIC_RECOGNITION] ?: false }
    val tripScanRunning: Flow<Boolean> = context.dataStore.data.map { it[KEY_TRIP_SCAN_RUNNING] ?: false }

    // ── Suspend 写入 ──────────────────────────────────────────────
    suspend fun setTrackingEnabled(enabled: Boolean) =
        context.dataStore.edit { it[KEY_IS_TRACKING_ENABLED] = enabled }

    suspend fun setLocationAccuracyMode(mode: String) =
        context.dataStore.edit { it[KEY_LOCATION_ACCURACY_MODE] = mode }

    suspend fun setAiEnabled(enabled: Boolean) =
        context.dataStore.edit { it[KEY_IS_AI_ENABLED] = enabled }

    suspend fun setAiServiceType(type: String) =
        context.dataStore.edit { it[KEY_AI_SERVICE_TYPE] = type }

    suspend fun setCustomAiUrl(url: String) =
        context.dataStore.edit { it[KEY_CUSTOM_AI_URL] = url }

    suspend fun setCustomAiKey(key: String) =
        context.dataStore.edit { it[KEY_CUSTOM_AI_KEY] = key }

    suspend fun setCustomAiModel(model: String) =
        context.dataStore.edit { it[KEY_CUSTOM_AI_MODEL] = model }

    suspend fun setDailyNotificationEnabled(enabled: Boolean) =
        context.dataStore.edit { it[KEY_IS_DAILY_NOTIFICATION_ENABLED] = enabled }

    suspend fun setHighlightNotificationEnabled(enabled: Boolean) =
        context.dataStore.edit { it[KEY_IS_HIGHLIGHT_NOTIFICATION_ENABLED] = enabled }

    suspend fun setPastMemoriesNotificationEnabled(enabled: Boolean) =
        context.dataStore.edit { it[KEY_IS_PAST_MEMORIES_NOTIFICATION_ENABLED] = enabled }

    suspend fun setNotificationTime(hour: Int, minute: Int) =
        context.dataStore.edit {
            it[KEY_NOTIFICATION_HOUR] = hour
            it[KEY_NOTIFICATION_MINUTE] = minute
        }

    suspend fun setHasSeededDefaultData(seeded: Boolean) =
        context.dataStore.edit { it[KEY_HAS_SEEDED_DEFAULT_DATA] = seeded }

    suspend fun setHasSwiped(swiped: Boolean) =
        context.dataStore.edit { it[KEY_HAS_SWIPED] = swiped }

    suspend fun setGuideDismissed(dismissed: Boolean) =
        context.dataStore.edit { it[KEY_IS_GUIDE_DISMISSED] = dismissed }

    suspend fun setNotificationGuideDismissed(dismissed: Boolean) =
        context.dataStore.edit { it[KEY_IS_NOTIFICATION_GUIDE_DISMISSED] = dismissed }

    suspend fun setTripIntroductionCompleted(completed: Boolean) = context.dataStore.edit { it[KEY_TRIP_INTRO_COMPLETED] = completed }
    suspend fun setReviewIntroductionCompleted(completed: Boolean) = context.dataStore.edit { it[KEY_REVIEW_INTRO_COMPLETED] = completed }
    suspend fun setReviewPhotoImportSuggestionShown(shown: Boolean) = context.dataStore.edit { it[KEY_REVIEW_PHOTO_IMPORT_SUGGESTION_SHOWN] = shown }
    suspend fun setReviewDismissedPastMemoryID(id: String?) = context.dataStore.edit {
        if (id == null) it.remove(KEY_REVIEW_DISMISSED_PAST_MEMORY_ID) else it[KEY_REVIEW_DISMISSED_PAST_MEMORY_ID] = id
    }
    suspend fun setTripAutomaticRecognitionEnabled(enabled: Boolean) = context.dataStore.edit { it[KEY_TRIP_AUTOMATIC_RECOGNITION] = enabled }
    suspend fun setTripScanRunning(running: Boolean) = context.dataStore.edit { it[KEY_TRIP_SCAN_RUNNING] = running }
    suspend fun getTripScanCursor(): Long? = context.dataStore.data.map { it[KEY_TRIP_SCAN_CURSOR] }.first()
    suspend fun setTripScanCursor(value: Long) = context.dataStore.edit { it[KEY_TRIP_SCAN_CURSOR] = value }
    suspend fun getTripScanPending(): String? = context.dataStore.data.map { it[KEY_TRIP_SCAN_PENDING] }.first()
    suspend fun setTripScanPending(value: String?) = context.dataStore.edit {
        if (value == null) it.remove(KEY_TRIP_SCAN_PENDING) else it[KEY_TRIP_SCAN_PENDING] = value
    }
    suspend fun getTripSuppressedRanges(): String? = context.dataStore.data.map { it[KEY_TRIP_SUPPRESSED_RANGES] }.first()
    suspend fun setTripSuppressedRanges(value: String?) = context.dataStore.edit {
        if (value == null) it.remove(KEY_TRIP_SUPPRESSED_RANGES) else it[KEY_TRIP_SUPPRESSED_RANGES] = value
    }
    suspend fun clearTripSuppressedRanges() = context.dataStore.edit { it.remove(KEY_TRIP_SUPPRESSED_RANGES) }
    suspend fun getTripRouteOptionIndex(stopID: String): Int = context.dataStore.data
        .map { it[intPreferencesKey("tripRouteOptionIndex.$stopID")] ?: 0 }
        .first()
    suspend fun setTripRouteOptionIndex(stopID: String, index: Int?) = context.dataStore.edit {
        val key = intPreferencesKey("tripRouteOptionIndex.$stopID")
        if (index == null) it.remove(key) else it[key] = index.coerceAtLeast(0)
    }
    suspend fun resetTripScanState() = context.dataStore.edit {
        it.remove(KEY_TRIP_SCAN_CURSOR)
        it.remove(KEY_TRIP_SCAN_PENDING)
        it[KEY_TRIP_SCAN_RUNNING] = false
    }

    suspend fun setHasLaunchedBefore(launched: Boolean) =
        context.dataStore.edit { it[KEY_HAS_LAUNCHED_BEFORE] = launched }

    suspend fun setLastMidnightSift(timestamp: Long) =
        context.dataStore.edit { it[KEY_LAST_MIDNIGHT_SIFT] = timestamp }

    // --- 正在进行的停留状态存取 ---
    suspend fun savePendingStay(lat: Double?, lon: Double?, startTime: Long?, address: String?) =
        context.dataStore.edit {
            if (lat != null) it[KEY_PENDING_STAY_LAT] = lat else it.remove(KEY_PENDING_STAY_LAT)
            if (lon != null) it[KEY_PENDING_STAY_LON] = lon else it.remove(KEY_PENDING_STAY_LON)
            if (startTime != null) it[KEY_PENDING_STAY_START_TIME] = startTime else it.remove(KEY_PENDING_STAY_START_TIME)
            if (address != null) it[KEY_PENDING_STAY_ADDRESS] = address else it.remove(KEY_PENDING_STAY_ADDRESS)
        }

    suspend fun getPendingStayLat(): Double? = context.dataStore.data.map { it[KEY_PENDING_STAY_LAT] }.first()
    suspend fun getPendingStayLon(): Double? = context.dataStore.data.map { it[KEY_PENDING_STAY_LON] }.first()
    suspend fun getPendingStayStartTime(): Long? = context.dataStore.data.map { it[KEY_PENDING_STAY_START_TIME] }.first()
    suspend fun getPendingStayAddress(): String? = context.dataStore.data.map { it[KEY_PENDING_STAY_ADDRESS] }.first()

    /** A user-selected place applies only to the active stay, but must survive a service restart. */
    suspend fun setPendingStayPlaceOverride(placeID: String?) = context.dataStore.edit {
        if (placeID.isNullOrBlank()) it.remove(KEY_PENDING_STAY_PLACE_OVERRIDE_ID)
        else it[KEY_PENDING_STAY_PLACE_OVERRIDE_ID] = placeID
    }

    suspend fun getPendingStayPlaceOverride(): String? =
        context.dataStore.data.map { it[KEY_PENDING_STAY_PLACE_OVERRIDE_ID] }.first()

    // ── 同步/挂起读取（非响应式）────────────────────────────
    suspend fun getHasLaunchedBefore(): Boolean =
        context.dataStore.data.map { it[KEY_HAS_LAUNCHED_BEFORE] ?: false }.first()

    suspend fun getHasSeededDefaultData(): Boolean =
        context.dataStore.data.map { it[KEY_HAS_SEEDED_DEFAULT_DATA] ?: false }.first()

    suspend fun getCustomAiUrl(): String =
        context.dataStore.data.map { it[KEY_CUSTOM_AI_URL] ?: "" }.first().let { 
            if (it.isEmpty()) "https://api.openai.com/v1" else it
        }

    suspend fun getCustomAiKey(): String =
        context.dataStore.data.map { it[KEY_CUSTOM_AI_KEY] ?: "" }.first()

    suspend fun getCustomAiModel(): String =
        context.dataStore.data.map { it[KEY_CUSTOM_AI_MODEL] ?: "gpt-4o-mini" }.first()

    // ── 实时通知（对应 iOS isCurrentLiveActivityEnabled）──
    val isLiveNotificationEnabled: Flow<Boolean> = context.dataStore.data.map {
        it[KEY_IS_LIVE_NOTIFICATION_ENABLED] ?: true
    }
    suspend fun setLiveNotificationEnabled(enabled: Boolean) =
        context.dataStore.edit { it[KEY_IS_LIVE_NOTIFICATION_ENABLED] = enabled }
}
