import SwiftUI
import MapKit

func normalizedPlaceSearchKey(_ value: String) -> String {
    let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    let latin = folded.applyingTransform(.toLatin, reverse: false) ?? folded
    return String(latin.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
}

struct PlaceSearchResult: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let address: String
    let coordinate: CLLocationCoordinate2D

    init(name: String, address: String, coordinate: CLLocationCoordinate2D) {
        self.id = "\(name)|\(coordinate.latitude)|\(coordinate.longitude)"
        self.name = name
        self.address = address
        self.coordinate = coordinate
    }

    static func == (lhs: PlaceSearchResult, rhs: PlaceSearchResult) -> Bool { lhs.id == rhs.id }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct PlaceSearchScope: Sendable, Equatable {
    let cityName: String
    let countryCode: String
    let countryName: String
    let latitude: Double?
    let longitude: Double?

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

@MainActor
class PlacePickerViewModel: NSObject, ObservableObject {
    @Published var searchResults: [PlaceSearchResult] = []
    @Published private(set) var isSearching = false
    @Published private(set) var isShowingPopularPlaces = false
    @Published private(set) var searchError: String?
    private var searchTask: Task<Void, Never>?
    private var completionResolutionTask: Task<Void, Never>?
    private let searchCompleter = MKLocalSearchCompleter()
    private var activeQuery = ""
    private var finalizedQuery = ""
    private var activeScope: PlaceSearchScope?

    override init() {
        super.init()
        searchCompleter.delegate = self
    }

    func search(query: String, userCoord: CLLocationCoordinate2D?, scope: PlaceSearchScope? = nil, suggestPopularPlaces: Bool = false) {
        let preservesPopularResults = isShowingPopularPlaces && activeScope == scope
            && suggestPopularPlaces && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        searchError = nil
        activeScope = scope
        searchTask?.cancel()
        completionResolutionTask?.cancel()
        searchCompleter.cancel()

        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isShowingPopularPlaces = suggestPopularPlaces && keyword.isEmpty && scope != nil
        let normalizedQuery = keyword
        guard !normalizedQuery.isEmpty || isShowingPopularPlaces else {
            searchResults = []
            isSearching = false
            activeQuery = ""
            finalizedQuery = ""
            return
        }

        activeQuery = normalizedQuery
        finalizedQuery = ""
        if !preservesPopularResults { searchResults = [] }
        isSearching = true
        if scope == nil { searchCompleter.queryFragment = normalizedQuery }

        searchTask = Task { [weak self] in
            guard let self else { return }
            if !isShowingPopularPlaces {
                try? await Task.sleep(nanoseconds: 550_000_000)
            }
            guard !Task.isCancelled, activeQuery == normalizedQuery else { return }

            let resolvedResults: [PlaceSearchResult]
            if isShowingPopularPlaces, let scope {
                do {
                    resolvedResults = try await popularPlaces(in: scope)
                } catch {
                    guard !Task.isCancelled else { return }
                    searchError = error.localizedDescription
                    isSearching = false
                    return
                }
            } else {
                resolvedResults = await candidates(for: normalizedQuery, near: userCoord, scope: scope)
            }
            guard !Task.isCancelled, activeQuery == normalizedQuery else { return }
            searchResults = scope == nil
                ? preservingArrivalOrder(existing: searchResults, appending: resolvedResults)
                : resolvedResults
            finalizedQuery = normalizedQuery
            isSearching = false
        }
    }

    private func popularPlaces(in scope: PlaceSearchScope) async throws -> [PlaceSearchResult] {
        try await OpenStreetMapGeocoder.shared.popularPlaces(in: scope)
    }

    /// Full search pipeline for one query, without debounce or completer
    /// results. Used by the interactive search and by callers that resolve a
    /// place name programmatically.
    func candidates(for query: String, near coordinate: CLLocationCoordinate2D?, scope: PlaceSearchScope? = nil) async -> [PlaceSearchResult] {
        if let scope {
            let radius = AppConfig.shared.tripPlaceSearchRadiusKm * 1000
            let task = Task.detached {
                await Self.scopedCandidates(query: query, scope: scope, radius: radius)
            }
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        }
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return [] }

        let nearbyResults = await searchMapItems(query: normalizedQuery, near: coordinate)
        guard !Task.isCancelled else { return [] }
        // City names and distant destinations must not be constrained to
        // the user's current map viewport.
        let globalResults = nearbyResults.isEmpty
            ? await searchMapItems(query: normalizedQuery, near: nil)
            : nearbyResults
        guard !Task.isCancelled else { return [] }

        // Apple Maps can return unrelated local fuzzy matches for overseas
        // names (for example, “东.Dong” for “东京”). Prefer an exact result
        // from the OpenStreetMap fallback when one is available.
        let fallbackResults = await OpenStreetMapGeocoder.shared.search(query: normalizedQuery)
        guard !Task.isCancelled else { return [] }
        let convertedFallback = fallbackResults.map {
            PlaceSearchResult(name: $0.name, address: $0.address, coordinate: $0.coordinate)
        }
        return prioritizeExactMatches(convertedFallback, over: globalResults, query: normalizedQuery)
    }

    // The selected city is a ranking preference, never a text-search boundary.
    nonisolated private static func scopedCandidates(query: String, scope: PlaceSearchScope, radius: Double) async -> [PlaceSearchResult] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = keyword
        if let center = scope.coordinate {
            request.region = MKCoordinateRegion(center: center, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        }
        let response = try? await MKLocalSearch(request: request).start()
        guard !Task.isCancelled else { return [] }
        let apple = (response?.mapItems ?? []).map {
            PlaceSearchResult(name: $0.name ?? "位置", address: $0.placemark.title ?? "", coordinate: $0.placemark.coordinate)
        }
        let fallback = await OpenStreetMapGeocoder.shared.search(
            query: keyword, near: scope.coordinate, radius: radius, bounded: false
        ).map { PlaceSearchResult(name: $0.name, address: $0.address, coordinate: $0.coordinate) }
        guard !Task.isCancelled else { return [] }
        let global = await OpenStreetMapGeocoder.shared.search(query: keyword).map {
            PlaceSearchResult(name: $0.name, address: $0.address, coordinate: $0.coordinate)
        }
        guard !Task.isCancelled else { return [] }
        var seen = Set<String>()
        let origin = scope.coordinate.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        var nearby: [PlaceSearchResult] = []
        var elsewhere: [PlaceSearchResult] = []
        for result in apple + fallback + global where seen.insert(result.id).inserted {
            if let origin, origin.distance(from: CLLocation(latitude: result.coordinate.latitude, longitude: result.coordinate.longitude)) <= radius {
                nearby.append(result)
            } else {
                elsewhere.append(result)
            }
        }
        return nearby + elsewhere
    }

    private func searchMapItems(query: String, near coordinate: CLLocationCoordinate2D?) async -> [PlaceSearchResult] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let coordinate {
            request.region = MKCoordinateRegion(
                center: coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.5)
            )
        }
        let response = try? await MKLocalSearch(request: request).start()
        return (response?.mapItems ?? []).map {
            PlaceSearchResult(name: $0.name ?? "位置", address: $0.placemark.title ?? "", coordinate: $0.placemark.coordinate)
        }
    }

    private func resolveCompletions(_ completions: [MKLocalSearchCompletion], for query: String) async -> [PlaceSearchResult] {
        var items: [PlaceSearchResult] = []
        var seenCoordinates = Set<String>()

        for completion in completions.prefix(8) {
            guard !Task.isCancelled else { return [] }
            let response = try? await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
            for item in response?.mapItems ?? [] {
                let coordinate = item.placemark.coordinate
                let key = "\(item.name ?? "")|\(coordinate.latitude)|\(coordinate.longitude)"
                if seenCoordinates.insert(key).inserted {
                    items.append(PlaceSearchResult(name: item.name ?? "位置", address: item.placemark.title ?? "", coordinate: coordinate))
                }
            }
        }
        return items
    }

    private func prioritizeExactMatches(_ fallback: [PlaceSearchResult], over apple: [PlaceSearchResult], query: String) -> [PlaceSearchResult] {
        let normalizedQuery = normalizedPlaceSearchKey(query)
        let exactFallback = fallback.filter {
            normalizedPlaceSearchKey($0.name).contains(normalizedQuery)
        }
        let combined = exactFallback.isEmpty ? apple + fallback : exactFallback + apple + fallback
        var seen = Set<String>()
        return combined.filter { seen.insert($0.id).inserted }
    }

    private func preservingArrivalOrder(
        existing: [PlaceSearchResult],
        appending additions: [PlaceSearchResult]
    ) -> [PlaceSearchResult] {
        var seen = Set(existing.map(\.id))
        return existing + additions.filter { seen.insert($0.id).inserted }
    }
}

extension PlacePickerViewModel: MKLocalSearchCompleterDelegate {
    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let completions = completer.results
        Task { @MainActor [weak self] in
            guard let self, activeScope == nil, !activeQuery.isEmpty else { return }
            let query = activeQuery
            let foldedQuery = normalizedPlaceSearchKey(query)
            let matchingCompletions = completions.filter {
                normalizedPlaceSearchKey("\($0.title) \($0.subtitle)").contains(foldedQuery)
            }
            guard !matchingCompletions.isEmpty else { return }
            completionResolutionTask?.cancel()
            completionResolutionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let items = await resolveCompletions(matchingCompletions, for: query)
                guard !Task.isCancelled, activeQuery == query, finalizedQuery != query, !items.isEmpty else { return }
                searchResults = items
            }
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) { }
}
