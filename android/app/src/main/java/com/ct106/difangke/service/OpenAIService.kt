package com.ct106.difangke.service

import android.util.Log
import com.ct106.difangke.AppConfig
import com.ct106.difangke.DiFangKeApp
import androidx.compose.runtime.*
import com.ct106.difangke.data.db.entity.DailyInsightEntity
import com.ct106.difangke.data.db.entity.FootprintEntity
import com.ct106.difangke.data.db.entity.TransportRecordEntity
import com.google.gson.Gson
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.*

/**
 * 对应 iOS OpenAIService.swift
 */
class OpenAIService private constructor() {

    companion object {
        private const val TAG = "OpenAIService"
        val shared: OpenAIService by lazy { OpenAIService() }
        private val DATE_FMT = SimpleDateFormat("yyyy年M月d日", Locale.CHINA)
        private val TIME_FMT = SimpleDateFormat("HH:mm", Locale.CHINA)
    }

    private val gson = Gson()
    private val prefs by lazy { DiFangKeApp.instance.preferences }
    private val db by lazy { DiFangKeApp.instance.database }

    // 内存缓存
    var cacheDate: Date? = null
    var cachedTomorrowQuote: Pair<String, String>? = null

    // 网络请求状态 (用于 UI 指示器)
    var isNetworkRequesting by mutableStateOf(false)
        private set

    private fun generateToken(deviceId: String): String {
        val hour = System.currentTimeMillis() / 1000 / 3600
        val input = AppConfig.SERVICE_SECRET + deviceId + hour
        return try {
            val md = java.security.MessageDigest.getInstance("MD5")
            val digest = md.digest(input.toByteArray())
            digest.joinToString("") { "%02x".format(it) }
        } catch (e: Exception) {
            ""
        }
    }

    private var lastRequestTime = 0L
    private val requestMutex = kotlinx.coroutines.sync.Mutex()

    private suspend fun getInterval(): Long {
        val serviceType = prefs.aiServiceType.first()
        return if (serviceType == "custom") 15000L else 60000L
    }

    /**
     * 发送网络请求的通用方法
     */
    private suspend fun postRequest(body: Map<String, Any>): JSONObject? = requestMutex.withLock {
        val interval = getInterval()
        val now = System.currentTimeMillis()
        val elapsed = now - lastRequestTime
        
        if (elapsed < interval) {
            val waitTime = interval - elapsed
            Log.d(TAG, "Rate limiting: waiting ${waitTime}ms...")
            delay(waitTime)
        }

        try {
            isNetworkRequesting = true
            val result = withContext(Dispatchers.IO) {
                val serviceType = prefs.aiServiceType.first()
                val isCustom = serviceType == "custom"

                val baseUrl = if (isCustom) prefs.getCustomAiUrl().trim() else AppConfig.PUBLIC_SERVICE_URL
                var apiKey = if (isCustom) prefs.getCustomAiKey().trim() else AppConfig.SERVICE_SECRET
                val model = if (isCustom) prefs.getCustomAiModel().trim() else "gpt-3.5-turbo"

                val deviceId = if (!isCustom) {
                    android.provider.Settings.Secure.getString(
                        DiFangKeApp.instance.contentResolver,
                        android.provider.Settings.Secure.ANDROID_ID
                    ) ?: "android-unknown"
                } else ""

                if (!isCustom) {
                    apiKey = generateToken(deviceId)
                }

                if (baseUrl.isEmpty() || apiKey.isEmpty()) {
                    Log.e(TAG, "AI 接口配置不完整")
                    return@withContext null
                }

                val urlStr = if (baseUrl.endsWith("/")) "${baseUrl}chat/completions" else "$baseUrl/chat/completions"
                
                val requestBody = body.toMutableMap()
                if (!requestBody.containsKey("model")) {
                    requestBody["model"] = model
                }

                runCatching {
                    val url = URL(urlStr)
                    val conn = url.openConnection() as HttpURLConnection
                    conn.apply {
                        requestMethod = "POST"
                        connectTimeout = 15000
                        readTimeout = 15000
                        setRequestProperty("Content-Type", "application/json")
                        if (isCustom) {
                            setRequestProperty("Authorization", "Bearer $apiKey")
                        } else {
                            setRequestProperty("X-Device-Id", deviceId)
                            setRequestProperty("X-Token", apiKey)
                        }
                        doOutput = true
                    }

                    val jsonOutput = gson.toJson(requestBody)
                    conn.outputStream.use { os ->
                        os.write(jsonOutput.toByteArray(Charsets.UTF_8))
                    }

                    if (conn.responseCode !in 200..299) {
                        Log.e(TAG, "HTTP Error: ${conn.responseCode}")
                        return@runCatching null
                    }

                    val responseText = BufferedReader(InputStreamReader(conn.inputStream)).readText()
                    conn.disconnect()

                    JSONObject(responseText)
                }.onFailure {
                    Log.e(TAG, "Request failed", it)
                }.getOrNull()
            }

            lastRequestTime = System.currentTimeMillis()
            return result
        } finally {
            isNetworkRequesting = false
        }
    }

    /**
     * 分析单一足迹（对应 iOS analyzeFootprint）
     */
    suspend fun analyzeFootprint(
        fp: FootprintEntity,
        placeName: String? = null,
        activityName: String? = null
    ): Boolean = withContext(Dispatchers.IO) {
        if (fp.aiAnalyzed) return@withContext false

        val startStr = TIME_FMT.format(fp.startTime)
        val endStr = TIME_FMT.format(fp.endTime)
        val cal = Calendar.getInstance()
        cal.time = fp.startTime
        val weekdays = arrayOf("日", "一", "二", "三", "四", "五", "六")
        val weekdayStr = "周${weekdays[cal.get(Calendar.DAY_OF_WEEK) - 1]}"
        val dateContext = "公历${DATE_FMT.format(fp.startTime)}，$weekdayStr"

        var promptSnippet: String
        if (!placeName.isNullOrEmpty()) {
            promptSnippet = "用户正在“$placeName”"
            if (!activityName.isNullOrEmpty()) promptSnippet += "进行“$activityName”活动。"
        } else {
            promptSnippet = if (!fp.address.isNullOrEmpty()) "这里的具体参考地址是：${fp.address}。" else "该位置是一个未曾记录的新去处。"
            if (!activityName.isNullOrEmpty()) promptSnippet += "用户正在这里进行“$activityName”。"
        }

        val prompt = """
        用户在某地点停留：
        日期环境：$dateContext
        时间：$startStr - $endStr
        时长：${fp.duration / 60}分钟
        地点与活动信息：$promptSnippet

        请根据以上信息进行分析并输出：
        1. 精彩程度：0.0 ~ 1.0。
        2. 足迹备注：20字以内，要求富有生活气息、温情且具有洞察力。
           【注意】：即便信息极少，也要尝试从时间段提取美感，绝对禁止出现“没有详情”、“具体活动不明”等死板表述。

        返回格式（严格JSON）：
        { "score": 0.85, "reason": "..." }
        """.trimIndent()

        val body = mapOf(
            "temperature" to 0.85,
            "response_format" to mapOf("type" to "json_object"),
            "messages" to listOf(
                mapOf("role" to "system", "content" to "你是一位拥有敏锐洞察力的生活美学专家，擅长从平凡的日常足迹中捕捉闪光点。你的回应必须是直接的 JSON 格式，文字风格温暖、精炼且富有感染力。"),
                mapOf("role" to "user", "content" to prompt)
            )
        )

        val response = postRequest(body) ?: return@withContext false

        try {
            val content = response.getJSONArray("choices").getJSONObject(0).getJSONObject("message").getString("content")
            val cleanStr = content.replace("```json", "").replace("```", "").trim()
            val resultJson = JSONObject(cleanStr)

            val score = resultJson.optDouble("score", 0.0).toFloat()

            val updatedFp = fp.copy(
                aiScore = score,
                aiAnalyzed = true
            )
            db.footprintDao().update(updatedFp)

            true
        } catch (e: Exception) {
            Log.e(TAG, "解析足迹 AI 返回失败", e)
            false
        }
    }

    /**
     * 生成每日总结（对应 iOS processDailySummaryTask）
     */
    suspend fun generateDailySummary(
        date: Date,
        footprints: List<FootprintEntity>,
        transports: List<TransportRecordEntity>,
        force: Boolean = false
    ): Boolean = withContext(Dispatchers.IO) {
        val cal = Calendar.getInstance().apply {
            time = date
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val startOfDay = cal.time

        // 获取当天已有的总结
        val calEnd = Calendar.getInstance().apply {
            time = startOfDay
            add(Calendar.DAY_OF_YEAR, 1)
        }
        val existing = db.dailyInsightDao().getForDay(startOfDay, calEnd.time)

        if (!force && existing?.aiGenerated == true) return@withContext true

        val allPlaces = db.placeDao().getAll()
        val allActivities = db.activityTypeDao().getAll()

        data class SimpleItem(val time: Date, val desc: String)
        val items = mutableListOf<SimpleItem>()

        for (fp in footprints) {
            if (fp.statusValue == "ignored") continue

            val matchedPlace = fp.placeID?.let { pid ->
                allPlaces.find { it.placeID == pid && it.isUserDefined }
            }
            
            val locationText = when {
                matchedPlace != null && matchedPlace.name.isNotBlank() -> matchedPlace.name.trim()
                !fp.address.isNullOrBlank() && fp.address != "null" && fp.address != "[]" -> fp.address.trim()
                !fp.cityName.isNullOrBlank() -> fp.cityName.trim()
                else -> ""
            }
            
            if (locationText.isEmpty() || locationText == "未知位置") {
                continue
            }

            val start = TIME_FMT.format(fp.startTime)
            val end = TIME_FMT.format(fp.endTime)
            
            val parts = mutableListOf<String>("$start-$end")
            parts.add(locationText)
            
            val activity = allActivities.find { it.id == fp.activityTypeValue || it.name == fp.activityTypeValue }
            if (activity != null && activity.name.isNotBlank()) {
                parts.add("活动：${activity.name.trim()}")
            }
            
            if (!fp.reason.isNullOrBlank()) {
                parts.add("备注：${fp.reason.trim()}")
            }
            
            if (fp.isHighlight == true) {
                parts.add("重点")
            }
            
            items.add(SimpleItem(fp.startTime, parts.joinToString("｜")))
        }

        for (tp in transports) {
            if (tp.statusRaw == "ignored") continue
            val start = TIME_FMT.format(tp.startTime)
            val end = TIME_FMT.format(tp.endTime)
            val typeName = com.ct106.difangke.data.model.TransportType.from(tp.typeRaw).localizedName
            val desc = "$start-$end｜移动（$typeName）" + 
                (if (tp.startLocation != "起点" || tp.endLocation != "终点") "｜${tp.startLocation} ➔ ${tp.endLocation}" else "")
            
            items.add(SimpleItem(tp.startTime, desc))
        }

        if (items.isEmpty()) return@withContext false

        items.sortBy { it.time }
        val deduplicated = mutableListOf<String>()
        var lastDesc: String? = null

        for (item in items) {
            if (item.desc == lastDesc) continue
            deduplicated.add("[${TIME_FMT.format(item.time)}] ${item.desc}")
            lastDesc = item.desc
        }

        val fingerprint = deduplicated.joinToString("\n")
        if (force && existing?.dataFingerprint == fingerprint) return@withContext true

        val dateStr = DATE_FMT.format(startOfDay)
        val prompt = """
        今天是 $dateStr。下面是当天足迹的事实片段，请你先自己归纳出一天的主线和状态，再用一句话总结今天。
        要求：
        1. 只输出一句中文。
        2. 不要逐条复述，不要写时间线，不要把片段照搬成流水账。
        3. 只做归纳，不要输出标签名、编号、括号说明或字段名，也不要照搬片段里的表达。
        4. 只写能从片段直接推出的客观内容，不要补写感受、氛围、节奏、心情或状态判断。
        5. 语气自然一点，像日常顺口说的话，但不要像通报、监控记录或工作汇报。
        6. 如果当天有多次交通出行但地点变化不大，可以概括为“出门走走”或“多次往返”。
        7. 如果信息零散，就总结整体状态，不要编造细节。
        8. 尽量控制在 15 字以内。

        事实片段：
        $fingerprint
        """.trimIndent()

        val body = mapOf(
            "temperature" to 0.2,
            "messages" to listOf(
                mapOf("role" to "system", "content" to "你是一位只做事实概括的中文助手。输出要自然、口语化，像日常顺口说一句；不要虚构，不要抒情，不要修辞，不要使用报表口吻、监控口吻或生硬表达，也不要补写感受、氛围、节奏、心情或状态判断。"),
                mapOf("role" to "user", "content" to prompt)
            )
        )

        val response = postRequest(body) ?: return@withContext false

        try {
            val content = response.getJSONArray("choices").getJSONObject(0).getJSONObject("message").getString("content").trim()
            
            if (existing != null) {
                db.dailyInsightDao().update(existing.copy(
                    content = content,
                    aiGenerated = true,
                    dataFingerprint = fingerprint
                ))
            } else {
                db.dailyInsightDao().insert(DailyInsightEntity(
                    date = startOfDay,
                    content = content,
                    aiGenerated = true,
                    dataFingerprint = fingerprint
                ))
            }
            true
        } catch (e: Exception) {
            Log.e(TAG, "解析总结失败", e)
            false
        }
    }

    /**
     * 生成明日寄语（对应 iOS generateTomorrowQuote）
     */
    suspend fun getTomorrowQuote(): Pair<String, String> = withContext(Dispatchers.IO) {
        val now = Date()
        if (cachedTomorrowQuote != null && cacheDate != null) {
            val cal1 = Calendar.getInstance().apply { time = now }
            val cal2 = Calendar.getInstance().apply { time = cacheDate!! }
            if (cal1.get(Calendar.DAY_OF_YEAR) == cal2.get(Calendar.DAY_OF_YEAR)) {
                return@withContext cachedTomorrowQuote!!
            }
        }

        val fallback = Pair("明天见", "期待新的一天")
        
        val body = mapOf(
            "temperature" to 0.9,
            "messages" to listOf(
                mapOf("role" to "system", "content" to "Generate a warm quote for tomorrow in JSON: {\"title\":\"...\",\"subtitle\":\"...\"}"),
                mapOf("role" to "user", "content" to "帮我写一段对明天的寄语")
            )
        )

        val response = postRequest(body) ?: return@withContext fallback

        try {
            val content = response.getJSONArray("choices").getJSONObject(0).getJSONObject("message").getString("content")
            val cleanStr = content.replace("```json", "").replace("```", "").trim()
            val resultJson = JSONObject(cleanStr)
            
            val res = Pair(
                resultJson.optString("title", "明天见"),
                resultJson.optString("subtitle", "期待新的一天")
            )
            cachedTomorrowQuote = res
            cacheDate = now
            res
        } catch (ignored: Exception) {
            fallback
        }
    }

    /**
     * 测试连接是否通畅
     */
    suspend fun testConnection(callback: (Boolean, String) -> Unit) = withContext(Dispatchers.IO) {
        val body = mapOf(
            "messages" to listOf(
                mapOf("role" to "user", "content" to "ping")
            ),
            "max_tokens" to 5
        )
        val response = postRequest(body)
        if (response != null && response.has("choices")) {
            withContext(Dispatchers.Main) { callback(true, "连接成功") }
        } else {
            withContext(Dispatchers.Main) { callback(false, "连接失败，请检查配置及网络") }
        }
    }

    suspend fun getCustomSummary(prompt: String): String? = withContext(Dispatchers.IO) {
        val body = mapOf(
            "temperature" to 0.85,
            "messages" to listOf(
                mapOf("role" to "system", "content" to "你是一位文字优美、情感细腻的生活观察者。"),
                mapOf("role" to "user", "content" to prompt)
            )
        )
        val response = postRequest(body) ?: return@withContext null
        try {
            response.getJSONArray("choices").getJSONObject(0).getJSONObject("message").getString("content").trim()
        } catch (e: Exception) {
            null
        }
    }

    /**
     * Uses the same authenticated, rate-limited request path as the rest of
     * the app, with constraints appropriate for an editable travel plan.
     */
    suspend fun getTripPlanningAdvice(prompt: String): String? = withContext(Dispatchers.IO) {
        val body = mapOf(
            "temperature" to 0.45,
            "response_format" to mapOf("type" to "json_object"),
            "messages" to listOf(
                mapOf(
                    "role" to "system",
                    "content" to "你是一位谨慎的旅行规划助手。必须返回 JSON：{\"advice\":\"建议文本\",\"orderedPlaceNames\":[\"已有地点名称，按建议顺序\"]}。只能重排用户已提供的地点，不能新增、删除或杜撰地点。不要编造营业时间、票价、交通班次或地点事实。"
                ),
                mapOf("role" to "user", "content" to prompt)
            )
        )
        val response = postRequest(body) ?: return@withContext null
        runCatching {
            response.getJSONArray("choices").getJSONObject(0)
                .getJSONObject("message").getString("content").trim()
        }.getOrNull()
    }
}
