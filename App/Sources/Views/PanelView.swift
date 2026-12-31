import SwiftUI
import WayfinderKit

/// What the panel shows: one screen at a time.
struct PanelView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.screen {
            case .home: HomeView()
            case .layers: LayersView()
            case .place(let place): PlaceView(place: model.community.fixed(place)).id(place.id)
            case .directions(let place): DirectionsView(place: place)
            case .navigation(let place): GuidanceView(place: place)
            case .review(let place): ReviewView(place: place)
            case .edit(let place): FixView(place: place)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) { NoticeBar() }
        .foregroundStyle(Theme.ink)
        .fullScreenCover(isPresented: $model.showsSettings) {
            SettingsView().environment(model).preferredColorScheme(.light).tint(Theme.accent)
        }
        .sheet(isPresented: $model.choosesList) {
            if let place = model.screen.place { ListPicker(place: place).environment(model).preferredColorScheme(.light).tint(Theme.accent) }
        }
    }
}

/// Says what just happened, for a few seconds, without moving anything.
private struct NoticeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let notice = model.notice {
            HStack {
                Text(notice.text).font(.subheadline)
                Spacer()
                if !notice.button.isEmpty {
                    Button(notice.button) { model.noticeTapped() }.font(.subheadline.bold()).buttonStyle(.plain)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(Theme.ink, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .transition(.opacity)
        }
    }
}

struct LayersView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelHeader(title: "Map layers") { model.back() }
                ForEach(Overlay.allCases) { overlay in
                    Line()
                    row(overlay.label, overlay.detail, Color(hex: overlay.color), isOn: .init(
                        get: { settings.overlays.contains(overlay) },
                        set: { if $0 { settings.overlays.insert(overlay) } else { settings.overlays.remove(overlay) } }))
                }
                Line()
                row("Saved places", "", Theme.accent, isOn: $settings.showsSaved)
            }
            .padding(.horizontal, 20)
        }
    }

    private func row(_ label: String, _ detail: String, _ color: Color, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                Circle().fill(color).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).font(.body)
                    if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Theme.muted) }
                }
            }
        }
        .tint(Theme.green)
        .frame(minHeight: 58)
    }
}

/// Which list a saved place is in.
struct ListPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let place: Place
    @State private var name = ""
    @State private var isNaming = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.store.saved.lists) { list in
                        Button {
                            model.save(place, to: list)
                            dismiss()
                        } label: {
                            HStack {
                                Text(list.name)
                                Spacer()
                                if model.store.saved.list(of: place.id)?.id == list.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                            .contentShape(.rect)
                        }
                    }
                    Button("New list…") { isNaming = true }.foregroundStyle(Theme.transit)
                }
                Section {
                    Button("Remove") {
                        model.unsave(place)
                        dismiss()
                    }
                    .foregroundStyle(Theme.red)
                }
            }
            .foregroundStyle(Theme.ink)
            .navigationTitle("Save to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } } }
            .alert("New list", isPresented: $isNaming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) { name = "" }
                Button("Save") {
                    if let list = model.store.saved.add(listNamed: name) { model.save(place, to: list) }
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium])
        .presentationBackground(Color(.systemGroupedBackground))
    }
}
