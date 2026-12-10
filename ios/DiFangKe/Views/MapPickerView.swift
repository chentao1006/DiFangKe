import SwiftUI
import MapKit
import Foundation

struct MapPickerView: View {
    @Binding var selectedCoord: CLLocationCoordinate2D?
    @Binding var radius: Float
    @Binding var address: String
    var inferredPlaceName: Binding<String?>? = nil
    let centerTrigger: UUID
    @Binding var shouldSnapToUser: Bool
    let userCoord: CLLocationCoordinate2D?
    var radiusTrigger: UUID = UUID()
    var snapRegionMeters: CLLocationDistance = 600
    var initialRegionMeters: CLLocationDistance? = nil
    var onCenterSelected: ((CLLocationCoordinate2D) -> Void)? = nil
    var onMovementBegan: (() -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            _MapPickerView(
                containerWidth: proxy.size.width,
                selectedCoord: $selectedCoord,
                radius: $radius,
                address: $address,
                inferredPlaceName: inferredPlaceName,
                centerTrigger: centerTrigger,
                shouldSnapToUser: $shouldSnapToUser,
                userCoord: userCoord,
                radiusTrigger: radiusTrigger,
                snapRegionMeters: snapRegionMeters,
                initialRegionMeters: initialRegionMeters,
                onCenterSelected: onCenterSelected,
                onMovementBegan: onMovementBegan
            )
            .frame(minWidth: 1, minHeight: 1)
        }
    }
}

struct _MapPickerView: UIViewRepresentable {
    let containerWidth: CGFloat
    @Binding var selectedCoord: CLLocationCoordinate2D?
    @Binding var radius: Float
    @Binding var address: String
    var inferredPlaceName: Binding<String?>?
    let centerTrigger: UUID
    @Binding var shouldSnapToUser: Bool
    let userCoord: CLLocationCoordinate2D?
    var radiusTrigger: UUID = UUID()
    var snapRegionMeters: CLLocationDistance = 600
    var initialRegionMeters: CLLocationDistance? = nil
    var onCenterSelected: ((CLLocationCoordinate2D) -> Void)? = nil
    var onMovementBegan: (() -> Void)? = nil

    func makeUIView(context: Context) -> MKMapView {
        let map = SafeMKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.isZoomEnabled = true
        map.isScrollEnabled = true
        map.isRotateEnabled = false // Keep it simple for better center-pin UX
        map.isPitchEnabled = false

        // 1. Initial Position Setup
        let center = selectedCoord ?? userCoord ?? CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        
        if let initialRegionMeters {
            map.setRegion(
                MKCoordinateRegion(
                    center: center,
                    latitudinalMeters: initialRegionMeters,
                    longitudinalMeters: initialRegionMeters
                ),
                animated: false
            )
        // If we have a radius already (Edit Mode), calculate the initial zoom to fit the circle
        } else if let currentRadius = radius > 0 ? radius : nil {
            let mapWidth = IPhoneDuo.isCurrent ? max(1, containerWidth) : UIScreen.main.bounds.width
            let ratio = mapWidth / 120.0
            let region = MKCoordinateRegion(center: center, 
                                          latitudinalMeters: Double(currentRadius) * 2 * ratio,
                                          longitudinalMeters: Double(currentRadius) * 2 * ratio)
            map.setRegion(region, animated: false)
        } else {
            map.setRegion(MKCoordinateRegion(center: center,
                                              span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)),
                          animated: false)
        }
        
        // Pre-fetch address if we don't have one
        if onCenterSelected == nil && (address.isEmpty || address == "正在解析位置...") {
            context.coordinator.updateAddress(for: center)
        }
        
        return map
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.onCenterSelected = onCenterSelected
        context.coordinator.onMovementBegan = onMovementBegan
        guard onCenterSelected == nil else { return }
        guard let safeMap = mapView as? SafeMKMapView else { return }
        
        // Capture properties needed for update
        let currentSnap = shouldSnapToUser
        let currentSelectedCoord = selectedCoord
        let currentCenterTrigger = centerTrigger
        let currentRadiusTrigger = radiusTrigger
        let currentRadius = radius
        
        let updateBlock = { [weak coordinator = context.coordinator, weak safeMap] in
            guard let safeMap, let coordinator else { return }
            
            if currentSnap {
                if let userLoc = safeMap.userLocation.location {
                    safeMap.setCenter(userLoc.coordinate, animated: true)
                    let region = MKCoordinateRegion(center: userLoc.coordinate, latitudinalMeters: snapRegionMeters, longitudinalMeters: snapRegionMeters)
                    safeMap.setRegion(region, animated: true)
                }
                DispatchQueue.main.async { self.shouldSnapToUser = false }
            } else if let coord = currentSelectedCoord, coordinator.lastTrigger != currentCenterTrigger {
                safeMap.setCenter(coord, animated: true)
                coordinator.lastTrigger = currentCenterTrigger
            }
            
            if coordinator.lastRadiusTrigger != currentRadiusTrigger {
                coordinator.lastRadiusTrigger = currentRadiusTrigger
                coordinator.isUpdatingFromSlider = true
                let center = currentSelectedCoord ?? safeMap.centerCoordinate
                let screenCircleDiameter = 120.0
                let mapWidth = Double(safeMap.bounds.width)
                guard mapWidth > 0 else { return }
                let spanMeters = Double(currentRadius) * 2.0 * (mapWidth / screenCircleDiameter)
                let region = MKCoordinateRegion(center: center, latitudinalMeters: spanMeters, longitudinalMeters: spanMeters)
                safeMap.setRegion(region, animated: false) // Change to false to stop drift
                
                // Immediately sync back to avoid next frame update calculation drift
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    coordinator.isUpdatingFromSlider = false
                }
            }
        }
        
        safeMap.onLayoutSubviews = { [weak safeMap] in
            guard let safeMap else { return }
            if safeMap.bounds.width > 10 && safeMap.bounds.height > 10 {
                updateBlock()
            }
        }
        
        if safeMap.bounds.width > 10 && safeMap.bounds.height > 10 {
            updateBlock()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedCoord: $selectedCoord, radius: $radius, address: $address, inferredPlaceName: inferredPlaceName, radiusTrigger: radiusTrigger, onCenterSelected: onCenterSelected, onMovementBegan: onMovementBegan)
    }

    class Coordinator: NSObject, MKMapViewDelegate {
        @Binding var selectedCoord: CLLocationCoordinate2D?
        @Binding var radius: Float
        @Binding var address: String
        var inferredPlaceName: Binding<String?>?
        var onCenterSelected: ((CLLocationCoordinate2D) -> Void)?
        var onMovementBegan: (() -> Void)?
        var lastTrigger: UUID?
        var lastRadiusTrigger: UUID
        var isUpdatingFromSlider = false
        
        private let screenCircleRadius: CGFloat = 60 // 120pt / 2
        private let geocoder = CLGeocoder()
        private var lastSpan: MKCoordinateSpan?
        private var geocodeRequestID = UUID()
        private var hasDeliveredInitialCenter = false
        private var isUserMovingCenter = false

        init(selectedCoord: Binding<CLLocationCoordinate2D?>, radius: Binding<Float>, address: Binding<String>, inferredPlaceName: Binding<String?>?, radiusTrigger: UUID, onCenterSelected: ((CLLocationCoordinate2D) -> Void)?, onMovementBegan: (() -> Void)?) {
            _selectedCoord = selectedCoord
            _radius = radius
            _address = address
            self.inferredPlaceName = inferredPlaceName
            self.lastRadiusTrigger = radiusTrigger
            self.onCenterSelected = onCenterSelected
            self.onMovementBegan = onMovementBegan
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            lastSpan = mapView.region.span
            // MapKit also reports region changes during layout. Only gestures
            // invalidate a settled selection; resizing must not restart lookup.
            if onCenterSelected != nil, hasActiveGesture(in: mapView), !isUserMovingCenter {
                isUserMovingCenter = true
                guard let onMovementBegan else { return }
                DispatchQueue.main.async { onMovementBegan() }
            }
        }

        private func hasActiveGesture(in view: UIView) -> Bool {
            if view.gestureRecognizers?.contains(where: { $0.state == .began || $0.state == .changed }) == true {
                return true
            }
            return view.subviews.contains { hasActiveGesture(in: $0) }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let center = mapView.centerCoordinate
            if let onCenterSelected {
                guard !hasDeliveredInitialCenter || isUserMovingCenter else { return }
                hasDeliveredInitialCenter = true
                isUserMovingCenter = false
                DispatchQueue.main.async { onCenterSelected(center) }
                return
            }
            let currentSpan = mapView.region.span
            
            // 1. Calculate geographical radius based on circle overlay size
            let mapPointsPerMeter = MKMapPointsPerMeterAtLatitude(center.latitude)
            let mapPointsPerScreenPoint = mapView.visibleMapRect.size.width / Double(mapView.bounds.width)
            let actualRadiusInMeters = (Double(screenCircleRadius) * mapPointsPerScreenPoint) / mapPointsPerMeter
            
            var didMoveSignificantly = false
            if let oldCoord = self.selectedCoord {
                let oldLoc = CLLocation(latitude: oldCoord.latitude, longitude: oldCoord.longitude)
                let newLoc = CLLocation(latitude: center.latitude, longitude: center.longitude)
                
                if oldLoc.distance(from: newLoc) > 10.0 {
                    didMoveSignificantly = true
                }
            } else {
                didMoveSignificantly = true
            }
            
            // Sync values to bindings
            DispatchQueue.main.async {
                // If not updating from slider, sync map radius back to binding
                if !self.isUpdatingFromSlider {
                    // Update radius if it changed significantly (> 0.5m) to avoid jitter
                    if abs(Double(self.radius) - actualRadiusInMeters) > 0.5 {
                        self.radius = Float(actualRadiusInMeters)
                    }
                }
                
                if didMoveSignificantly {
                    self.selectedCoord = center
                }
            }
            
            if didMoveSignificantly {
                updateAddress(for: center)
            }
            lastSpan = currentSpan
        }
        
        func updateAddress(for coord: CLLocationCoordinate2D) {
            // Do not replace the label while a request is still in flight. That
            // causes the UI to flash an "unknown" coordinate on every small pan.
            // We only fall back after this specific request has actually failed.
            let requestID = UUID()
            geocodeRequestID = requestID
            let coordinateText = String(format: "%.6f, %.6f", coord.latitude, coord.longitude)

            geocoder.cancelGeocode()
            geocoder.reverseGeocodeLocation(
                CLLocation(latitude: coord.latitude, longitude: coord.longitude),
                preferredLocale: Locale(identifier: "zh_CN")
            ) { [weak self] placemarks, _ in
                guard let self, self.geocodeRequestID == requestID else { return }
                guard let pm = placemarks?.first else {
                    self.resolveWithOpenStreetMapFallback(
                        for: coord,
                        requestID: requestID,
                        coordinateText: coordinateText
                    )
                    return
                }

                let poiName = pm.areasOfInterest?.first
                let cleaned: (String?) -> String? = { value in
                    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
                    // Nominatim-style localized data sometimes contains both
                    // simplified and traditional variants separated by `;`.
                    return value.split(separator: ";", maxSplits: 1).first.map(String.init)
                }
                // Some overseas placemarks contain only ISO country code and no
                // localized `country` string. Convert the code ourselves so the
                // country is never lost merely because that optional is empty.
                let countryName = cleaned(pm.country)
                    ?? pm.isoCountryCode.flatMap { Locale(identifier: "zh_CN").localizedString(forRegionCode: $0) }
                let placeName = [poiName, pm.name, pm.thoroughfare, pm.locality, pm.administrativeArea, countryName]
                    .compactMap(cleaned)
                    .first
                // A reverse-geocoding response without a POI can still reliably
                // identify a country, state/province, or city. Keep overseas
                // hierarchy, while preserving the original concise China format.
                let addressParts = (pm.isoCountryCode == "CN"
                    ? [pm.locality, pm.subLocality, pm.thoroughfare, pm.subThoroughfare]
                    : [countryName, pm.administrativeArea, pm.subAdministrativeArea, pm.locality, pm.subLocality, pm.thoroughfare, pm.subThoroughfare])
                    .compactMap(cleaned)
                    .reduce(into: [String]()) { parts, part in
                        if !parts.contains(part) { parts.append(part) }
                    }
                guard let placeName, !addressParts.isEmpty else {
                    self.resolveWithOpenStreetMapFallback(
                        for: coord,
                        requestID: requestID,
                        coordinateText: coordinateText
                    )
                    return
                }

                DispatchQueue.main.async {
                    guard self.geocodeRequestID == requestID else { return }
                    self.address = pm.isoCountryCode == "CN"
                        ? addressParts.joined()
                        : addressParts.joined(separator: " ")
                    self.inferredPlaceName?.wrappedValue = placeName
                }
            }
        }

        private func resolveWithOpenStreetMapFallback(
            for coordinate: CLLocationCoordinate2D,
            requestID: UUID,
            coordinateText: String
        ) {
            Task { [weak self] in
                let result = await OpenStreetMapGeocoder.shared.lookup(coordinate: coordinate)
                DispatchQueue.main.async {
                    guard let self, self.geocodeRequestID == requestID else { return }
                    if let result {
                        self.address = result.address
                        self.inferredPlaceName?.wrappedValue = result.placeName
                    } else {
                        self.address = coordinateText
                        self.inferredPlaceName?.wrappedValue = "未知地点"
                    }
                }
            }
        }
    }
}

/// Secondary reverse-geocoder used only after Apple's service returns no usable
/// placemark. Nominatim is backed by OpenStreetMap and its public endpoint
/// requires low request volume, so results are cached and calls are serialized
/// to at most one per second.
actor OpenStreetMapGeocoder {
    private static let userAgent = "DiFangKe/1.0 (https://ct106.com; contact: support@ct106.com)"
    private static let contactEmail = "support@ct106.com"
    struct Result: Sendable {
        let placeName: String
        let address: String
        let countryCode: String?
        let countryName: String?
        let cityName: String?
        var pointOfInterestName: String? = nil
    }

    struct SearchResult: Sendable {
        let name: String
        let address: String
        let coordinate: CLLocationCoordinate2D
    }

    static let shared = OpenStreetMapGeocoder()

    private var cache: [String: Result] = [:]
    private var searchCache: [String: [SearchResult]] = [:]
    private var internationalHierarchyCache: [String: Result] = [:]
    private var pointsOfInterestCache: [String: [PlaceSearchResult]] = [:]
    private var popularPlacesCache: [String: [PlaceSearchResult]] = [:]
    private var nextRequestDate = Date.distantPast

    func lookup(coordinate: CLLocationCoordinate2D, language: String = "zh-CN") async -> Result? {
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite,
              CLLocationCoordinate2DIsValid(coordinate) else {
            return nil
        }

        let key = String(format: "%.4f,%.4f|%@", coordinate.latitude, coordinate.longitude, language)
        if let cached = cache[key] {
            return cached
        }

        await waitForRequestSlot()

        var components = URLComponents(string: "https://nominatim.openstreetmap.org/reverse")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "lat", value: String(coordinate.latitude)),
            URLQueryItem(name: "lon", value: String(coordinate.longitude)),
            URLQueryItem(name: "zoom", value: "18"),
            URLQueryItem(name: "addressdetails", value: "1"),
            URLQueryItem(name: "accept-language", value: language),
            URLQueryItem(name: "email", value: Self.contactEmail)
        ]
        guard let url = components.url else {
            return nil
        }

        var request = URLRequest(url: url)
        // Public Nominatim commonly responds in ~5 seconds from this region;
        // eight seconds is too tight once mobile DNS/TLS latency is included.
        request.timeoutInterval = 20
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return nil
            }
            guard httpResponse.statusCode == 200 else {
                return nil
            }
            let payload = try JSONDecoder().decode(NominatimReverseResponse.self, from: data)
            guard var result = makeResult(from: payload.address) else {
                return nil
            }
            if payload.category != "boundary", payload.category != "place",
               let name = payload.name, !name.isEmpty {
                result.pointOfInterestName = name
            }
            cache[key] = result
            return result
        } catch {
            return nil
        }
    }

    /// Country/city statistics need a globally reachable hierarchy service,
    /// not a POI search result. Try BigDataCloud first, then retain Nominatim
    /// as a fallback for networks where it is available.
    func lookupInternationalHierarchy(coordinate: CLLocationCoordinate2D, language: String = "zh") async -> Result? {
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite,
              CLLocationCoordinate2DIsValid(coordinate) else {
            return nil
        }
        let key = String(format: "%.4f,%.4f|%@", coordinate.latitude, coordinate.longitude, language)
        if let cached = internationalHierarchyCache[key] {
            return cached
        }

        var components = URLComponents(string: "https://api.bigdatacloud.net/data/reverse-geocode-client")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(coordinate.longitude)),
            URLQueryItem(name: "localityLanguage", value: language)
        ]
        let nominatimLanguage = language == "en" ? "en" : "zh-CN"
        guard let url = components.url else { return await lookup(coordinate: coordinate, language: nominatimLanguage) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return await lookup(coordinate: coordinate, language: nominatimLanguage)
            }
            guard httpResponse.statusCode == 200 else {
                return await lookup(coordinate: coordinate, language: nominatimLanguage)
            }
            let payload = try JSONDecoder().decode(BigDataCloudReverseResponse.self, from: data)
            guard let rawCode = payload.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawCode.isEmpty,
                  let rawCity = (payload.city ?? payload.locality ?? payload.principalSubdivision)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawCity.isEmpty else {
                return await lookup(coordinate: coordinate, language: nominatimLanguage)
            }
            let countryCode = rawCode.uppercased()
            let countryLocale = language == "en" ? Locale(identifier: "en_US") : Locale(identifier: "zh_Hans_CN")
            let countryName = countryLocale.localizedString(forRegionCode: countryCode)
                ?? payload.countryName?.split(separator: ";", maxSplits: 1).first.map(String.init)
                ?? countryCode
            let result = Result(placeName: rawCity, address: "\(countryName) \(rawCity)", countryCode: countryCode, countryName: countryName, cityName: rawCity)
            internationalHierarchyCache[key] = result
            return result
        } catch {
            return await lookup(coordinate: coordinate, language: nominatimLanguage)
        }
    }

    func search(query: String, countryCode: String = "", near coordinate: CLLocationCoordinate2D? = nil, radius: Double? = nil, bounded: Bool = true) async -> [SearchResult] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return [] }
        let cacheKey = "\(countryCode.uppercased())|\(normalizedQuery)|\(coordinate?.latitude.description ?? "")|\(coordinate?.longitude.description ?? "")|\(radius?.description ?? "")|\(bounded)"
        if let cached = searchCache[cacheKey] { return cached }

        await waitForRequestSlot()
        guard !Task.isCancelled else { return [] }
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "q", value: normalizedQuery),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "addressdetails", value: "1"),
            URLQueryItem(name: "accept-language", value: "zh-CN"),
            URLQueryItem(name: "email", value: Self.contactEmail)
        ]
        if !countryCode.isEmpty {
            components.queryItems?.append(URLQueryItem(name: "countrycodes", value: countryCode.lowercased()))
        }
        if let coordinate, let radius {
            components.queryItems?.append(contentsOf: boundedQueryItems(near: coordinate, radius: radius, bounded: bounded))
        }
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let payload = try JSONDecoder().decode([NominatimSearchResponse].self, from: data)
            let results = payload.compactMap { entry -> SearchResult? in
                guard let latitude = Double(entry.lat), let longitude = Double(entry.lon) else { return nil }
                let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
                let address = makeResult(from: entry.address)?.address ?? entry.displayName
                let name = entry.name?.split(separator: "/", maxSplits: 1).first.map(String.init)
                    ?? makeResult(from: entry.address)?.placeName
                    ?? entry.displayName
                return SearchResult(name: name, address: address, coordinate: coordinate)
            }
            searchCache[cacheKey] = results
            return results
        } catch {
            return []
        }
    }

    /// Keep successful suggestions across sheet/view-model lifetimes, for both providers.
    func popularPlaces(in scope: PlaceSearchScope) async throws -> [PlaceSearchResult] {
        let config = AppConfig.shared
        let radius = config.tripPopularPlacesRadiusKm * 1000
        let limit = config.tripPopularPlacesLimit
        let categories = config.tripPopularAppleCategories
        guard let center = scope.coordinate else { throw URLError(.badURL) }
        let key = "\(scope.countryCode)|\(scope.cityName)|\(center.latitude)|\(center.longitude)|\(radius)|\(limit)|\(categories.joined(separator: ","))|\(config.tripPopularOSMCategoryQuery)"
        if let cached = popularPlacesCache[key] { return cached }
        let request = MKLocalPointsOfInterestRequest(center: center, radius: radius)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: categories.map { MKPointOfInterestCategory(rawValue: $0) })
        let response = try? await MKLocalSearch(request: request).start()
        try Task.checkCancellation()
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let apple = (response?.mapItems ?? []).filter { item in
            let country = item.placemark.isoCountryCode
            return (country == nil || scope.countryCode.isEmpty || country?.caseInsensitiveCompare(scope.countryCode) == .orderedSame)
                && origin.distance(from: CLLocation(latitude: item.placemark.coordinate.latitude, longitude: item.placemark.coordinate.longitude)) <= radius
        }.map { PlaceSearchResult(name: $0.name ?? "", address: $0.placemark.title ?? "", coordinate: $0.placemark.coordinate) }
        let results: [PlaceSearchResult]
        if !apple.isEmpty {
            results = Array(apple.prefix(limit))
        } else {
            results = Array(try await pointsOfInterest(near: center, radius: radius).prefix(limit))
        }
        try Task.checkCancellation()
        if !results.isEmpty {
            popularPlacesCache[key] = results
            return results
        }
        // Another caller may have completed successfully while this request was waiting.
        if let cached = popularPlacesCache[key] { return cached }
        throw NSError(domain: "PlaceSearch", code: 0,
                      userInfo: [NSLocalizedDescriptionKey: "暂时未获取到当前城市的地点，请重试或搜索地点名称。"])
    }

    /// Shared bounded category search for city suggestions and unnamed map taps.
    /// Nominatim returns a selection of matches, not a complete POI inventory.
    func pointsOfInterest(near coordinate: CLLocationCoordinate2D, radius: Double) async throws -> [PlaceSearchResult] {
        let config = AppConfig.shared
        guard radius > 0, CLLocationCoordinate2DIsValid(coordinate) else { throw URLError(.badURL) }
        let category = config.tripPopularOSMCategoryQuery
        let cacheKey = "\(coordinate.latitude)|\(coordinate.longitude)|\(radius)|\(category)"
        if let cached = pointsOfInterestCache[cacheKey] { return cached }
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "q", value: "\(category) \(coordinate.latitude),\(coordinate.longitude)"),
            URLQueryItem(name: "limit", value: String(config.tripPopularPlacesLimit)),
            URLQueryItem(name: "addressdetails", value: "1"),
            URLQueryItem(name: "accept-language", value: "zh-CN"),
            URLQueryItem(name: "email", value: Self.contactEmail)
        ]
        components.queryItems?.append(contentsOf: boundedQueryItems(near: coordinate, radius: radius))
        guard let url = components.url else { throw URLError(.badURL) }
        await waitForRequestSlot()
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.timeoutInterval = config.tripPOIRequestTimeout
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard response.statusCode == 200 else {
            throw NSError(domain: "PlaceSearchHTTP", code: response.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "地点服务返回 HTTP \(response.statusCode)，请稍后重试。"])
        }
        let payload = try JSONDecoder().decode([NominatimSearchResponse].self, from: data)
        try Task.checkCancellation()
        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var seen = Set<String>()
        let results = payload.sorted { ($0.importance ?? 0) > ($1.importance ?? 0) }.compactMap { entry -> PlaceSearchResult? in
            guard let name = entry.name, !name.isEmpty,
                  let latitude = Double(entry.lat), let longitude = Double(entry.lon) else { return nil }
            let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            guard CLLocationCoordinate2DIsValid(point),
                  origin.distance(from: CLLocation(latitude: latitude, longitude: longitude)) <= radius else { return nil }
            let result = PlaceSearchResult(name: name, address: entry.displayName, coordinate: point)
            return seen.insert(result.id).inserted ? result : nil
        }
        if !results.isEmpty { pointsOfInterestCache[cacheKey] = results }
        return results
    }

    private func boundedQueryItems(near coordinate: CLLocationCoordinate2D, radius: Double, bounded: Bool = true) -> [URLQueryItem] {
        let region = MKCoordinateRegion(center: coordinate, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        let west = coordinate.longitude - region.span.longitudeDelta / 2
        let east = coordinate.longitude + region.span.longitudeDelta / 2
        let north = coordinate.latitude + region.span.latitudeDelta / 2
        let south = coordinate.latitude - region.span.latitudeDelta / 2
        return [
            URLQueryItem(name: "viewbox", value: "\(west),\(north),\(east),\(south)"),
            URLQueryItem(name: "bounded", value: bounded ? "1" : "0")
        ]
    }

    func nearbyPointOfInterest(at coordinate: CLLocationCoordinate2D) async throws -> PlaceSearchResult? {
        let config = AppConfig.shared
        let radius = config.tripMapPOIMatchRadiusMeters
        var candidates = try await pointsOfInterest(near: coordinate, radius: radius)
        try Task.checkCancellation()
        if candidates.isEmpty {
            // An unnamed map center still uses the closest available place.
            // Reuse the city-suggestion extent instead of imposing the tight
            // direct-match radius as a hard cutoff.
            candidates = try await pointsOfInterest(
                near: coordinate,
                radius: max(radius, config.tripPopularPlacesRadiusKm * 1000)
            )
        }
        try Task.checkCancellation()
        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return candidates.min {
            origin.distance(from: CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude))
                < origin.distance(from: CLLocation(latitude: $1.coordinate.latitude, longitude: $1.coordinate.longitude))
        }
    }

    private func waitForRequestSlot() async {
        let slot = max(nextRequestDate, Date())
        nextRequestDate = slot.addingTimeInterval(1)
        let wait = slot.timeIntervalSinceNow
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    private func makeResult(from address: [String: String]) -> Result? {
        func value(_ keys: String...) -> String? {
            keys.lazy.compactMap { key in
                guard let text = address[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                return text.split(separator: ";", maxSplits: 1).first.map(String.init)
            }.first
        }
        func unique(_ parts: [String?]) -> [String] {
            parts.compactMap { $0 }.reduce(into: [String]()) { result, part in
                if !result.contains(part) { result.append(part) }
            }
        }

        let countryCode = value("country_code")?.uppercased()
        let country = value("country")
            ?? countryCode.flatMap { Locale(identifier: "zh_CN").localizedString(forRegionCode: $0) }
        let city = value("city", "town", "village", "municipality", "county")
        let region = value("state", "state_district", "province")
        let locality = value("suburb", "city_district", "neighbourhood")
        let road = value("road", "pedestrian", "residential")
        let houseNumber = value("house_number")
        let placeName = value("amenity", "building", "shop", "tourism") ?? city ?? region ?? country
        guard let placeName else { return nil }

        let address = countryCode == "CN"
            ? unique([city, locality, road, houseNumber]).joined()
            : unique([country, region, city, locality, road, houseNumber]).joined(separator: " ")
        guard !address.isEmpty else { return nil }
        return Result(
            placeName: placeName,
            address: address,
            countryCode: countryCode,
            countryName: country,
            cityName: city ?? region
        )
    }
}

private struct NominatimReverseResponse: Decodable {
    let address: [String: String]
    let name: String?
    let category: String?
}

private struct BigDataCloudReverseResponse: Decodable {
    let countryName: String?
    let countryCode: String?
    let principalSubdivision: String?
    let city: String?
    let locality: String?
}

/// Historical footprints may already have a localized reverse-geocoded address
/// from the recording-time provider even when today's online services are
/// unavailable. This is a migration fallback for overseas records only; it
/// persists country/city as proper fields rather than ranking by address text.
enum DFKGeographicHierarchy {
    struct Value {
        let countryCode: String
        let countryName: String
        let cityName: String
    }

    /// Non-CN regions with their Chinese names, longest name first. Built
    /// once (thread-safe lazy static) instead of on every lookup.
    private static let foreignCountriesByNameLength: [(String, String)] = {
        let locale = Locale(identifier: "zh_Hans_CN")
        return Locale.Region.isoRegions.compactMap { region -> (String, String)? in
            let code = region.identifier
            guard code != "CN", let name = locale.localizedString(forRegionCode: code), !name.isEmpty else { return nil }
            return (code, name)
        }.sorted { $0.1.count > $1.1.count }
    }()

    static func fromPersistedForeignAddress(_ address: String?) -> Value? {
        let text = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return nil }
        let countries = foreignCountriesByNameLength
        guard let (countryCode, countryName) = countries.first(where: { text.hasPrefix($0.1) }) else {
            return nil
        }
        let remainder = text.dropFirst(countryName.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let city = remainder.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" || $0 == "、" }).first.map(String.init) ?? ""
        guard !city.isEmpty else { return nil }
        return Value(countryCode: countryCode, countryName: countryName, cityName: city)
    }
}

private struct NominatimSearchResponse: Decodable {
    let lat: String
    let lon: String
    let name: String?
    let displayName: String
    let address: [String: String]
    let importance: Double?

    enum CodingKeys: String, CodingKey {
        case lat, lon, name, address, importance
        case displayName = "display_name"
    }
}
