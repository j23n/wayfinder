import SwiftUI
import WayfinderKit

/// A list's pin, as on the map.
struct ListPin: View {
    let color: PinColor
    var isFaded = false

    var body: some View {
        Image(uiImage: MapImages.savedPin(color)).resizable().scaledToFit().frame(width: 22, height: 26).opacity(isFaded ? 0.4 : 1).accessibilityHidden(true)
    }
}

private func count(_ places: Int) -> String { places == 1 ? "1 place" : "\(places) places" }

/// The lists below the search field. Each can be hidden on the map.
struct SavedLists: View {
    @Environment(AppModel.self) private var model
    let leaving: () -> Void

    var body: some View {
        let saved = model.store.saved
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline) {
                SectionTitle("Saved")
                Spacer()
                Button("New list") { leaving(); model.edit(nil) }.font(.subheadline).foregroundStyle(Theme.transit)
            }
            ForEach(saved.lists) { list in
                let isShown = model.settings.shownLists.shows(list)
                Line()
                HStack(spacing: 0) {
                    Button { leaving(); model.open(list) } label: {
                        HStack(spacing: 14) {
                            ListPin(color: list.pin, isFaded: !isShown)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(list.name).font(.body.weight(.medium)).lineLimit(1)
                                Text(count(saved.places(in: list).count) + (isShown ? "" : ", hidden on the map")).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 56)
                        .contentShape(.rect)
                        .accessibilityElement(children: .combine)
                    }
                    Button { model.settings.shownLists.show(list, !isShown, of: saved.lists) } label: {
                        Image(systemName: isShown ? "eye" : "eye.slash").foregroundStyle(isShown ? Theme.ink : Theme.muted).frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .accessibilityLabel((isShown ? "Hide " : "Show ") + list.name + " on the map")
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// The places in a list.
struct ListView: View {
    @Environment(AppModel.self) private var model
    let id: String
    /// The chosen places, while the person chooses some.
    @State private var chosen: Set<String>?

    var body: some View {
        if let list = model.store.saved.lists.first(where: { $0.id == id }) { content(list) } else {
            // Another device deleted it
            PanelHeader(title: "This list was deleted") { model.back() }.padding(.horizontal, 20)
        }
    }

    private func content(_ list: SavedList) -> some View {
        let places = model.store.saved.places(in: list)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                PanelHeader(title: list.name, pin: list.pin) { model.back() }
                Button("Edit") { model.edit(list) }.buttonStyle(BoxButton(isWide: false)).fixedSize().padding(.top, 8).accessibilityLabel("Edit list")
            }
            .padding(.horizontal, 20)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(count(places.count) + (model.settings.shownLists.shows(list) ? "" : ", hidden on the map")).foregroundStyle(Theme.muted)
                        Spacer()
                        if !places.isEmpty { Button(chosen == nil ? "Select" : "Cancel") { chosen = chosen == nil ? [] : nil }.foregroundStyle(Theme.transit) }
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    ForEach(places) { place in
                        Line()
                        row(place, pin: list.pin)
                    }
                    if places.isEmpty {
                        Line()
                        Text("No places in this list yet. Tap Save on a place to add one.").font(.subheadline).foregroundStyle(Theme.muted).padding(.vertical, 14)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            if let chosen, !places.isEmpty { bar(chosen.filter { model.store.saved.places[$0] != nil }, in: list) }
        }
        .task(id: places.map(\.id)) { model.findWalks(to: places.map(\.place)) }
    }

    private func row(_ saved: SavedPlace, pin: PinColor) -> some View {
        let isChosen = chosen?.contains(saved.id) == true
        return HStack(spacing: 0) {
            Button {
                if chosen == nil { model.open(saved.place) } else if isChosen { chosen?.remove(saved.id) } else { chosen?.insert(saved.id) }
            } label: {
                HStack(spacing: 14) {
                    if chosen != nil { Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(isChosen ? Theme.ink : Theme.muted).accessibilityHidden(true) }
                    ListPin(color: pin)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(saved.title).font(.body.weight(.medium)).lineLimit(1)
                        Text(detail(saved)).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 56)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
            if chosen == nil {
                Button { model.editsSaved = saved.place } label: { Image(systemName: "pencil").foregroundStyle(Theme.muted).frame(width: 44, height: 44).contentShape(.rect) }
                    .accessibilityLabel("Edit " + saved.title)
            }
        }
    }

    private func detail(_ saved: SavedPlace) -> String {
        let place = saved.place, isPlain = place.name.isEmpty || place.kindID == "point"
        return [saved.isRenamed ? place.title : "", isPlain ? "" : place.kind.label, model.away(place) ?? place.city].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func bar(_ ids: Set<String>, in list: SavedList) -> some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(model.store.saved.lists.filter { $0.id != list.id }) { other in
                    Button { model.move(Array(ids), to: other); chosen = nil } label: { Label { Text(other.name) } icon: { Image(uiImage: MapImages.savedPin(other.pin)) } }
                }
            } label: { Text("Move") }
                .buttonStyle(BoxButton())
                .disabled(ids.isEmpty || model.store.saved.lists.count < 2)
            Button("Remove") { model.unsave(Array(ids)); chosen = nil }.buttonStyle(BoxButton(ink: Theme.red)).disabled(ids.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Line() }
    }
}

/// A list's name, color and whether the map shows it. The color changes on the map at once.
struct EditListView: View {
    @Environment(AppModel.self) private var model
    /// Nothing for a new list.
    let id: String?
    @State private var name = ""
    @State private var color = PinColor.magenta
    @State private var isShown = true
    @State private var isDeleting = false

    private var list: SavedList? { id.flatMap { id in model.store.saved.lists.first { $0.id == id } } }
    private var isNamed: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PanelHeader(title: id == nil ? "New list" : "Edit list") { rename(); model.back() }
                Button("Done", action: done).buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false)).fixedSize().padding(.top, 8).disabled(!isNamed)
            }
            .padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ListForm(name: $name, color: $color, isShown: $isShown, isNew: id == nil, done: done)
                    if let list, model.store.saved.lists.count > 1 { delete(list) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .onAppear {
            name = list?.name ?? ""
            color = list?.pin ?? model.store.saved.nextColor
            isShown = list.map(model.settings.shownLists.shows) ?? true
        }
        .onChange(of: color) { if let list { model.store.saved.color(list, color) } }
        .onChange(of: isShown) { if let list, model.settings.shownLists.shows(list) != isShown { model.settings.shownLists.show(list, isShown, of: model.store.saved.lists) } }
    }

    private func rename() { if let list { model.store.saved.rename(list, to: name) } }

    private func done() {
        guard isNamed else { return }
        if id == nil { model.addList(named: name, color: color, isShown: isShown) } else { rename() }
        model.back()
    }

    @ViewBuilder private func delete(_ list: SavedList) -> some View {
        let places = model.store.saved.places(in: list).count
        Line()
        Button("Delete list") { isDeleting = true }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.red)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .confirmationDialog("Delete “\(list.name)”?", isPresented: $isDeleting, titleVisibility: .visible) {
                if places == 0 { Button("Delete list", role: .destructive) { model.delete(list, movingPlacesTo: nil) } } else {
                    if let other = model.store.saved.list(besides: list) { Button("Keep the places in \(other.name)") { model.delete(list, movingPlacesTo: other) } }
                    Button("Delete the list and its places", role: .destructive) { model.delete(list, movingPlacesTo: nil) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { if places > 0 { Text("It has \(count(places)).") } }
    }
}

/// The fields for a list, in the panel and in the sheet of a saved place.
private struct ListForm: View {
    @Binding var name: String
    @Binding var color: PinColor
    @Binding var isShown: Bool
    let isNew: Bool
    let done: () -> Void
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Name").font(.subheadline.bold()).padding(.bottom, 6).accessibilityHidden(true)
            TextField("Name of the list", text: $name)
                .focused($isTyping)
                .submitLabel(.done)
                .onSubmit(done)
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
                .background(Theme.soft, in: .rect(cornerRadius: 12))
            Text("Pin color").font(.subheadline.bold()).padding(.top, 18).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                ForEach(PinColor.allCases, id: \.self) { c in
                    Button { color = c } label: {
                        Circle().fill(Theme.pin(c)).frame(width: 32, height: 32)
                            .overlay { if c == color { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.white) } }
                            .padding(4)
                            .overlay { if c == color { Circle().strokeBorder(Theme.ink, lineWidth: 2) } }
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(c.rawValue.capitalized)
                    .accessibilityAddTraits(c == color ? .isSelected : [])
                }
            }
            .padding(.bottom, 14)
            Line()
            Toggle("Show on the map", isOn: $isShown).tint(Theme.green).frame(minHeight: 52)
        }
        .onAppear { if isNew { isTyping = true } }
    }
}

/// A saved place's own name, and which list it's in.
struct SavedPlaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let place: Place
    @State private var name = ""
    /// The new list that the person is making for it.
    @State private var isAdding = false
    @State private var listName = ""
    @State private var color = PinColor.magenta
    @State private var isShown = true

    private var isListNamed: Bool { !listName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var original: String { model.store.saved.places[place.id]?.place.title ?? place.title }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { if isAdding { newList } else { fields } }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
        .foregroundStyle(Theme.ink)
        .presentationDetents([.fraction(0.72), .large])
        .presentationBackground(.white)
        .onAppear { name = model.title(of: place) }
        .onDisappear { model.store.saved.rename(place.id, to: name) }
    }

    @ViewBuilder private var fields: some View {
        HStack {
            Text("Saved place").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
        }
        .padding(.top, 20)
        .padding(.bottom, 14)
        Text("Name").font(.subheadline.bold()).padding(.bottom, 6).accessibilityHidden(true)
        HStack(spacing: 0) {
            TextField(original, text: $name).submitLabel(.done).accessibilityLabel("Name")
            if name != original {
                Button { name = original } label: { Image(systemName: "xmark").foregroundStyle(Theme.muted).frame(width: 44, height: 46).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use the original name")
            }
        }
        .padding(.leading, 14)
        .frame(minHeight: 46)
        .background(Theme.soft, in: .rect(cornerRadius: 12))
        if name != original { Text("Original name: \(original)").font(.footnote).foregroundStyle(Theme.muted).padding(.top, 6) }
        SectionTitle("List")
        ForEach(model.store.saved.lists) { list in
            let isIn = model.store.saved.list(of: place.id)?.id == list.id
            Line()
            Button { model.store.saved.save(model.store.saved.places[place.id]?.place ?? place, to: list) } label: {
                HStack(spacing: 14) {
                    ListPin(color: list.pin)
                    Text(list.name).lineLimit(1)
                    Spacer()
                    if isIn { Image(systemName: "checkmark").fontWeight(.semibold) }
                }
                .frame(minHeight: 50)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isIn ? .isSelected : [])
        }
        Line()
        Button { listName = ""; color = model.store.saved.nextColor; isShown = true; isAdding = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "plus").frame(width: 22).accessibilityHidden(true)
                Text("New list")
                Spacer()
            }
            .foregroundStyle(Theme.transit)
            .frame(minHeight: 50)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        Line()
        Button("Remove from saved places") {
            model.unsave([place.id])
            dismiss()
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.red)
        .frame(minHeight: 50)
    }

    @ViewBuilder private var newList: some View {
        HStack(spacing: 12) {
            PanelHeader(title: "New list") { isAdding = false }
            Button("Done", action: add).buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false)).fixedSize().padding(.top, 8).disabled(!isListNamed)
        }
        ListForm(name: $listName, color: $color, isShown: $isShown, isNew: true, done: add)
    }

    private func add() {
        guard let list = model.addList(named: listName, color: color, isShown: isShown) else { return }
        model.store.saved.save(model.store.saved.places[place.id]?.place ?? place, to: list)
        isAdding = false
    }
}
