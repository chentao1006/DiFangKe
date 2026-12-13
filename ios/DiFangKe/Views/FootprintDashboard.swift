import SwiftUI
import SwiftData
import MapKit
import CoreMotion
import simd
import WeatherKit

private enum DashboardSample {
    case finish(Date, HourWeather?, URL?)
    case refresh
    case fix(CLLocation, CLLocation)
    case acceleration(SIMD3<Double>, time: TimeInterval, heading: Double, trueNorth: Bool)
}

private struct DashboardReading {
    var speed: Double?
    var kilometers = 0.0
    var average: Double?
    var highest: Double?
    var heading: Double?
    var altitude: Double?
    var routes = BrowseRouteBatch.empty
}

private struct DashboardMeter {
    var reading = DashboardReading()
    var altitudeMean = 0.0
    var altitudeCount = 0
    var weatherHours: [(start: Date, location: CLLocation)] = []
    var origin: CLLocation?
    var originLookup: Task<(name: String, city: String?), Never>?
    var previous: CLLocation?
    var lastFixTime: Date?
    var hasCourse = false
    var timestamps: [Date] = []
    var coordinates: [CLLocationCoordinate2D] = []
    private var completedRouteLines: [BrowseRouteBatch.Line] = []
    private var liveRouteTail: [CLLocationCoordinate2D] = []
    private var previousSpeedSample: (speed: Double, time: Date)?
    var groundSpeed = 0.0
    var courseRadians = 0.0
    var motionVelocity = SIMD3<Double>.zero
    let decaySeconds = AppConfig.shared.double(forKey: "DASHBOARD_MOTION_DECAY_SECONDS")
    private let maximumAcceleration = AppConfig.shared.double(forKey: "DASHBOARD_MAX_MOTION_ACCELERATION_MPS2")
    private let filterWindow = AppConfig.shared.double(forKey: "DASHBOARD_SPEED_FILTER_SECONDS")
    private var speedSamples: [(time: TimeInterval, speed: Double)] = []
    private var suppressMotionUntil: TimeInterval = 0
    var motionTime: TimeInterval?
    let start: Date

    init(start: Date) { self.start = start }

    mutating func accept(_ sample: DashboardSample) {
        switch sample {
        case .finish, .refresh:
            let now = ProcessInfo.processInfo.systemUptime
            let window = filterWindow
            speedSamples.removeAll { now - $0.time > window }
            guard !speedSamples.isEmpty else {
                // Sensor delivery can pause at a stop. Recheck the age of the
                // last GPS fix on each display tick instead of freezing a digit.
                if let displayed = reading.speed {
                    reading.speed = min(displayed, freshGroundSpeed * 3.6)
                }
                return
            }
            let speed: Double
            if now < suppressMotionUntil {
                speed = freshGroundSpeed * 3.6
            } else {
                let speeds = speedSamples.map(\.speed).sorted()
                let middle = speeds.count / 2
                speed = (speeds[middle] + speeds[(speeds.count - 1) / 2]) / 2
            }
            reading.speed = speed
            reading.highest = max(reading.highest ?? speed, speed)
        case let .fix(location, mapped):
            guard location.timestamp.timeIntervalSince(start) >= -AppConfig.shared.currentLocationFreshnessThreshold,
                  location.timestamp > (previous?.timestamp ?? .distantPast),
                  location.horizontalAccuracy <= AppConfig.shared.maxGPSAccuracyFilter else { return }
            var speed = location.speed.isFinite && location.speed >= 0 ? location.speed : nil
            if let previous {
                let meters = location.distance(from: previous)
                let duration = location.timestamp.timeIntervalSince(previous.timestamp)
                if speed == nil {
                    let uncertainty = previous.horizontalAccuracy + location.horizontalAccuracy
                    speed = max(0, meters - uncertainty) / duration
                }
                if location.speed != 0 { reading.kilometers += meters / 1000 }
                reading.average = reading.kilometers * 3600 / location.timestamp.timeIntervalSince(start)
            }
            if location.timestamp >= start {
                if let hour = Calendar.current.dateInterval(of: .hour, for: location.timestamp)?.start,
                   weatherHours.last?.start != hour {
                    weatherHours.append((hour, location))
                }
                if origin == nil {
                    origin = location
                    originLookup = Task { await TimelineBuilder.resolveEndpoint(coordinate: location.coordinate) }
                }
                previous = location
                coordinates.append(mapped.coordinate)
                timestamps.append(location.timestamp)
                // Keep existing MapKit overlays alive when a fix extends the route.
                if liveRouteTail.last.map({ $0.latitude != mapped.coordinate.latitude || $0.longitude != mapped.coordinate.longitude }) ?? true {
                    liveRouteTail.append(mapped.coordinate)
                    if liveRouteTail.count >= 2 {
                        let line = BrowseRouteBatch.Line(polyline: MKPolyline(coordinates: liveRouteTail, count: liveRouteTail.count), dashed: false)
                        reading.routes = BrowseRouteBatch(lines: completedRouteLines + [line])
                        // Rendering batch size only. Share the endpoint for a continuous stroke.
                        if liveRouteTail.count == 32 {
                            completedRouteLines.append(line)
                            liveRouteTail = [mapped.coordinate]
                        }
                    }
                }
            }
            updateAltitude(location)
            hasCourse = location.course >= 0 && speed != 0
            if hasCourse { reading.heading = location.course.rounded() }
            if let speed {
                acceptGroundSpeed(speed, at: location.timestamp)
                if hasCourse { courseRadians = location.course * .pi / 180 }
                updateSpeed(trueNorth: alignedToNorth)
            }
        case let .acceleration(acceleration, time, heading, trueNorth):
            alignedToNorth = trueNorth
            if !hasCourse, heading >= 0 { reading.heading = heading.rounded() }
            defer { motionTime = time }
            let now = ProcessInfo.processInfo.systemUptime
            if simd_length(acceleration) > maximumAcceleration {
                suppressMotionUntil = now + filterWindow
                motionVelocity = .zero
            }
            if now >= suppressMotionUntil, let last = motionTime, time > last {
                let dt = time - last
                // A leaky integral isolates short handset movements and drops
                // residual velocity after a pause in sensor delivery.
                let retention = exp(-dt / decaySeconds)
                motionVelocity = motionVelocity * retention + acceleration * (dt * retention)
            }
            updateSpeed(trueNorth: trueNorth)
        }
    }

    private mutating func acceptGroundSpeed(_ candidate: Double, at time: Date) {
        guard candidate.isFinite, candidate >= 0,
              candidate <= AppConfig.shared.physicalMaxSpeedThreshold,
              time > (previousSpeedSample?.time ?? .distantPast) else { return }
        let freshness = AppConfig.shared.currentLocationFreshnessThreshold
        let prior = previousSpeedSample
        previousSpeedSample = (candidate, time)
        if lastFixTime.map({ time.timeIntervalSince($0) >= freshness }) ?? true {
            groundSpeed = 0
        }
        if candidate <= groundSpeed {
            groundSpeed = candidate
            if candidate == 0 { motionVelocity = .zero }
        } else if let prior, time.timeIntervalSince(prior.time) < freshness {
            // Only distinct location fixes can corroborate a rise. Motion ticks reuse the same fix.
            let corroborated = min(prior.speed, candidate)
            let elapsed = time.timeIntervalSince(prior.time)
            groundSpeed = max(groundSpeed, min(corroborated, groundSpeed + maximumAcceleration * elapsed))
        }
        lastFixTime = time
    }

    private mutating func updateAltitude(_ location: CLLocation) {
        let height = location.altitude
        let uncertainty = location.verticalAccuracy
        guard height.isFinite, uncertainty.isFinite, uncertainty >= 0 else {
            reading.altitude = nil
            return
        }
        reading.altitude = height
        if location.timestamp >= start {
            altitudeCount += 1
            altitudeMean += (height - altitudeMean) / Double(altitudeCount)
        }
    }

    var alignedToNorth = false

    private var freshGroundSpeed: Double {
        let fresh = lastFixTime.map { -$0.timeIntervalSinceNow < AppConfig.shared.currentLocationFreshnessThreshold } ?? false
        return fresh ? groundSpeed : 0
    }

    mutating func updateSpeed(trueNorth: Bool) {
        let baseline = freshGroundSpeed
        let speed: Double
        if baseline > 0, trueNorth, hasCourse {
            let forward = SIMD3(cos(courseRadians), sin(courseRadians), 0)
            speed = max(0, baseline + simd_dot(motionVelocity, forward))
        } else if baseline > 0 {
            speed = baseline
        } else {
            speed = simd_length(motionVelocity)
        }
        if speed.isFinite { speedSamples.append((ProcessInfo.processInfo.systemUptime, speed * 3.6)) }
    }

}

struct FootprintDashboard: View {
    let locationManager: LocationManager
    let onFinish: (DashboardSummary?) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("dashboardPortraitMapFraction") private var portraitFraction = 0.5
    @AppStorage("dashboardLandscapeMapFraction") private var landscapeFraction = 0.5
    @State private var dragExtent: CGFloat?
    @State private var confirmingExit = false
    @State private var start = Date()
    @State private var reading = DashboardReading()
    @State private var weatherLocation: CLLocation?
    @State private var weather: HourWeather?
    @State private var lastDisplayedWeather: HourWeather?
    @State private var weatherPlaceholder = "—"
    @State private var attribution: WeatherAttribution?
    @State private var position: MapCameraPosition
    @State private var touching = false
    @State private var gestures = Set<RouteMapNativeGestureKind>()
    @State private var returning = false
    @State private var followPaused = false
    @State private var interactionID = UUID()
    @State private var resume: Task<Void, Never>?
    @State private var idleTimerBefore: Bool?
    @Namespace private var mapScope
    @ScaledMetric(relativeTo: .largeTitle) private var elapsedFontSize: CGFloat = 44
    @State private var samples = AsyncStream<DashboardSample>.makeStream()

    init(locationManager: LocationManager, onFinish: @escaping (DashboardSummary?) -> Void) {
        self.onFinish = onFinish
        self.locationManager = locationManager
        _position = State(initialValue: locationManager.lastLocation.map { Self.streetCamera($0, heading: nil) } ?? .automatic)
    }

    private static func streetCamera(_ fix: CLLocation, heading: Double?) -> MapCameraPosition {
        .camera(MapCamera(centerCoordinate: fix.coordinate,
                          distance: AppConfig.shared.double(forKey: "DASHBOARD_CAMERA_DISTANCE_METERS"),
                          heading: heading ?? max(0, fix.course),
                          pitch: AppConfig.shared.double(forKey: "DASHBOARD_CAMERA_PITCH_DEGREES")))
    }

    var body: some View {
        GeometryReader { geometry in
            let horizontal = geometry.size.width > geometry.size.height
            let extent = max(1, horizontal ? geometry.size.width : geometry.size.height)
            let bounds = (extent * 0.35)...(extent * 0.60)
            let fraction = horizontal ? landscapeFraction : portraitFraction
            let mapExtent = min(bounds.upperBound, max(bounds.lowerBound, dragExtent ?? extent * fraction))
            let mapHeight = horizontal ? geometry.size.height : mapExtent
            let anchorY = AppConfig.shared.double(forKey: "DASHBOARD_MAP_ANCHOR_Y_FRACTION")
            // The follow target sits at the midpoint of the map's unobscured camera area.
            let cameraTopInset = mapHeight * (2 * anchorY - 1)
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                Map(position: $position, scope: mapScope) {
                    UserAnnotation()
                    BrowseMapRoutes(routes: reading.routes)
                }
                .onMapCameraChange(frequency: .continuous) { _ in
                    // Keep extending idle time while the user's viewport is still coasting.
                    if !returning, !touching, gestures.isEmpty, position.positionedByUser {
                        updateInteraction()
                    }
                }
                .browseMapStyle(elevation: .realistic)
                // The camera inset below would push the built-in compass down with the follow target.
                .mapControls { }
                .background {
                    RouteMapNativeGestureObserver(onInteractionChanged: { kind, active in
                        if active {
                            gestures.insert(kind)
                        } else if gestures.remove(kind) == nil {
                            return
                        }
                        updateInteraction()
                    }, onTouchChanged: { down in
                        touching = down
                        updateInteraction()
                    })
                }
                .safeAreaPadding(.top, cameraTopInset)
                .frame(width: horizontal ? mapExtent : nil,
                       height: horizontal ? nil : mapExtent)
                .overlay(alignment: .topLeading) {
                    Button { confirmingExit = true } label: {
                        Image(systemName: "xmark")
                    }
                    .dfkCircleGlassButtonStyle()
                    .accessibilityLabel("退出仪表盘")
                    .padding(10)
                }
                .overlay(alignment: .topTrailing) {
                    MapCompass(scope: mapScope)
                        .padding(10)
                }
                .mapScope(mapScope)
                MapPanelResizeHandle(horizontal: horizontal, extent: mapExtent, bounds: bounds,
                                     onChange: { dragExtent = $0 }, onEnd: { final in
                    if horizontal { landscapeFraction = final / extent }
                    else { portraitFraction = final / extent }
                    dragExtent = nil
                })
                .id(horizontal)
                .environment(\.colorScheme, .dark)
                .accessibilityLabel("调整仪表盘大小")
                instruments
            }
            .background {
                Color.black.overlay(Color.dfkAccent.opacity(0.14)).ignoresSafeArea()
            }
            .onChange(of: horizontal) { _, _ in dragExtent = nil }
        }
        .background {
            DFKEdgeDismissGesture(onDismiss: { confirmingExit = true })
        }
        .interactiveDismissDisabled()
        .alert("退出仪表盘？", isPresented: $confirmingExit) {
            Button("继续使用", role: .cancel) { }
            Button("退出", role: .destructive) {
                samples.continuation.yield(.finish(Date(), lastDisplayedWeather, attribution?.legalPageURL))
                samples.continuation.finish()
            }
        } message: {
            Text("退出后将结束本次计时和速度统计。")
        }
        .onAppear {
            locationManager.dashboardRecordingStart = start
            updateIdleTimer(phase == .active)
        }
        .onChange(of: phase) { _, phase in updateIdleTimer(phase == .active) }
        .onDisappear {
            if locationManager.dashboardRecordingStart == start { locationManager.dashboardRecordingStart = nil }
            updateIdleTimer(false)
            resume?.cancel()
            samples.continuation.finish()
        }
        .onChange(of: reading.heading) { _, _ in
            if !followPaused { updateFollowCamera() }
        }
        .onReceive(locationManager.acceptedLocationUpdates) { pair in
            guard let pair else { return }
            if !followPaused { updateFollowCamera(location: pair.mapped) }
            weatherLocation = pair.raw
            samples.continuation.yield(.fix(pair.raw, pair.mapped))
        }
        .task { await runMeter() }
        .task(id: weatherLocation != nil) {
            while let location = weatherLocation, !Task.isCancelled {
                do {
                    if let forecast = weather, forecast.date <= .now { weather = nil }
                    let next = try await Self.nextHourlyForecast(for: location)
                    guard !Task.isCancelled else { return }
                    weather = next
                    if let next { lastDisplayedWeather = next }
                    weatherPlaceholder = "暂不可用"
                    if let updated = try? await WeatherService.shared.attribution { attribution = updated }
                } catch {
                    if !Task.isCancelled {
                        weather = nil
                        weatherPlaceholder = "暂不可用"
                    }
                }
                let refresh = AppConfig.shared.double(forKey: "DASHBOARD_WEATHER_REFRESH_SECONDS")
                let delay = min(refresh, weather?.date.timeIntervalSinceNow ?? refresh)
                try? await Task.sleep(for: .seconds(max(0, delay)))
            }
        }
    }

    private nonisolated static func nextHourlyForecast(for location: CLLocation) async throws -> HourWeather? {
        let forecast = try await WeatherService.shared.weather(for: location, including: .hourly)
        let now = Date()
        return forecast.first { $0.date > now }
    }

    private func updateIdleTimer(_ active: Bool) {
        if active, idleTimerBefore == nil {
            idleTimerBefore = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        } else if !active, let idleTimerBefore {
            UIApplication.shared.isIdleTimerDisabled = idleTimerBefore
            self.idleTimerBefore = nil
        }
    }

    private func updateFollowCamera(location: CLLocation? = nil, completion: @escaping () -> Void = {}) {
        guard let fix = location ?? locationManager.lastLocation else {
            completion()
            return
        }
        withAnimation(.easeInOut(duration: reduceMotion ? 0.25 : 0.65), completionCriteria: .logicallyComplete) {
            position = Self.streetCamera(fix, heading: reading.heading)
        } completion: {
            completion()
        }
    }

    private func updateInteraction() {
        resume?.cancel()
        let token = UUID()
        interactionID = token
        followPaused = true
        returning = false
        guard !touching, gestures.isEmpty else { return }
        resume = Task { @MainActor in
            try? await Task.sleep(for: .seconds(AppConfig.shared.double(forKey: "DASHBOARD_RESUME_SECONDS")))
            guard !Task.isCancelled, interactionID == token, !touching, gestures.isEmpty else { return }
            returning = true
            updateFollowCamera {
                guard interactionID == token else { return }
                returning = false
                followPaused = false
            }
        }
    }

    private func runMeter() async {
        let motion = CMMotionManager()
        let sink = samples.continuation
        let trueNorth = CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical)
        let frame: CMAttitudeReferenceFrame = trueNorth ? .xTrueNorthZVertical : .xArbitraryZVertical
        if motion.isDeviceMotionAvailable, CMMotionManager.availableAttitudeReferenceFrames().contains(frame) {
            motion.deviceMotionUpdateInterval = AppConfig.shared.double(forKey: "DASHBOARD_MOTION_INTERVAL_SECONDS")
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            motion.startDeviceMotionUpdates(using: frame, to: queue) { data, _ in
                guard let data else { return }
                // Transpose the reference-to-device matrix. Reference axes are north, west, up.
                let r = data.attitude.rotationMatrix
                let a = data.userAcceleration
                let north = (r.m11*a.x + r.m21*a.y + r.m31*a.z) * 9.80665
                let east = -(r.m12*a.x + r.m22*a.y + r.m32*a.z) * 9.80665
                let up = (r.m13*a.x + r.m23*a.y + r.m33*a.z) * 9.80665
                sink.yield(.acceleration(SIMD3(north, east, up), time: data.timestamp,
                                         heading: trueNorth ? data.heading : -1, trueNorth: trueNorth))
            }
        }
        let interval = AppConfig.shared.double(forKey: "DASHBOARD_SPEED_REFRESH_SECONDS")
        let ticker = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                sink.yield(.refresh)
            }
        }
        defer {
            ticker.cancel()
            motion.stopDeviceMotionUpdates()
        }
        let worker = Task.detached { [stream = samples.stream, start] in
            var meter = DashboardMeter(start: start)
            for await sample in stream {
                guard !Task.isCancelled else { break }
                meter.accept(sample)
                if case let .finish(end, displayedWeather, source) = sample {
                    let qualifies = TimelineBuilder.meetsTransportMinimums(
                        distance: meter.reading.kilometers * 1000, duration: end.timeIntervalSince(meter.start)
                    ) && TimelineBuilder.meetsTransportSpan(TimelineBuilder.calculateMaxDiameter(meter.coordinates))
                    let summary = qualifies ? DashboardSummary(meter: meter, end: end,
                        displayedWeather: displayedWeather, source: source) : nil
                    if !qualifies { meter.originLookup?.cancel() }
                    await MainActor.run { onFinish(summary) }
                    break
                }
                guard case .refresh = sample else { continue }
                let value = meter.reading
                await MainActor.run { reading = value }
            }
        }
        await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    private var instruments: some View {
        VStack(spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    if let weather {
                        let temperature = weather.temperature.converted(to: .celsius).value
                            .formatted(.number.precision(.fractionLength(0)))
                        Text(weather.date, style: .time)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        HStack(spacing: 4) {
                            DashboardWeatherIcon(symbol: weather.symbolName, description: weather.condition.description)
                            auxiliaryReading(temperature, unit: "°C")
                        }
                        .font(.headline.monospacedDigit())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("\(weather.date, style: .time) 预报，\(weather.condition.description)"))
                        .accessibilityValue(Text("\(temperature) 摄氏度"))
                        if let attribution {
                            Link(destination: attribution.legalPageURL) {
                                AsyncImage(url: attribution.combinedMarkDarkURL) { image in
                                    image.resizable().scaledToFit()
                                } placeholder: { Text(" Weather").font(.caption2) }
                            }
                            .frame(height: 11)
                            .opacity(0.35)
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityLabel("Apple Weather 数据来源")
                        }
                    } else {
                        Text(weatherPlaceholder).font(.headline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SwiftUI.TimelineView(.periodic(from: start, by: 1)) { tick in
                    let elapsed = max(0, tick.date.timeIntervalSince(start)).rounded(.down)
                    Text(Duration.seconds(elapsed).formatted(.time(pattern: elapsed < 3600
                        ? .minuteSecond
                        : .hourMinute(padHourToLength: 1, roundSeconds: .down))))
                        .font(.system(size: elapsedFontSize, weight: .semibold).monospacedDigit())
                        .fixedSize()
                }
                metric("里程", number(reading.kilometers, places: 2), unit: "km", alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            Spacer(minLength: 0)
            SegmentSpeed(speed: reading.speed)
                .frame(maxWidth: 340, maxHeight: 138)
                .accessibilityLabel("时速 \(number(reading.speed)) 公里")
            Text("km/h").font(.caption.bold()).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline) {
                metric("均速", number(reading.average), unit: "km/h")
                    .frame(maxWidth: .infinity, alignment: .leading)
                metric("海拔", number(reading.altitude), unit: "m", alignment: .center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
                metric("最高", number(reading.highest), unit: "km/h", alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding()
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private func number(_ value: Double?, places: Int = 0) -> String {
        value?.formatted(.number.grouping(.never).precision(.fractionLength(places))) ?? "—"
    }

    private func auxiliaryReading(_ value: String, unit: String) -> some View {
        readingText(value, unit: unit)
    }

    private func readingText(_ value: String, unit: String) -> Text {
        let suffix = Text(unit).font(.caption2).foregroundColor(.secondary)
        return Text("\(value) \(suffix)")
    }

    private func metric(_ title: String, _ value: String, unit: String, alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            auxiliaryReading(value, unit: unit).font(.headline.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SegmentSpeed: View {
    let speed: Double?
    private static let glowMargin: CGFloat = 24
    private static let masks = [63, 6, 91, 79, 102, 109, 125, 7, 127, 111]
    // One beveled bar, reused horizontally and vertically in mask-bit order.
    private static let segments: [Path] = {
        var bar = Path()
        bar.addLines([CGPoint(x: -4.3, y: 0), CGPoint(x: -3.4, y: -0.9), CGPoint(x: 3.4, y: -0.9),
                      CGPoint(x: 4.3, y: 0), CGPoint(x: 3.4, y: 0.9),
                      CGPoint(x: -3.4, y: 0.9)])
        bar.closeSubpath()
        func placed(_ x: CGFloat, _ y: CGFloat, vertical: Bool = false) -> Path {
            bar.applying(CGAffineTransform(translationX: x, y: y)
                .rotated(by: vertical ? .pi / 2 : 0))
        }
        return [placed(4.5, 0), placed(9, 4.5, vertical: true), placed(9, 13.5, vertical: true),
                placed(4.5, 18), placed(0, 13.5, vertical: true), placed(0, 4.5, vertical: true),
                placed(4.5, 9)]
    }()

    var body: some View {
        Canvas { context, size in
            let digits = speed.flatMap { $0.isFinite ? Int(min(999, max(0, $0.rounded()))) : nil }
            let width = CGFloat(3 * 13 - 4)
            let margin = Self.glowMargin
            let scale = min((size.height - 2 * margin) / 22, (size.width - 2 * margin) / (width + 4))
            guard scale > 0 else { return }
            let placement = CGAffineTransform(translationX: (size.width - width * scale) / 2,
                                              y: (size.height - 18 * scale) / 2)
                .scaledBy(x: scale, y: scale)
            var illuminated = Path()
            var offset: CGFloat = 0
            for place in [100, 10, 1] {
                var mask = 0
                if let digits, place == 1 || digits >= place {
                    mask = Self.masks[(digits / place) % 10]
                }
                let translation = placement.translatedBy(x: offset, y: 0)
                for (i, segment) in Self.segments.enumerated() {
                    if mask & (1 << i) == 0 {
                        context.fill(segment.applying(translation), with: .color(.white.opacity(0.07)))
                    } else {
                        illuminated.addPath(segment, transform: translation)
                    }
                }
                offset += 13
            }
            // Apply both halos in display points so the digit transform cannot magnify the blur.
            context.addFilter(.shadow(color: Color.dfkAccent.opacity(0.95), radius: scale))
            context.addFilter(.shadow(color: .cyan.opacity(0.85), radius: scale * 0.35))
            context.fill(illuminated, with: .color(.white))
        }
        .padding(-Self.glowMargin)
    }
}

struct DashboardSummary: Identifiable {
    let id: UUID
    let start: Date
    let transport: TransportType?
    let range: String
    let duration: String
    let distance: String
    let average: String
    let highest: String
    let altitude: String
    fileprivate let origin: CLLocation?
    fileprivate let destination: CLLocation?
    fileprivate let originLookup: Task<(name: String, city: String?), Never>?
    let archivedPoints: [CodableCoordinate]
    let coordinates: [CLLocationCoordinate2D]
    let routes: BrowseRouteBatch
    let brandSlogan: String
    let weatherHours: [(start: Date, location: CLLocation)]
    let end: Date

    fileprivate let fallbackWeather: DashboardWeatherHistory?

    fileprivate init(meter: DashboardMeter, end: Date, displayedWeather: HourWeather?, source: URL?) {
        func number(_ value: Double?, places: Int = 0) -> String {
            value?.formatted(.number.precision(.fractionLength(places))) ?? "—"
        }
        let seconds = max(0, end.timeIntervalSince(meter.start))
        id = UUID()
        start = meter.start
        brandSlogan = AppConfig.shared.randomShareBrandSlogan()
        let meters = meter.reading.kilometers * 1000
        if meter.coordinates.count >= 2, meters > 0, seconds > 0,
           meters / seconds * 3.6 >= AppConfig.shared.speedThresholdStationary {
            transport = TransportType.from(speed: meters / seconds, duration: seconds,
                                           distanceMeters: meters, pointCount: meter.coordinates.count)
        } else {
            transport = nil
        }
        let finishDate: Date.FormatStyle.DateStyle = Calendar.current.isDate(meter.start, inSameDayAs: end) ? .omitted : .abbreviated
        range = meter.start.formatted(date: .abbreviated, time: .shortened) + " – " + end.formatted(date: finishDate, time: .shortened)
        duration = Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .hourMinuteSecond))
        distance = number(meter.reading.kilometers, places: 2)
        average = number(meter.coordinates.count > 1 && seconds > 0 ? meter.reading.kilometers * 3600 / seconds : nil)
        highest = number(meter.reading.highest)
        altitude = number(meter.altitudeCount > 0 ? meter.altitudeMean : nil)
        routes = meter.reading.routes
        origin = meter.origin
        destination = meter.previous
        originLookup = meter.originLookup
        archivedPoints = zip(meter.coordinates, meter.timestamps).map { CodableCoordinate(lat: $0.0.latitude, lon: $0.0.longitude, timestamp: $0.1) }
        coordinates = meter.coordinates
        fallbackWeather = displayedWeather.map {
            DashboardWeatherHistory(conditions: [.init(id: $0.symbolName, description: $0.condition.description)],
                                    temperature: number($0.temperature.converted(to: .celsius).value) + "°C",
                                    source: source, forecastTime: $0.date)
        }
        self.end = end
        weatherHours = meter.weatherHours
    }
}

private struct SavedDashboard: Codable {
    let id: UUID
    let start, end: Date
    let title: String
    let city: String?
    let transport: TransportType?
    let range, duration, distance, average, highest, altitude, slogan: String
    let points: [CodableCoordinate]
    let weather: DashboardWeatherHistory?
}

private extension DashboardSummary {
    init(saved: SavedDashboard) {
        id = saved.id
        start = saved.start
        end = saved.end
        range = saved.range
        duration = saved.duration
        distance = saved.distance
        average = saved.average
        highest = saved.highest
        altitude = saved.altitude
        transport = saved.transport
        brandSlogan = saved.slogan
        origin = nil
        destination = nil
        originLookup = nil
        weatherHours = []
        fallbackWeather = saved.weather
        let points = saved.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        archivedPoints = saved.points
        coordinates = points
        routes = points.count < 2 ? .empty : BrowseRouteBatch(lines: [.init(polyline: MKPolyline(coordinates: points, count: points.count), dashed: false)])
    }
}

actor DashboardArchive {
    static let shared = DashboardArchive()

    fileprivate func save(_ summary: DashboardSummary, title: String, city: String?, type: TransportType?, weather: DashboardWeatherHistory?) throws {
        let record = SavedDashboard(id: summary.id, start: summary.start, end: summary.end, title: title, city: city,
            transport: type, range: summary.range, duration: summary.duration, distance: summary.distance,
            average: summary.average, highest: summary.highest, altitude: summary.altitude, slogan: summary.brandSlogan,
            points: summary.archivedPoints, weather: weather)
        let filename = "\(summary.start.timeIntervalSince1970)_\(summary.end.timeIntervalSince1970)_\(summary.id).json"
        try JSONEncoder().encode(record).write(to: DashboardRouteArchive.directory().appendingPathComponent(filename), options: .atomic)
    }

    func open(_ url: URL) throws -> (DashboardSummary, String, String?) {
        let saved = try JSONDecoder().decode(SavedDashboard.self, from: Data(contentsOf: url))
        return (DashboardSummary(saved: saved), saved.title, saved.city)
    }
}

struct DashboardSummaryInfo: View {
    let transport: Transport
    @State private var matches: [URL] = []
    @State private var opened: DashboardSummary?
    @State private var title = ""
    @State private var city: String?
    @State private var failure = false
    @AppStorage("dashboardArchiveRevision") private var revision = ""
    var body: some View {
        HStack(spacing: 0) {
            if matches.count == 1, let file = matches.first {
                Button { open(file) } label: { Image(systemName: "info.circle") }
                    .dfkCircleGlassButtonStyle(diameter: 26)
            } else if matches.count > 1 {
                Menu {
                    ForEach(matches, id: \.self) { file in
                        if let time = Double(String(file.lastPathComponent.prefix { $0 != "_" })) {
                            Button(Date(timeIntervalSince1970: time).formatted(date: .omitted, time: .standard)) { open(file) }
                        }
                    }
                } label: { Image(systemName: "info.circle") }.dfkCircleGlassButtonStyle(diameter: 26)
            }
        }
        .accessibilityLabel("查看行程小结")
        .task(id: "\(transport.startTime)_\(transport.endTime)_\(revision)") {
            let files = try? await Task.detached { try DashboardRouteArchive.matches(start: transport.startTime, end: transport.endTime) }.value
            if !Task.isCancelled { matches = files ?? [] }
        }
        .sheet(item: $opened) { DashboardSummarySheet(summary: $0, savedTitle: title, savedCity: city) }
        .alert("无法读取行程小结", isPresented: $failure) { Button("好") {} }
    }

    private func open(_ file: URL) {
        Task {
            do {
                let result = try await DashboardArchive.shared.open(file)
                title = result.1
                city = result.2
                opened = result.0
            } catch { failure = true }
        }
    }
}

private struct DashboardWeatherIcon: View {
    let symbol: String
    let description: String
    var renderingMode: SymbolRenderingMode = .multicolor

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(renderingMode)
            .accessibilityLabel(Text(description))
    }
}

private struct DashboardWeatherHistory: Codable {
    struct Condition: Identifiable, Codable {
        let id: String
        let description: String
    }

    let conditions: [Condition]
    let temperature: String
    let source: URL?
    var forecastTime: Date? = nil
}

private extension DashboardSummary {
    func historicalWeather() async -> DashboardWeatherHistory? {
        var temperatures: [Double] = []
        var conditions: [DashboardWeatherHistory.Condition] = []
        for hour in weatherHours {
            guard !Task.isCancelled else { return nil }
            let until = min(end, hour.start.addingTimeInterval(3600))
            guard until > hour.start,
                  let data = try? await WeatherService.shared.weather(for: hour.location, including: .hourly(startDate: hour.start, endDate: until)),
                  let sample = data.first(where: { $0.date == hour.start }) else { continue }
            temperatures.append(sample.temperature.converted(to: .celsius).value)
            if !conditions.contains(where: { $0.id == sample.symbolName }) {
                conditions.append(.init(id: sample.symbolName, description: sample.condition.description))
            }
        }
        guard let low = temperatures.min()?.rounded(), let high = temperatures.max()?.rounded() else { return nil }
        let attribution = try? await WeatherService.shared.attribution
        let temperature = low == high ? "\(Int(low))°C" : "\(Int(low))–\(Int(high))°C"
        return DashboardWeatherHistory(conditions: conditions, temperature: temperature, source: attribution?.legalPageURL ?? fallbackWeather?.source)
    }
}

struct DashboardSummarySheet: View {
    let summary: DashboardSummary
    var savedTitle: String? = nil
    var savedCity: String? = nil
    @State private var chosenType: TransportType?
    @State private var saving = false
    @State private var saved = false
    @State private var saveFailed = false
    @AppStorage("dashboardArchiveRevision") private var archiveRevision = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme
    @State private var city: String?
    @Environment(\.modelContext) private var context
    @State private var resolvedEndpoints = false
    @State private var routeTitle = "从起点到终点"
    @State private var customTitle: String?
    @State private var titleDraft = ""
    @State private var editingTitle = false
    @State private var selectedTheme: RouteVideoTheme?
    @State private var historicalWeather: DashboardWeatherHistory?
    @State private var capture = ReviewMapCapture()
    private struct CameraLayout: Equatable {
        let size: CGSize
        let visible: CGRect
    }

    @State private var pendingCenter: CLLocationCoordinate2D?
    @State private var fittedHeaderHeight: CGFloat?
    private let routeAspectRatio: CGFloat = 1.5
    private var scheme: ColorScheme {
        RouteVideoTheme.effective(selectedTheme, colorScheme: systemScheme) == .dark ? .dark : .light
    }
    private var distanceColor: Color {
        scheme == .dark ? Color(red: 0, green: 0.74, blue: 0.97) : Color(red: 0, green: 0.37, blue: 0.54)
    }
    private var durationColor: Color {
        scheme == .dark ? Color(red: 1, green: 0.87, blue: 0.12) : Color(red: 0.47, green: 0.35, blue: 0)
    }
    private var speedColor: Color {
        scheme == .dark ? Color(red: 0.21, green: 0.89, blue: 0.87) : Color(red: 0, green: 0.40, blue: 0.39)
    }
    private var altitudeColor: Color {
        scheme == .dark ? .green : Color(red: 0.09, green: 0.40, blue: 0.16)
    }
    private var weatherColor: Color {
        scheme == .dark ? .orange : Color(red: 0.65, green: 0.29, blue: 0)
    }
    private var theme: DFKShareCardTheme { scheme == .dark ? .dark : .light }
    @State private var shareImage: ShareActivityImage?
    @State private var renderFailed = false

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                ScrollViewReader { scroll in
                    ScrollView {
                        card(forSharing: false, headerLimit: viewport.size.height * 0.68, viewport: viewport.frame(in: .global))
                            .clipShape(RoundedRectangle(cornerRadius: 20))
                            .padding()
                            .id(summary.id)
                    }
                    .onChange(of: viewport.size.width) {
                        scroll.scrollTo(summary.id, anchor: .top)
                    }
                }
            }
            .navigationTitle("行程小结")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    ExportThemePicker(title: "卡片外观", selection: $selectedTheme)
                        .padding(.horizontal)
                    HStack {
                        if savedTitle == nil {
                            Button {
                                saving = true
                                Task {
                                    defer { saving = false }
                                    do {
                                        try await DashboardArchive.shared.save(summary, title: customTitle ?? routeTitle, city: city,
                                            type: chosenType ?? summary.transport, weather: historicalWeather ?? summary.fallbackWeather)
                                        archiveRevision = UUID().uuidString
                                        TimelineBuilder.timelineCache.removeAll()
                                        NotificationCenter.default.post(name: Notification.Name("FootprintDataChanged"), object: nil)
                                        saved = true
                                    } catch { saveFailed = true }
                                }
                            } label: { Label(saved ? "已保存" : "保存", systemImage: "tray.and.arrow.down") }
                            .dfkPrimaryActionButtonStyle()
                            .disabled(saving || saved)
                        }
                        Button(action: share) {
                            Label("分享行程", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }
                        .dfkPrimaryActionButtonStyle()
                    }
                    .disabled(savedTitle == nil && !summary.coordinates.isEmpty && !resolvedEndpoints && customTitle == nil)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
            }
        }
        .presentationDragIndicator(.visible)
        .alert("保存失败，请重试", isPresented: $saveFailed) { Button("好") {} }
        .task(id: summary.id) {
            if let savedTitle { routeTitle = savedTitle; city = savedCity; return }
            guard let origin = summary.origin, let destination = summary.destination,
                  let first = summary.coordinates.first, let last = summary.coordinates.last else { return }
            let container = context.container
            let saved = await Task.detached {
                let places = (try? ModelContext(container).fetch(FetchDescriptor<Place>())) ?? []
                return (LocationManager.matchedPlace(for: first, in: places)?.name,
                        LocationManager.matchedPlace(for: last, in: places)?.name)
            }.value
            guard !Task.isCancelled else { return }
            func name(_ saved: String?, _ resolved: String, _ location: CLLocation) -> String {
                if let saved, !saved.isEmpty { return saved }
                if !resolved.isEmpty, resolved != "未知位置" { return resolved }
                return String(format: "%.4f°, %.4f°", location.coordinate.latitude, location.coordinate.longitude)
            }
            let startName = name(saved.0, "", origin)
            let endName = name(saved.1, "", destination)
            routeTitle = "从\(startName)到\(endName)"
            resolvedEndpoints = saved.0?.isEmpty == false && saved.1?.isEmpty == false
            let same = origin.coordinate.latitude == destination.coordinate.latitude &&
                origin.coordinate.longitude == destination.coordinate.longitude
            async let arrival: (name: String, city: String?)? = same ? nil : TimelineBuilder.resolveEndpoint(coordinate: destination.coordinate)
            var start = await summary.originLookup?.value
            if start?.name.isEmpty != false {
                start = await TimelineBuilder.resolveEndpoint(coordinate: origin.coordinate)
            }
            guard !Task.isCancelled else { return }
            city = start?.city
            let resolvedStart = name(saved.0, start?.name ?? "", origin)
            routeTitle = "从\(resolvedStart)到\(endName)"
            let end = await arrival ?? start
            guard !Task.isCancelled else { return }
            city = start?.city ?? end?.city
            if let originCity = start?.city, let endCity = end?.city, originCity != endCity {
                city = "\(originCity) → \(endCity)"
            }
            routeTitle = "从\(resolvedStart)到\(name(saved.1, end?.name ?? "", destination))"
            resolvedEndpoints = true
        }
        .alert("编辑行程标题", isPresented: $editingTitle) {
            TextField("行程标题", text: $titleDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let title = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                customTitle = title.isEmpty ? nil : title
                saved = false
            }
        }
        .task { historicalWeather = await summary.historicalWeather() }
        .sheet(item: $shareImage) { item in
            ActivityView(activityItems: [item.image])
        }
        .alert("图片生成失败，请重试", isPresented: $renderFailed) {
            Button("好", role: .cancel) {}
        }
    }

    private let cardPadding: CGFloat = 20

    private var transportIcon: some View {
        Image(systemName: (chosenType ?? summary.transport)?.sfSymbol ?? "questionmark.circle")
            .resizable()
            .scaledToFit()
            .frame(width: 26, height: 26)
            .foregroundStyle(Color.dfkAccent)
    }

    private func card(forSharing: Bool, mapImage: UIImage? = nil, headerLimit: CGFloat, viewport: CGRect? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.aspectRatio(routeAspectRatio, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: headerLimit)
                .overlay {
                    if summary.coordinates.isEmpty {
                        Text("本次暂无定位轨迹").font(.caption)
                            .padding(8).background(.regularMaterial, in: Capsule())
                    }
                }
                .accessibilityLabel("本次出行轨迹地图")
                VStack(alignment: .leading, spacing: 5) {
                    if let city, !city.isEmpty {
                        Label(city, systemImage: "location.circle.fill")
                            .font(.subheadline.weight(.medium))
                    }
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .top, spacing: 6) {
                                Text(customTitle ?? routeTitle)
                                    .font(.system(.title3, design: .rounded, weight: .semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                if !forSharing {
                                    Button {
                                        titleDraft = customTitle ?? routeTitle
                                        editingTitle = true
                                    } label: {
                                        Image(systemName: "pencil").font(.caption.weight(.semibold))
                                    }
                                    .dfkCircleGlassButtonStyle(diameter: 24)
                                    .accessibilityLabel("编辑行程标题")
                                }
                            }
                            Text(summary.range).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if forSharing {
                            transportIcon.frame(width: 44, height: 44)
                        } else {
                            SelectionPopover {
                                ForEach(TransportType.allCases, id: \.self) { type in
                                    SelectedMenuOption(selected: (chosenType ?? summary.transport) == type) { chosenType = type; saved = false } label: {
                                        Label(type.localizedName, systemImage: type.sfSymbol)
                                    }
                                }
                            } label: { transportIcon }
                            .dfkCircleGlassButtonStyle(diameter: 44)
                            .accessibilityLabel("交通方式，\((chosenType ?? summary.transport)?.localizedName ?? "未判定")")
                        }
                    }
                }
                .padding(cardPadding)
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 14) {
                    GridRow {
                        statistic("累计里程", summary.distance, unit: "km", color: distanceColor)
                        statistic("出行时长", summary.duration, color: durationColor)
                    }
                    GridRow {
                        statistic("平均速度", summary.average, unit: "km/h", color: speedColor)
                        statistic("最高速度", summary.highest, unit: "km/h", color: speedColor)
                    }
                    GridRow {
                        statistic("平均海拔", summary.altitude, unit: "m", color: altitudeColor)
                        if let historicalWeather = historicalWeather ?? summary.fallbackWeather {
                            VStack(alignment: .leading, spacing: 3) {
                                Group {
                                    if let time = historicalWeather.forecastTime {
                                        Text("\(time, style: .time) 预报")
                                    } else {
                                        Text("沿途天气")
                                    }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: 4) {
                                    ForEach(historicalWeather.conditions) { condition in
                                        DashboardWeatherIcon(symbol: condition.id, description: condition.description, renderingMode: .monochrome)
                                    }
                                    Text(historicalWeather.temperature)
                                }
                                .foregroundStyle(weatherColor)
                                .font(.headline.monospacedDigit())
                                .accessibilityElement(children: .combine)

                                Group {
                                    if !forSharing, let source = historicalWeather.source {
                                        Link(" Weather", destination: source)
                                            .accessibilityLabel("Apple Weather 数据来源")
                                    } else {
                                        Text(" Weather")
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(cardPadding)
                .background(theme.foreground.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .background {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .global)
                    let header = CGRect(origin: frame.origin, size: CGSize(
                        width: frame.width, height: min(headerLimit, frame.height, frame.width / routeAspectRatio)))
                    let exposed = header.intersection(viewport ?? header)
                    routeBackdrop(mapImage: mapImage, headerHeight: header.height, layout: CameraLayout(size: geometry.size,
                        visible: exposed.offsetBy(dx: -frame.minX, dy: -frame.minY)))
                }
            }
            if forSharing {
                Divider()
                DFKShareTemplateStyle(displayScale: 1 / 3, brandName: DFKShareCardPayload.defaultBrandName,
                                      brandSlogan: summary.brandSlogan)
                    .footer(qrCode: ShareCardQRCode(scale: 1 / 3, dark: scheme == .dark),
                            foreground: theme.foreground, secondary: theme.secondary)
                    .padding(cardPadding)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(theme.foreground)
        .background(theme.background)
        .environment(\.colorScheme, scheme)
    }

    private func routeBackdrop(mapImage: UIImage?, headerHeight: CGFloat, layout: CameraLayout) -> some View {
        let size = layout.size
        return Group {
            if let mapImage {
                Image(uiImage: mapImage).resizable()
            } else {
                Map(initialPosition: .automatic, interactionModes: []) {
                    BrowseMapRoutes(routes: summary.routes)
                    if let first = summary.coordinates.first {
                        Annotation("起点", coordinate: first) { TransportEndpointIcon(isStart: true) }.annotationTitles(.hidden)
                    }
                    if summary.coordinates.count > 1, let last = summary.coordinates.last {
                        Annotation("终点", coordinate: last) { TransportEndpointIcon(isStart: false) }.annotationTitles(.hidden)
                    }
                }
                .mapStyle(BrowseMapSettings.shared.value.mapStyle(elevation: .automatic, pointsOfInterest: .all))
                .onMapCameraChange(frequency: .onEnd) { _ in
                    guard let center = pendingCenter, let area = capture.area,
                          let map = capture.mapView else { return }
                    pendingCenter = nil
                    let actual = map.convert(center, toPointTo: map)
                    let target = area.convert(CGPoint(x: layout.visible.midX, y: layout.visible.midY), to: map)
                    let dx = actual.x - target.x
                    let dy = actual.y - target.y
                    guard hypot(dx, dy) > 1 else { return }
                    let current = map.convert(map.centerCoordinate, toPointTo: map)
                    map.setCenter(map.convert(CGPoint(x: current.x + dx, y: current.y + dy),
                                              toCoordinateFrom: map), animated: true)
                }
                .task(id: layout) {
                    fittedHeaderHeight = headerHeight
                    pendingCenter = nil
                    let visible = layout.visible
                    guard !visible.isNull, visible.width > 1, visible.height > 1 else { return }
                    let rect = await Task.detached { [coordinates = summary.coordinates] in
                        FootprintCameraFraming.mapRect(coordinates: coordinates, viewport: visible.size,
                                                       visibleRect: CGRect(origin: .zero, size: visible.size))
                    }.value
                    guard let rect else { return }
                    // Rotation can update SwiftUI's geometry before MapKit lays out its view.
                    while !Task.isCancelled {
                        if let area = capture.area, let map = capture.mapView,
                           abs(area.bounds.width - size.width) < 1,
                           abs(area.bounds.height - size.height) < 1 {
                            map.layoutIfNeeded()
                            let target = area.convert(visible, to: map).intersection(map.bounds)
                            if !target.isEmpty, !target.isNull,
                               abs(target.width - visible.width) < 1,
                               abs(target.height - visible.height) < 1 {
                                let padding = UIEdgeInsets(top: target.minY - map.bounds.minY,
                                    left: target.minX - map.bounds.minX,
                                    bottom: map.bounds.maxY - target.maxY, right: map.bounds.maxX - target.maxX)
                                pendingCenter = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
                                map.setVisibleMapRect(rect, edgePadding: padding, animated: true)
                                break
                            }
                        }
                        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    }
                }
                .background(ReviewMapCaptureArea(capture: capture))
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay {
            VStack(spacing: 0) {
                Color.clear.frame(height: max(0, headerHeight - 36))
                LinearGradient(colors: [.clear, theme.background.opacity(0.84)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 76)
                theme.background.opacity(0.84)
            }
            .allowsHitTesting(false)
        }
    }

    private func statistic(_ label: String, _ value: String, unit: String? = nil, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color)
                if let unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor private func share() {
        guard let map = capture.mapImage() else { renderFailed = true; return }
        let renderer = ImageRenderer(content: card(forSharing: true, mapImage: map, headerLimit: fittedHeaderHeight ?? map.size.width / routeAspectRatio).frame(width: map.size.width).fixedSize(horizontal: false, vertical: true))
        renderer.scale = 3
        renderer.isOpaque = true
        renderer.colorMode = .nonLinear
        var image: UIImage?
        renderer.render(rasterizationScale: renderer.scale) { size, draw in
            let scale = renderer.scale
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: Int(ceil(size.width * scale)),
                                         height: Int(ceil(size.height * scale)), bitsPerComponent: 8,
                                         bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            bitmap.scaleBy(x: scale, y: scale)
            draw(bitmap)
            if let cgImage = bitmap.makeImage() {
                image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
            }
        }
        guard let image else { renderFailed = true; return }
        shareImage = ShareActivityImage(image: image)
    }
}
