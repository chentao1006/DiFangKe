package com.ct106.difangke.ui.screens.history

import androidx.compose.foundation.background
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.compose.ui.platform.LocalContext
import com.ct106.difangke.data.model.DaySummary
import com.ct106.difangke.data.db.entity.FootprintEntity
import com.ct106.difangke.data.db.entity.ActivityTypeEntity
import com.ct106.difangke.data.db.entity.PlaceEntity
import com.ct106.difangke.viewmodel.HistoryViewModel
import com.ct106.difangke.ui.components.FootprintCardView
import com.ct106.difangke.ui.components.getIconForName
import com.ct106.difangke.ui.screens.statistics.StatisticsContent
import com.ct106.difangke.ui.screens.statistics.StatisticsViewModel
import com.ct106.difangke.ui.screens.statistics.reviewGroupedBackground
import com.ct106.difangke.ui.screens.statistics.reviewShareRequest
import com.ct106.difangke.ui.share.ShareCardPreviewDialog
import com.ct106.difangke.ui.share.ShareCardRequest
import com.ct106.difangke.AppConfig
import com.ct106.difangke.data.model.FootprintStatus
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.*
import kotlinx.coroutines.launch

/**
 * iOS MainTabView → 回顾 (ReviewTabView + HistoryListView in statistics mode):
 * the review home only; favorites open from its memory card. Days are picked
 * from the timeline's own calendar ([HistoryCalendarSheet]).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReviewScreen(
    onFootprintSelected: (FootprintEntity) -> Unit,
    onDateSelected: (Date) -> Unit,
    viewModel: HistoryViewModel = viewModel()
) {
    val statisticsViewModel: StatisticsViewModel = viewModel()
    val startPhotoImport = rememberPhotoImportFlow(viewModel)
    val preferences = remember { com.ct106.difangke.DiFangKeApp.instance.preferences }
    val introductionCompleted by preferences.reviewIntroductionCompleted.collectAsState(initial = true)
    val suggestionShown by preferences.reviewPhotoImportSuggestionShown.collectAsState(initial = true)
    val dismissedPastMemoryID by preferences.reviewDismissedPastMemoryID.collectAsState(initial = null)
    var shareRequest by remember { mutableStateOf<ShareCardRequest?>(null) }
    var showingPhotoImportSuggestion by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val bgColor = reviewGroupedBackground()

    // iOS scheduleReviewPhotoImportSuggestionIfNeeded: once, after the
    // introduction, for users who have only a few footprints so far.
    LaunchedEffect(introductionCompleted, suggestionShown) {
        if (!introductionCompleted || suggestionShown) return@LaunchedEffect
        delay(600)
        val activeFootprintCount = com.ct106.difangke.DiFangKeApp.instance.database.footprintDao().getAll()
            .count { it.statusValue != FootprintStatus.IGNORED.raw }
        if (activeFootprintCount > AppConfig.REVIEW_PHOTO_IMPORT_SUGGESTION_MAX_FOOTPRINTS) return@LaunchedEffect
        preferences.setReviewPhotoImportSuggestionShown(true)
        showingPhotoImportSuggestion = true
    }

    Scaffold(
        containerColor = bgColor,
        topBar = {
            TopAppBar(
                title = { Text("回顾", fontWeight = FontWeight.Bold) },
                navigationIcon = {
                    IconButton(onClick = startPhotoImport) {
                        Icon(Icons.Default.AddPhotoAlternate, contentDescription = "从照片导入足迹")
                    }
                },
                actions = {
                    IconButton(onClick = { shareRequest = reviewShareRequest(statisticsViewModel.state.value) }) {
                        Icon(Icons.Default.Share, contentDescription = "分享统计")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = bgColor)
            )
        }
    ) { padding ->
        StatisticsContent(
            onFootprintSelected = onFootprintSelected,
            onDateSelected = onDateSelected,
            dismissedPastMemoryID = dismissedPastMemoryID,
            onDismissPastMemory = { id -> scope.launch { preferences.setReviewDismissedPastMemoryID(id) } },
            modifier = Modifier.padding(padding),
            viewModel = statisticsViewModel
        )
    }

    shareRequest?.let { ShareCardPreviewDialog(it, onDismiss = { shareRequest = null }) }
    if (!introductionCompleted) {
        ReviewIntroductionDialog(onFinish = { scope.launch { preferences.setReviewIntroductionCompleted(true) } })
    }
    if (showingPhotoImportSuggestion) {
        ReviewPhotoImportSuggestionDialog(
            onStartImport = {
                showingPhotoImportSuggestion = false
                startPhotoImport()
            },
            onSkip = { showingPhotoImportSuggestion = false }
        )
    }
}

/**
 * iOS HistoryListView(calendarOnly: true): the month calendar opened from the
 * timeline's date title. Only days with records can be picked.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HistoryCalendarSheet(
    initialDate: Date,
    onDateSelected: (Date) -> Unit,
    onViewRawPoints: (Date) -> Unit,
    onDismiss: () -> Unit,
    viewModel: HistoryViewModel = viewModel()
) {
    val summaries by viewModel.summaries.collectAsState()
    val startPhotoImport = rememberPhotoImportFlow(viewModel)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ) {
        Box(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
            IconButton(onClick = startPhotoImport, modifier = Modifier.align(Alignment.CenterStart)) {
                Icon(Icons.Default.AddPhotoAlternate, contentDescription = "从照片导入足迹")
            }
            Text(
                "选择日期",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.align(Alignment.Center)
            )
            TextButton(onClick = onDismiss, modifier = Modifier.align(Alignment.CenterEnd)) { Text("完成") }
        }
        HistoryMonthView(
            summaries = summaries,
            targetDate = initialDate,
            onDateSelected = onDateSelected,
            onRebuild = { viewModel.rebuildTimeline(it) },
            onViewRawPoints = onViewRawPoints
        )
    }
}

@Composable
fun HistoryFavoritesView(
    favorites: List<FootprintEntity>,
    activityTypes: List<ActivityTypeEntity>,
    allPlaces: List<PlaceEntity>,
    onNavigateToDetail: (String) -> Unit
) {
    // Day grouping runs off main; the list renders the last grouping meanwhile.
    val favoritesLayout by produceState(emptyMap<Date, List<FootprintEntity>>() to emptyList<Date>(), favorites) {
        value = withContext(Dispatchers.Default) {
            val grouped = favorites.groupBy { fp ->
                Calendar.getInstance().apply {
                    time = fp.startTime
                    set(Calendar.HOUR_OF_DAY, 0)
                    set(Calendar.MINUTE, 0)
                    set(Calendar.SECOND, 0)
                    set(Calendar.MILLISECOND, 0)
                }.time
            }
            grouped to grouped.keys.sortedDescending()
        }
    }
    val (groupedFavorites, sortedDates) = favoritesLayout
    
    if (favorites.isEmpty()) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text("暂无收藏的精彩瞬间", color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha=0.5f))
        }
    } else {
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(vertical = 16.dp)
        ) {
            sortedDates.forEach { date ->
                item {
                    Text(
                        text = SimpleDateFormat("yyyy年M月d日", Locale.CHINA).format(date),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp)
                    )
                }
                
                val dailyFavorites = groupedFavorites[date] ?: emptyList()
                items(dailyFavorites) { fp ->
                    FootprintCardView(
                        footprint = fp,
                        activityTypes = activityTypes,
                        allPlaces = allPlaces,
                        isFirst = true,
                        isLast = true,
                        showTimeline = false,
                        onClick = { onNavigateToDetail(fp.footprintID) }
                    )
                }
                
                item { Spacer(Modifier.height(16.dp)) }
            }
        }
    }
}

@Composable
fun HistoryWeekView(
    summaries: Map<Date, DaySummary>, 
    onDateSelected: (Date) -> Unit,
    onRebuild: (Date) -> Unit,
    onViewRawPoints: (Date) -> Unit
) {
    // Week grouping runs off main; the list renders the last grouping meanwhile.
    val weekLayout by produceState(emptyMap<Date, List<Date>>() to emptyList<Date>(), summaries) {
        value = withContext(Dispatchers.Default) {
            val grouped = summaries.keys.sortedDescending().groupBy { date ->
                Calendar.getInstance().apply {
                    time = date
                    set(Calendar.DAY_OF_WEEK, Calendar.MONDAY)
                    set(Calendar.HOUR_OF_DAY, 0)
                    set(Calendar.MINUTE, 0)
                    set(Calendar.SECOND, 0)
                    set(Calendar.MILLISECOND, 0)
                }.time
            }
            grouped to grouped.keys.sortedDescending()
        }
    }
    val (groupedByWeek, sortedWeekStarts) = weekLayout

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        sortedWeekStarts.forEach { weekStart ->
            val dates = groupedByWeek[weekStart] ?: return@forEach
            item {
                val cal = Calendar.getInstance().apply { time = weekStart }
                Text(
                    text = "${cal.get(Calendar.YEAR)}年 第${cal.get(Calendar.WEEK_OF_YEAR)}周",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.padding(vertical = 8.dp)
                )
            }
            
            items(dates) { date ->
                val summary = summaries[date] ?: return@items
                HistoryDayRow(
                    date = date, 
                    summary = summary, 
                    onClick = { onDateSelected(date) },
                    onRebuild = { onRebuild(date) },
                    onViewRawPoints = { onViewRawPoints(date) }
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun HistoryDayRow(
    date: Date, 
    summary: DaySummary, 
    onClick: () -> Unit,
    onRebuild: () -> Unit,
    onViewRawPoints: () -> Unit
) {
    var showMenu by remember { mutableStateOf(false) }
    ElevatedCard(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp)
            .combinedClickable(
                onClick = onClick,
                onLongClick = { showMenu = true }
            ),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.elevatedCardColors(
            containerColor = if (androidx.compose.foundation.isSystemInDarkTheme()) Color(0xFF1C1C1E) else Color.White
        ),
        elevation = CardDefaults.elevatedCardElevation(defaultElevation = 2.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                DropdownMenuItem(
                    text = { Text("重新生成本日数据") },
                    onClick = { showMenu = false; onRebuild() },
                    leadingIcon = { Icon(Icons.Default.Refresh, null) }
                )
                DropdownMenuItem(
                    text = { Text("查看所有轨迹点") },
                    onClick = { showMenu = false; onViewRawPoints() },
                    leadingIcon = { Icon(Icons.AutoMirrored.Filled.List, null) }
                )
            }
            Column(modifier = Modifier.width(70.dp)) {
                Text(
                    text = SimpleDateFormat("EEE", Locale.CHINA).format(date),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f)
                )
                Text(
                    text = SimpleDateFormat("M月d日", Locale.CHINA).format(date),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold
                )
            }
            
            Spacer(modifier = Modifier.width(20.dp))
            
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                // Stats line
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    StatSmallItem(Icons.Default.Place, "${summary.footprintCount}")
                    StatSmallItem(Icons.Default.Route, String.format("%.1fkm", summary.mileage / 1000.0))
                }
                
                // Icons line
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    summary.timelineIcons.take(8).forEach { item ->
                        HistoryIconBadge(item = item, size = 28.dp, iconSize = 16.dp, borderWidth = 1.5.dp)
                    }
                }
            }
        }
    }
}

@Composable
fun StatSmallItem(icon: androidx.compose.ui.graphics.vector.ImageVector, value: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Icon(icon, null, modifier = Modifier.size(10.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f))
        Text(value, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
fun HistoryMonthView(
    summaries: Map<Date, DaySummary>,
    targetDate: Date,
    onDateSelected: (Date) -> Unit,
    onRebuild: (Date) -> Unit,
    onViewRawPoints: (Date) -> Unit
) {
    // 月份按时间正序排列，与 iOS 一致：上旧下新。
    val months = remember {
        val cal = Calendar.getInstance().apply { add(Calendar.MONTH, -11) }
        (0..11).map {
            val date = cal.time
            cal.add(Calendar.MONTH, 1)
            date
        }
    }
    val targetMonthIndex = remember(months, targetDate) {
        val targetCalendar = Calendar.getInstance().apply { time = targetDate }
        months.indexOfFirst { monthDate ->
            Calendar.getInstance().apply { time = monthDate }.let { monthCalendar ->
                monthCalendar.get(Calendar.YEAR) == targetCalendar.get(Calendar.YEAR) &&
                    monthCalendar.get(Calendar.MONTH) == targetCalendar.get(Calendar.MONTH)
            }
        }.takeIf { it >= 0 } ?: months.lastIndex
    }
    val listState = rememberLazyListState(initialFirstVisibleItemIndex = targetMonthIndex)

    LazyColumn(
        state = listState,
        contentPadding = PaddingValues(20.dp),
        verticalArrangement = Arrangement.spacedBy(24.dp)
    ) {
        items(months) { monthDate ->
            MonthGridSection(monthDate, summaries, onDateSelected, onRebuild, onViewRawPoints)
        }
    }
}

@Composable
fun MonthGridSection(
    monthDate: Date, 
    summaries: Map<Date, DaySummary>, 
    onDateSelected: (Date) -> Unit,
    onRebuild: (Date) -> Unit,
    onViewRawPoints: (Date) -> Unit
) {
    val cal = Calendar.getInstance().apply { time = monthDate; set(Calendar.DAY_OF_MONTH, 1) }
    val monthTitle = SimpleDateFormat("yyyy年 M月", Locale.CHINA).format(monthDate)
    val daysInMonth = cal.getActualMaximum(Calendar.DAY_OF_MONTH)
    val firstDayOfWeek = (cal.get(Calendar.DAY_OF_WEEK) - 1) // 0-Sun
    
    val days = (1..daysInMonth).map { day ->
        val d = cal.clone() as Calendar
        d.set(Calendar.DAY_OF_MONTH, day)
        d.set(Calendar.HOUR_OF_DAY, 0)
        d.set(Calendar.MINUTE, 0)
        d.set(Calendar.SECOND, 0)
        d.set(Calendar.MILLISECOND, 0)
        d.time
    }

    Column {
        Text(
            text = monthTitle,
            style = MaterialTheme.typography.titleMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(bottom = 12.dp)
        )
        
        LazyVerticalGrid(
            columns = GridCells.Fixed(7),
            modifier = Modifier.height(300.dp), 
            userScrollEnabled = false
        ) {
            items(firstDayOfWeek) { Spacer(Modifier.fillMaxSize()) }
            items(days) { date ->
                val summary = summaries.entries.find { isSameDay(it.key, date) }?.value
                MonthDayCell(
                    date = date, 
                    summary = summary, 
                    onClick = { onDateSelected(date) },
                    onRebuild = { onRebuild(date) },
                    onViewRawPoints = { onViewRawPoints(date) }
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun MonthDayCell(
    date: Date, 
    summary: DaySummary?, 
    onClick: () -> Unit,
    onRebuild: () -> Unit,
    onViewRawPoints: () -> Unit
) {
    var showMenu by remember { mutableStateOf(false) }
    val hasData = summary != null && summary.timelineSegments.isNotEmpty()
    val isToday = isSameDay(date, Date())
    
    Box(
        modifier = Modifier
            .aspectRatio(1f)
            .padding(2.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(if (isToday) MaterialTheme.colorScheme.primary.copy(alpha = 0.1f) else Color.Transparent)
            .combinedClickable(
                // iOS MonthDayCell.isSelectable: only past days with records.
                enabled = hasData && !date.after(Date()),
                onClick = onClick,
                onLongClick = { if (hasData) showMenu = true }
            ),
        contentAlignment = Alignment.Center
    ) {
        DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
            DropdownMenuItem(
                text = { Text("重新生成本日数据") },
                onClick = { showMenu = false; onRebuild() },
                leadingIcon = { Icon(Icons.Default.Refresh, null) }
            )
            DropdownMenuItem(
                text = { Text("查看所有轨迹点") },
                onClick = { showMenu = false; onViewRawPoints() },
                leadingIcon = { Icon(Icons.AutoMirrored.Filled.List, null) }
            )
        }
        summary?.let { MonthDayTimelineRing(date, it) }
        Text(
            text = Calendar.getInstance().apply { time = date }.get(Calendar.DAY_OF_MONTH).toString(),
            style = MaterialTheme.typography.bodySmall,
            fontWeight = if (hasData) FontWeight.Bold else FontWeight.Normal,
            color = if (hasData) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.2f)
        )
    }
}

@Composable
private fun MonthDayTimelineRing(date: Date, summary: DaySummary) {
    val accent = MaterialTheme.colorScheme.primary
    val today = isSameDay(date, Date())
    val future = date.after(historyStartOfDay(Date()))
    Canvas(Modifier.size(34.dp)) {
        val baseWidth = 3.2.dp.toPx()
        val inset = baseWidth / 2f
        val diameter = size.minDimension - baseWidth
        val bounds = androidx.compose.ui.geometry.Rect(inset, inset, inset + diameter, inset + diameter)
        drawArc(Color.Gray.copy(alpha = if (today || future) 0.16f else 0.30f), -90f, 360f, false,
            bounds.topLeft, bounds.size, style = Stroke(baseWidth, cap = StrokeCap.Round))
        if (today) drawArc(Color.Gray.copy(alpha = 0.30f), -90f, historyDayFraction(Date(), date) * 360f, false,
            bounds.topLeft, bounds.size, style = Stroke(baseWidth, cap = StrokeCap.Round))
        summary.timelineSegments.filter { it.isTransport }.forEach {
            drawHistoryRingArc(historyArcRange(date, it.startTime, it.endTime), bounds, 3.2.dp.toPx(), accent, true)
        }
        summary.timelineSegments.filterNot { it.isTransport }.forEach {
            val color = runCatching { Color(android.graphics.Color.parseColor(it.colorHex)) }.getOrDefault(accent)
            drawHistoryRingArc(historyArcRange(date, it.startTime, it.endTime), bounds, if (it.isCurrent) 5.4.dp.toPx() else 3.5.dp.toPx(), color)
        }
    }
}

private data class HistoryArcRange(val start: Double, val length: Double)

private fun historyArcRange(day: Date, start: Date, end: Date): HistoryArcRange {
    val dayStart = historyStartOfDay(day)
    val dayEnd = Date(dayStart.time + 86_400_000L)
    val clippedStart = maxOf(start.time, dayStart.time)
    val clippedEnd = minOf(end.time, dayEnd.time)
    if (clippedEnd <= clippedStart) return HistoryArcRange(0.0, 0.0)
    return HistoryArcRange((clippedStart - dayStart.time).toDouble() / 86_400_000.0, (clippedEnd - clippedStart).toDouble() / 86_400_000.0)
}

private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawHistoryRingArc(range: HistoryArcRange, bounds: androidx.compose.ui.geometry.Rect, width: Float, color: Color, hollow: Boolean = false) {
    val gap = minOf(0.028, range.length * 0.18)
    if (range.length <= gap * 2) return
    val start = -90f + ((range.start + gap) * 360).toFloat()
    val sweep = ((range.length - gap * 2) * 360).toFloat()
    drawArc(color, start, sweep, false, bounds.topLeft, bounds.size, style = Stroke(width, cap = StrokeCap.Round))
    if (hollow) drawArc(Color.White, start, sweep, false, bounds.topLeft, bounds.size, style = Stroke(1.4.dp.toPx(), cap = StrokeCap.Round))
}

private fun historyStartOfDay(date: Date): Date = Calendar.getInstance().run {
    time = date; set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0); time
}

private fun historyDayFraction(now: Date, day: Date): Float = ((now.time - historyStartOfDay(day).time).toDouble() / 86_400_000.0).coerceIn(0.0, 1.0).toFloat()

@Composable
private fun HistoryIconBadge(
    item: DaySummary.TimelineIcon,
    size: Dp,
    iconSize: Dp,
    borderWidth: Dp
) {
    val isDark = isSystemInDarkTheme()
    val fallbackColor = if (item.isTransport) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.primary
    val backgroundColor = try {
        Color(android.graphics.Color.parseColor(item.colorHex))
    } catch (_: IllegalArgumentException) {
        fallbackColor
    }
    val iconTint = if (isDark) Color.Black else Color.White
    Box(
        modifier = Modifier
            .size(size)
            .drawBehind {
                if (item.isHighlight) {
                    val starPath = historyStarPath(this.size)
                    drawPath(path = starPath, color = backgroundColor)
                }
            }
            .then(
                if (item.isHighlight || item.isTransport) {
                    Modifier
                } else {
                    Modifier
                        .clip(CircleShape)
                        .background(backgroundColor)
                }
            ),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = getIconForName(item.icon),
            contentDescription = null,
            modifier = Modifier.size(iconSize),
            tint = if (item.isTransport) MaterialTheme.colorScheme.primary else iconTint
        )
    }
}

private fun historyStarPath(size: androidx.compose.ui.geometry.Size): Path {
    val path = Path()
    val centerX = size.width / 2f
    val centerY = size.height / 2f
    val outerRadius = minOf(size.width, size.height) / 2f
    val innerRadius = outerRadius * 0.5f

    for (index in 0 until 10) {
        val angle = Math.toRadians((index * 36.0) - 90.0)
        val radius = if (index % 2 == 0) outerRadius else innerRadius
        val x = centerX + (kotlin.math.cos(angle) * radius).toFloat()
        val y = centerY + (kotlin.math.sin(angle) * radius).toFloat()
        if (index == 0) path.moveTo(x, y) else path.lineTo(x, y)
    }

    path.close()
    return path
}

private fun isSameDay(d1: Date, d2: Date): Boolean {
    val c1 = java.util.Calendar.getInstance().apply { time = d1 }
    val c2 = java.util.Calendar.getInstance().apply { time = d2 }
    return c1.get(java.util.Calendar.YEAR) == c2.get(java.util.Calendar.YEAR) &&
           c1.get(java.util.Calendar.DAY_OF_YEAR) == c2.get(java.util.Calendar.DAY_OF_YEAR)
}
