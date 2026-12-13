import SwiftUI
import UIKit
import MapKit
import CoreLocation

// MARK: - IME-safe text editing

/// A UIKit-backed single-line field that never writes SwiftUI state back into
/// the native control while an input method has marked text. This preserves
/// Chinese Pinyin composition even when the surrounding SwiftUI form refreshes.
struct DFKIMETextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var textStyle: UIFont.TextStyle = .body

    func makeUIView(context: Context) -> UITextField {
        let textField = UITextField()
        textField.placeholder = placeholder
        textField.font = .preferredFont(forTextStyle: textStyle)
        textField.adjustsFontForContentSizeCategory = true
        textField.delegate = context.coordinator
        textField.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        return textField
    }

    func updateUIView(_ textField: UITextField, context: Context) {
        textField.placeholder = placeholder
        textField.font = .preferredFont(forTextStyle: textStyle)
        guard textField.markedTextRange == nil, textField.text != text else { return }
        textField.text = text
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        @Binding private var text: String

        init(text: Binding<String>) {
            _text = text
        }

        @objc func textChanged(_ textField: UITextField) {
            text = textField.text ?? ""
        }
    }
}

/// Multiline counterpart of `DFKIMETextField`. The placeholder remains in
/// SwiftUI, while the native text view exclusively owns in-progress marked text.
/// The one look for multiline text inputs: a filled, rounded box, so a field
/// reads as editable at a glance on cards, grouped backgrounds and materials.
enum DFKInputFieldStyle {
    static let fill = Color(uiColor: .tertiarySystemFill)
    static let cornerRadius: CGFloat = 12
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 10
}

struct DFKIMEMultilineTextField: View {
    let placeholder: String
    @Binding var text: String
    var minHeight: CGFloat = 36
    /// When set, the field grows with its text up to this height and then
    /// scrolls internally instead of growing further.
    var maxHeight: CGFloat? = nil
    /// Draws the standard input box. Only a container that already is the
    /// input's chrome (the AI chat composer) turns it off.
    var showsInputBox = true

    var body: some View {
        let field = ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .padding(.top, DFKIMETextView.verticalInset)
                    .allowsHitTesting(false)
            }
            DFKIMETextView(text: $text, minHeight: minHeight, maxHeight: maxHeight)
        }
        // Text starts at the top like any editor; extra height stays below it.
        .frame(minHeight: minHeight, alignment: .topLeading)

        if showsInputBox {
            field
                .padding(.horizontal, DFKInputFieldStyle.horizontalPadding)
                .padding(.vertical, DFKInputFieldStyle.verticalPadding - DFKIMETextView.verticalInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    DFKInputFieldStyle.fill,
                    in: RoundedRectangle(cornerRadius: DFKInputFieldStyle.cornerRadius, style: .continuous)
                )
        } else {
            field
        }
    }
}

private struct DFKIMETextView: UIViewRepresentable {
    static let verticalInset: CGFloat = 7

    @Binding var text: String
    /// The text view fills at least this height, so a tap anywhere in the
    /// field starts editing; its text still starts at the top.
    var minHeight: CGFloat = 0
    var maxHeight: CGFloat? = nil

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.font = .preferredFont(forTextStyle: .body)
        textView.isScrollEnabled = false
        // Text lines up with the placeholder; the box provides side padding.
        textView.textContainerInset = UIEdgeInsets(top: Self.verticalInset, left: 0, bottom: Self.verticalInset, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        // Wrap to the width SwiftUI offers instead of asking for one long line.
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        guard textView.markedTextRange == nil, textView.text != text else { return }
        textView.text = text
    }

    /// With scrolling off, a text view's intrinsic size is its text on a single
    /// line, which SwiftUI would lay out unwrapped and centered past the edges.
    /// Measure the height for the offered width so the text wraps.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView textView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let height = max(fitting.height, minHeight)
        guard let maxHeight else {
            return CGSize(width: width, height: height)
        }
        let shouldScroll = fitting.height > maxHeight
        if textView.isScrollEnabled != shouldScroll {
            DispatchQueue.main.async { textView.isScrollEnabled = shouldScroll }
        }
        return CGSize(width: width, height: min(height, maxHeight))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        @Binding private var text: String
        private weak var editingTextView: UITextView?

        init(text: Binding<String>) {
            _text = text
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(keyboardDidShow),
                name: UIResponder.keyboardDidShowNotification,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            editingTextView = textView
            // The keyboard may already be up when moving between fields.
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let textView else { return }
                self?.revealInEnclosingScrollView(textView, wholeField: true)
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if editingTextView === textView { editingTextView = nil }
        }

        func textViewDidChange(_ textView: UITextView) {
            text = textView.text
            textView.invalidateIntrinsicContentSize()
            // Keep the caret above the keyboard as the field grows.
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let textView else { return }
                self?.revealInEnclosingScrollView(textView, wholeField: false)
            }
        }

        /// SwiftUI's scroll view shrinks for the keyboard but doesn't scroll a
        /// UIKit text view into the remaining space, so reveal it once the
        /// keyboard has settled.
        @objc private func keyboardDidShow() {
            guard let textView = editingTextView, textView.isFirstResponder else { return }
            revealInEnclosingScrollView(textView, wholeField: true)
        }

        private func revealInEnclosingScrollView(_ textView: UITextView, wholeField: Bool) {
            var ancestor = textView.superview
            while let view = ancestor, !(view is UIScrollView) {
                ancestor = view.superview
            }
            guard let scrollView = ancestor as? UIScrollView else { return }

            let margin = DFKInputFieldStyle.verticalPadding + 8
            let caretRect = textView.selectedTextRange.map { textView.caretRect(for: $0.end) }
                ?? CGRect(x: 0, y: textView.bounds.maxY - 1, width: 1, height: 1)
            let caret = textView.convert(caretRect, to: scrollView)
            let field = textView.convert(textView.bounds, to: scrollView)
            let visibleHeight = scrollView.bounds.height
                - scrollView.adjustedContentInset.top
                - scrollView.adjustedContentInset.bottom
            // Show the whole field when it fits; otherwise just the caret line.
            let target = wholeField && field.height + margin * 2 <= visibleHeight ? field : caret
            scrollView.scrollRectToVisible(target.insetBy(dx: 0, dy: -margin), animated: true)
        }
    }
}

/// Keeps in-progress input-method composition out of a parent form's state updates.
///
/// SwiftUI may recreate a text field when a large form observes its own `@State` text
/// on every keystroke. That interrupts marked text (for example, Chinese Pinyin) and
/// commits the first character prematurely. Keep the editing state in this small
/// observable object and copy it back only when the enclosing form saves or loses focus.
final class IMETextState: ObservableObject {
    @Published var text: String

    init(_ text: String = "") {
        self.text = text
    }
}

struct IMESafeMultilineTextField: View {
    let prompt: LocalizedStringKey
    @ObservedObject var textState: IMETextState
    @FocusState.Binding var isFocused: Bool
    var alignment: TextAlignment = .leading

    var body: some View {
        TextField(prompt, text: $textState.text, axis: .vertical)
            .multilineTextAlignment(alignment)
            .focused($isFocused)
    }
}

extension View {
    func dfkMultilineInputStyle() -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, DFKInputFieldStyle.horizontalPadding)
            .padding(.vertical, DFKInputFieldStyle.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DFKInputFieldStyle.fill,
                in: RoundedRectangle(cornerRadius: DFKInputFieldStyle.cornerRadius, style: .continuous)
            )
    }
}

// MARK: - Stable activity selection

/// A value snapshot keeps an open picker independent from SwiftData, location,
/// map, and photo updates occurring behind it. Rebuilding a native `Menu`
/// during those updates resets its scroll position to the top.
struct StableActivityPickerItem: Identifiable, Equatable {
    let id: UUID
    let name: String
    let icon: String
}

/// Present the snapshot itself so a popover cannot capture pre-tap empty arrays.
struct ActivityPickerPresentation: Identifiable {
    let selectedValue: String?
    let id = UUID()
    let suggestedItems: [StableActivityPickerItem]
    let allItems: [StableActivityPickerItem]
}

func activityOptionSelected(_ value: String?, id: UUID? = nil, name: String? = nil) -> Bool {
    guard let id else { return value?.isEmpty ?? true }
    return value == id.uuidString || (name != nil && value == name)
}

struct SelectionPopover<Content: View, Trigger: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Trigger
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: { label() }
            .popover(isPresented: $presented) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        content()
                    }
                    .padding(.vertical, 8)
                }
                .frame(width: 300)
                .frame(idealHeight: 480, maxHeight: 480)
                .presentationCompactAdaptation(.popover)
            }
    }
}

private struct SelectionRow<Content: View>: View {
    let selected: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 8) {
            content()
            if selected {
                Spacer(minLength: 0)
                Image(systemName: "checkmark").accessibilityHidden(true)
            }
        }
        .font(.body)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.horizontal, 28)
    }
}

struct SelectedMenuOption<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            SelectionRow(selected: selected) { label() }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StableActivityPickerPopover: View {
    let selectedValue: String?

    private let horizontalContentPadding: CGFloat = 28

    let suggestedItems: [StableActivityPickerItem]
    let allItems: [StableActivityPickerItem]
    let onSelect: (UUID?) -> Void
    var onAdd: (() -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                pickerButton(title: "无", icon: "circle.slash", selected: activityOptionSelected(selectedValue)) {
                    onSelect(nil)
                }

                if !suggestedItems.isEmpty {
                    sectionDivider
                    sectionTitle("推荐活动")
                    // Keep repeated activity IDs in separate section view trees.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(suggestedItems) { item in
                            activityButton(item)
                        }
                    }
                }

                if allItems.isEmpty {
                    sectionDivider
                    emptyState
                } else {
                    sectionDivider
                    sectionTitle("所有活动")
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(allItems) { item in
                            activityButton(item)
                        }
                    }
                }

                if let onAdd {
                    sectionDivider
                    pickerButton(title: "添加活动类型", icon: "plus") {
                        onAdd()
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .frame(width: 300)
        .frame(
            idealHeight: min(480, pickerHeight),
            maxHeight: min(480, pickerHeight)
        )
        .presentationCompactAdaptation(.popover)
    }

    private var pickerHeight: CGFloat {
        let rowCount = 1 + suggestedItems.count + allItems.count + (onAdd == nil ? 0 : 1)
        let sectionCount = (suggestedItems.isEmpty ? 1 : 2) + (onAdd == nil ? 0 : 1)
        return CGFloat(rowCount * 48 + sectionCount * 34 + 16)
    }

    private var sectionDivider: some View {
        Divider().padding(.vertical, 4)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, horizontalContentPadding)
            .padding(.vertical, 6)
    }

    private var emptyState: some View {
        Label("暂无活动类型", systemImage: "exclamationmark.circle")
            .font(.body)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .padding(.horizontal, horizontalContentPadding)
    }

    private func activityButton(_ item: StableActivityPickerItem) -> some View {
        pickerButton(title: item.name, icon: item.icon,
                     selected: activityOptionSelected(selectedValue, id: item.id, name: item.name)) {
            onSelect(item.id)
        }
    }

    private func pickerButton(title: String, icon: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        SelectedMenuOption(selected: selected, action: action) {
            Image(systemName: icon).frame(width: 28)
            Text(title)
        }
    }
}

// MARK: - Location Selection Components (Shared)

struct SuggestionsMenu<Label: View>: View {
    let selectedName: String?
    let locationManager: LocationManager
    let coordinate: CLLocationCoordinate2D?
    let forOngoing: Bool
    var footprint: Footprint? = nil
    var isDraft: Bool = false
    var onSearchRequested: () -> Void
    var onCustomSelection: ((String) -> Void)? = nil
    var onSelectionApplied: (() -> Void)? = nil
    @ViewBuilder var label: () -> Label
    
    @State private var presentation: LocationSuggestionsPresentation?

    var body: some View {
        Button {
            // Capture the target and callbacks once per tap, just like the
            // activity picker. Live timeline updates must not replace them.
            presentation = makePresentation()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .popover(item: $presentation) { snapshot in
            LocationSuggestionsPopover(
                locationManager: locationManager,
                presentation: snapshot
            )
        }
    }

    private func makePresentation() -> LocationSuggestionsPresentation {
        LocationSuggestionsPresentation(
            selectedName: selectedName,
            selectedPlaceID: forOngoing ? locationManager.matchedPlace?.placeID : footprint?.placeID,
            coordinate: coordinate,
            onSearchRequested: onSearchRequested,
            onSelect: { suggestion in
                if let customSelected = onCustomSelection {
                    customSelected(suggestion.name)
                } else {
                    locationManager.selectSuggestion(
                        suggestion,
                        forOngoing: forOngoing,
                        footprint: footprint,
                        isDraft: isDraft
                    )
                }
                onSelectionApplied?()
            }
        )
    }

}

/// Own loading and scrolling inside the presented view, never in native Menu
/// content whose lifecycle restarts when the underlying timeline refreshes.
private struct LocationSuggestionsPopover: View {
    @Environment(\.dismiss) private var dismiss
    let locationManager: LocationManager
    let presentation: LocationSuggestionsPresentation

    @State private var selectedID: UUID?
    @State private var suggestions: [LocationSuggestion] = []
    @State private var hasLoaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                selectionButton("搜索其他地点...", icon: "magnifyingglass") {
                    dismiss()
                    presentation.onSearchRequested()
                }
                Divider().padding(.vertical, 4)
                if !hasLoaded || suggestions.isEmpty {
                    selectionLabel(hasLoaded ? Text("未发现附近建议") : Text("正在寻找附近地点..."))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(suggestions) { suggestion in
                        selectionButton(suggestion.name, selected: suggestion.id == selectedID) {
                            dismiss()
                            presentation.onSelect(suggestion)
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .frame(width: 300, height: 480)
        .presentationCompactAdaptation(.popover)
        .task(id: presentation.id) {
            guard !hasLoaded else { return }
            guard let coordinate = presentation.coordinate else {
                hasLoaded = true
                return
            }
            let results = await locationManager.fetchNearbySuggestions(at: coordinate)
            guard !Task.isCancelled else { return }
            let placeID = presentation.selectedPlaceID
            let name = presentation.selectedName
            let match = await Task.detached { () -> UUID? in
                if let placeID, let exact = results.first(where: { $0.placeID == placeID && $0.name == name }) {
                    return exact.id
                }
                return results.first { $0.name == name && ($0.placeID == nil || placeID == nil) }?.id
            }.value
            guard !Task.isCancelled else { return }
            selectedID = match
            suggestions = results
            hasLoaded = true
        }
    }

    private func selectionLabel(_ label: Text, icon: String? = nil, selected: Bool = false) -> some View {
        SelectionRow(selected: selected) {
            if let icon { Image(systemName: icon).accessibilityHidden(true) }
            label
        }
            .padding(.vertical, 6)
    }

    private func selectionButton(_ title: String, icon: String? = nil, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            selectionLabel(Text(title), icon: icon, selected: selected)
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LocationSuggestionsPresentation: Identifiable {
    let id = UUID()
    let selectedName: String?
    let selectedPlaceID: UUID?
    let coordinate: CLLocationCoordinate2D?
    let onSearchRequested: () -> Void
    let onSelect: (LocationSuggestion) -> Void
}

struct LocationSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let locationManager: LocationManager
    let coordinate: CLLocationCoordinate2D?
    let forOngoing: Bool
    var footprint: Footprint? = nil
    var isDraft: Bool = false
    var onCustomSelection: ((String) -> Void)? = nil
    var onSelectionApplied: (() -> Void)? = nil

    @State private var searchText = ""
    @State private var searchResults: [LocationSuggestion] = []
    @State private var isSearching = false
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("搜索地点/地址", text: $searchText)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .focused($isFocused)
                        .task(id: searchText) {
                            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !query.isEmpty else {
                                searchResults = []
                                isSearching = false
                                return
                            }

                            try? await Task.sleep(nanoseconds: 500_000_000)
                            if Task.isCancelled { return }
                            performFullSearch(query: query)
                        }
                        .onSubmit {
                            performFullSearch(query: searchText)
                        }
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                        .opacity(searchText.isEmpty ? 0 : 1)
                        .allowsHitTesting(!searchText.isEmpty)
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(10)
                .padding()

                List {
                    if !searchResults.isEmpty {
                        ForEach(searchResults) { suggestion in
                            Button {
                                if let customSelected = onCustomSelection {
                                    customSelected(suggestion.name)
                                    onSelectionApplied?()
                                    dismiss()
                                } else {
                                    locationManager.selectSuggestion(suggestion, forOngoing: forOngoing, footprint: footprint, isDraft: isDraft)
                                    onSelectionApplied?()
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(suggestion.name).font(.body).foregroundColor(.primary)
                                        Text(suggestion.address).font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text(distanceLabel(for: suggestion)).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("搜索其他地点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark").dfkToolbarDismissIcon() } }
            }
            .overlay {
                if isSearching {
                    ProgressView().padding().background(.regularMaterial).cornerRadius(10)
                }
            }
            .background {
                LocationSearchAppearanceObserver {
                    isFocused = true
                }
                .frame(width: 0, height: 0)
            }
        }
    }

    private func performFullSearch(query: String) {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else {
            searchResults = []
            return
        }
        isSearching = true
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = normalizedQuery
        if let center = coordinate {
            request.region = MKCoordinateRegion(center: center, latitudinalMeters: 5000, longitudinalMeters: 5000)
        }
        let search = MKLocalSearch(request: request)
        search.start { response, error in
            isSearching = false
            guard let response = response, error == nil else { return }
            let mappedResults = response.mapItems.map { item in
                let addr = [item.placemark.thoroughfare, item.placemark.subThoroughfare, item.placemark.locality, item.placemark.administrativeArea].compactMap { $0 }.joined(separator: " ")
                return LocationSuggestion(
                    name: item.name ?? "位置", 
                    address: addr, 
                    coordinate: item.placemark.coordinate,
                    category: item.pointOfInterestCategory?.rawValue
                )
            }
            // Apple Maps does not guarantee text-search ordering by distance.
            // A footprint's coordinate is the editing anchor, so nearby
            // matches must be shown first.
            if let center = coordinate {
                let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
                self.searchResults = mappedResults.sorted {
                    let firstDistance = origin.distance(from: CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude))
                    let secondDistance = origin.distance(from: CLLocation(latitude: $1.coordinate.latitude, longitude: $1.coordinate.longitude))
                    if abs(firstDistance - secondDistance) > 1 { return firstDistance < secondDistance }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            } else {
                self.searchResults = mappedResults
            }
        }
    }

    private func distanceLabel(for suggestion: LocationSuggestion) -> String {
        guard let center = coordinate else { return "" }
        let l1 = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let l2 = CLLocation(latitude: suggestion.coordinate.latitude, longitude: suggestion.coordinate.longitude)
        let dist = l1.distance(from: l2)
        if dist < 1000 { return String(format: "%.0f米", dist) }
        else { return String(format: "%.1f公里", dist / 1000.0) }
    }
}

/// SwiftUI onAppear runs before the sheet finishes presenting. Request focus
/// after UIKit completes appearance, rather than racing the popover/sheet
/// transition with a fixed delay. Updates never request focus again, so typing
/// and input-method composition keep their existing responder and view identity.
private struct LocationSearchAppearanceObserver: UIViewControllerRepresentable {
    let onAppear: () -> Void

    func makeUIViewController(context: Context) -> AppearanceController {
        let controller = AppearanceController()
        controller.onAppear = onAppear
        return controller
    }

    func updateUIViewController(_ controller: AppearanceController, context: Context) {
        controller.onAppear = onAppear
    }

    final class AppearanceController: UIViewController {
        var onAppear: () -> Void = {}
        private var didRequestFocus = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !didRequestFocus else { return }
            didRequestFocus = true
            onAppear()
        }
    }
}
