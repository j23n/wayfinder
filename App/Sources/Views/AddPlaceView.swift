import SwiftUI
import WayfinderKit

/// Moving the map under a pin, to where the new place is. RootView draws the pin.
struct AddPinView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hasMap = model.pickedPlace != nil, isFar = model.isTooFarToAdd
        VStack(alignment: .leading, spacing: 4) {
            PanelHeader(title: "Add a missing place", subtitle: !hasMap ? "There’s no offline map here" : isFar ? "Zoom in to put the pin on it" : "Move the map to put the pin on it") { model.back() }
            Button("Next") { model.pinPlaced() }.buttonStyle(BoxButton.main).disabled(!hasMap || isFar)
        }
        .padding(.horizontal, 20)
    }
}

/// What the new place is: one of the types of OpenStreetMap's editor.
struct AddTypeView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        let isAsking = !Words.split(query).isEmpty, found = PlaceType.search(query)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                PanelHeader(title: "What is it?") { model.back() }
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
                    TextField("Search, such as bakery or barber", text: $query).submitLabel(.search).autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark").foregroundStyle(Theme.muted).frame(width: 40, height: 44).contentShape(.rect) }.accessibilityLabel("Clear search")
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .frame(minHeight: 46)
                .background(Theme.soft, in: .rect(cornerRadius: 12))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !isAsking { SectionTitle("Often added") }
                    ForEach(found) { type in
                        Line()
                        Button { model.choose(type) } label: {
                            HStack(spacing: 14) {
                                KindIcon(kind: type.kind)
                                Text(type.label).fontWeight(.medium)
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: 54)
                            .contentShape(.rect)
                        }
                    }
                    if found.isEmpty { Text("Nothing found. Try another word for it.").foregroundStyle(Theme.muted).padding(.vertical, 16) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .buttonStyle(.plain)
    }
}

/// What the person knows about the new place.
struct AddPlaceView: View {
    @Environment(AppModel.self) private var model
    @State private var twins: [Place] = []
    @State private var isSending = false
    @State private var problem = ""

    var body: some View {
        if let draft = model.draft, let type = draft.type {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PanelHeader(title: "New " + (type.label.dropFirst().first?.isUppercase == true ? type.label : type.label.lowercasedFirst)) { model.back() }
                    VStack(spacing: 0) {
                        row(type.label, button: "Change") { KindIcon(kind: type.kind) } action: { model.changeType() }
                        row(model.draftPoint?.address.nonEmpty ?? "Where the pin is", button: "Move") { Image(systemName: "mappin.and.ellipse").font(.title3).foregroundStyle(Theme.accent).frame(width: 30) } action: { model.placePin() }
                        Line()
                    }
                    .padding(.top, -8)
                    if !twins.isEmpty { onTheMap(from: draft.at) }
                    PlaceFields(asks: type.asks, at: draft.at, values: .init(get: { model.draft?.values ?? [:] }, set: { model.draft?.values = $0 }))
                    note
                    if !problem.isEmpty { Text(problem).font(.subheadline).foregroundStyle(Theme.red) }
                    if model.community.mapper != nil {
                        Button("Add place", action: send).buttonStyle(BoxButton.main).disabled(isSending || !isReady(draft, type))
                    } else {
                        Button("Sign in to OpenStreetMap") { Task { if let problem = await model.community.signInToMap() { model.say(problem) } } }.buttonStyle(BoxButton.main)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
            .disabled(isSending)
            .task(id: [type.id, draft.values["name"] ?? "", "\(draft.at)"]) { twins = await model.twins(of: draft) }
        }
    }

    private func row(_ text: String, button: String, @ViewBuilder icon: () -> some View, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Line()
            Button(action: action) {
                HStack(spacing: 14) {
                    icon().accessibilityHidden(true)
                    Text(text).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(button).font(.subheadline.weight(.medium)).foregroundStyle(Theme.transit)
                }
                .frame(minHeight: 54)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func onTheMap(from c: Coordinate) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Is it already on the map?").font(.subheadline.bold()).padding(.bottom, 6)
            ForEach(twins) { place in
                Line()
                Button { model.open(place) } label: {
                    HStack(spacing: 12) {
                        KindIcon(kind: place.kind)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.title(of: place)).fontWeight(.medium).lineLimit(1)
                            Text([place.kindLabel, model.settings.units.distance(c.distance(to: place.coordinate)) + " away"].joined(separator: ", ")).font(.footnote).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.muted).accessibilityHidden(true)
                    }
                    .frame(minHeight: 54)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(Theme.soft, in: .rect(cornerRadius: 12))
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let mapper = model.community.mapper {
                HStack(spacing: 4) {
                    Text("Adding to OpenStreetMap as")
                    Button(mapper) { model.showsSettings = true }.buttonStyle(.plain).underline().foregroundStyle(Theme.transit)
                }
            }
            Text("Anyone can see and use what you add. Only add what you know yourself, and don’t copy it from other maps.")
        }
        .font(.subheadline)
        .foregroundStyle(Theme.muted)
    }

    private func isReady(_ draft: AppModel.Draft, _ type: PlaceType) -> Bool {
        let hasName = draft.values["name"]?.contains { !$0.isWhitespace } == true
        return (hasName || !type.needsName) && (!type.asks.contains("opening_hours") || PlaceFields.canRead(draft.values["opening_hours"] ?? "", at: draft.at))
    }

    private func send() {
        isSending = true
        Task {
            problem = await model.sendDraft() ?? ""
            isSending = false
        }
    }
}

/// What the app asks about a place, when someone adds it or fixes it. The keys are OpenStreetMap's.
struct PlaceFields: View {
    @Environment(AppModel.self) private var model
    let asks: [String]
    let at: Coordinate
    /// What the map says now.
    var original: (String) -> String = { _ in "" }
    @Binding var values: [String: String]
    @State private var explainsHours = false

    /// Whether these are opening hours that the app can read, only words between quotes, or nothing.
    static func canRead(_ hours: String, at c: Coordinate) -> Bool { hours.allSatisfy(\.isWhitespace) || OpeningHours.isNote(hours) || OpeningHours(hours, at: c) != nil }

    var body: some View {
        if asks.contains("name") { field("Name", "name") }
        if asks.contains("opening_hours") { hours }
        if asks.contains("phone") { field("Phone", "phone").keyboardType(.phonePad) }
        if asks.contains("website") { field("Website", "website").keyboardType(.URL).textInputAutocapitalization(.never) }
        VStack(spacing: 0) {
            if asks.contains("outdoor_seating") { picker("Seats outside", "outdoor_seating", [("yes", "Yes"), ("no", "No")]) }
            if asks.contains("internet_access") { picker("Wi-Fi", "internet_access", [("wlan", "Yes"), ("no", "No")]) }
            if asks.contains("wheelchair") { picker("Wheelchair access", "wheelchair", [("yes", "Yes"), ("limited", "Limited"), ("no", "No")]) }
        }
    }

    private func binding(_ key: String) -> Binding<String> { .init(get: { values[key] ?? original(key) }, set: { values[key] = key == "opening_hours" ? OpeningHours.plain($0) : $0 }) }

    private func field(_ label: String, _ key: String, hint: String = "") -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.footnote).foregroundStyle(Theme.muted).accessibilityHidden(true)
            input(label, key, hint: hint)
        }
    }

    private func input(_ label: String, _ key: String, hint: String = "") -> some View {
        TextField(hint, text: binding(key)).autocorrectionDisabled().padding(.horizontal, 14).frame(minHeight: 46).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: "C9C6BE")) }.accessibilityLabel(label)
    }

    private func picker(_ label: String, _ key: String, _ all: [(String, String)]) -> some View {
        // A value this list doesn't know, such as "terrace", stays what it is
        let now = original(key), known = [("", "Not known")] + all, shown = known.contains { $0.0 == now } ? known : known + [(now, now.replacingOccurrences(of: "_", with: " "))]
        return HStack {
            Text(label)
            Spacer()
            Picker(label, selection: binding(key)) { ForEach(shown, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden()
                // Its text ends where the form does
                .padding(.trailing, -12)
        }
        .frame(minHeight: 46)
    }

    // MARK: Opening hours

    private var hours: some View {
        let text = binding("opening_hours").wrappedValue
        return VStack(alignment: .leading, spacing: 5) {
            Button { withAnimation(.snappy) { explainsHours.toggle() } } label: {
                HStack(spacing: 5) {
                    Text("Opening hours").foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    Label(explainsHours ? "Hide help" : "How to write them", systemImage: "info.circle").fontWeight(.medium).foregroundStyle(Theme.transit)
                }
                .font(.footnote)
                .frame(minHeight: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.vertical, -6)
            .accessibilityLabel(explainsHours ? "Hide help for opening hours" : "How to write opening hours")
            if explainsHours { help.padding(.top, 6) }
            input("Opening hours", "opening_hours", hint: "Tu-Sa 09:00-19:00; Su 10:00-13:00")
            if let hours = OpeningHours(text, at: at) {
                ForEach(hours.week(of: Date(), in: model.zone), id: \.day) { day, hours in HStack { Text(day); Spacer(); Text(hours) } }.font(.footnote).foregroundStyle(Theme.muted)
            } else if text != original("opening_hours"), !Self.canRead(text, at: at) {
                Text(explainsHours ? "This can’t be read yet. Write it like one of the examples." : "This can’t be read yet. “How to write them” has examples.").font(.footnote).foregroundStyle(Theme.red)
            }
        }
    }

    private var help: some View {
        // What is there already may be right but for one day, so an example never takes its place
        let now = binding("opening_hours").wrappedValue, canUse = now.isEmpty || OpeningHours.examples.contains { $0.text == now }
        return VStack(alignment: .leading, spacing: 0) {
            Text("First the days, in English: Mo, Tu, We, Th, Fr, Sa, Su. Then the times, from 00:00 to 24:00. A semicolon starts other days. Days that you leave out are closed.").padding(.bottom, 10)
            Text(canUse ? "Tap an example to start with it" : "Examples").fontWeight(.semibold).padding(.bottom, 6)
            ForEach(OpeningHours.examples, id: \.text) { example in
                Line()
                let row = VStack(alignment: .leading, spacing: 1) {
                    Text(example.text).fontWeight(.medium).foregroundStyle(Theme.ink)
                    Text(example.meaning).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .contentShape(.rect)
                if canUse {
                    // The field is right there then, with the week below it
                    Button { values["opening_hours"] = example.text; withAnimation(.snappy) { explainsHours = false } } label: { row }.buttonStyle(.plain)
                } else { row.accessibilityElement(children: .combine) }
            }
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(Theme.soft, in: .rect(cornerRadius: 12))
        .padding(.bottom, 4)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
