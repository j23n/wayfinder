import SwiftUI
import WayfinderKit

struct PlaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let place: Place
    @State private var showsWeek = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let from = model.cameFrom {
                    Button { model.back() } label: { Label(from.title, systemImage: "chevron.left").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.transit).frame(minHeight: 36).contentShape(.rect) }
                        .buttonStyle(.plain).padding(.top, 14).padding(.bottom, -14).accessibilityLabel("Back to \(from.title)")
                }
                header
                buttons.padding(.bottom, 14)
                if !hasMap { MapOffer(place: place).padding(.bottom, 14) }
                About(place: place).padding(.bottom, 6)
                facts
                if ["station", "bus_stop"].contains(place.kindID) { Departures(place: place) }
                if place.isOnOpenStreetMap { ReviewList(place: place) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
    }

    private var hasMap: Bool { model.hasMap(at: place.coordinate) }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: place)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text([model.store.saved.places[place.id]?.isRenamed == true ? place.title : "", place.name.isEmpty || place.kindID == "point" ? "" : place.kindLabel, place.address].filter { !$0.isEmpty }.joined(separator: ", ")).font(.subheadline).foregroundStyle(Theme.muted)
                if let hours = place.openingHours {
                    Text(hours.summary(at: Date(), in: model.zone)).font(.subheadline.weight(.semibold)).foregroundStyle(hours.isOpen(at: Date(), in: model.zone) ? Theme.green : Theme.red)
                }
            }
            Spacer(minLength: 0)
            Menu {
                if hasMap { Button("Directions from here", systemImage: "mappin.and.ellipse") { model.directions(from: place) } }
                ShareLink(item: URL(string: "https://www.openstreetmap.org/?mlat=\(place.coordinate.lat)&mlon=\(place.coordinate.lon)#map=18/\(place.coordinate.lat)/\(place.coordinate.lon)") ?? .documentsDirectory)
            } label: { Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)) }
                .buttonStyle(RoundButton())
                .accessibilityLabel("More")
            Button { model.back() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
                .buttonStyle(RoundButton())
                .accessibilityLabel("Close")
        }
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    private var buttons: some View {
        let list = model.store.saved.list(of: place.id)
        return HStack(spacing: 8) {
            if hasMap { Button { model.directions(to: place) } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }.buttonStyle(BoxButton.main).frame(minWidth: 132) }
            Button { model.toggleSaved(place) } label: {
                Label { Text(list == nil ? "Save" : "Saved") } icon: { Image(systemName: list == nil ? "bookmark" : "bookmark.fill").foregroundStyle(list.map { Theme.pin($0.pin) } ?? Theme.ink) }
            }
            .buttonStyle(BoxButton())
            .accessibilityValue(list?.name ?? "")
            if place.isOnOpenStreetMap, place.kind.group != "place" { Button { model.review(place) } label: { Label("Review", systemImage: "square.and.pencil") }.buttonStyle(BoxButton()) }
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let hours = place.openingHours {
                Line()
                Button { withAnimation(.snappy) { showsWeek.toggle() } } label: {
                    HStack {
                        Text("Hours").foregroundStyle(Theme.muted)
                        Spacer()
                        Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(Theme.muted).rotationEffect(.degrees(showsWeek ? 180 : 0))
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(showsWeek ? "Hides the week" : "Shows the week")
                if showsWeek {
                    ForEach(hours.week(of: Date(), in: model.zone), id: \.day) { day, text in
                        HStack(alignment: .firstTextBaseline) { Text(day); Spacer(); Text(text).multilineTextAlignment(.trailing) }.font(.subheadline).padding(.bottom, 8)
                    }
                }
            } else if !place.hours.isEmpty { fact("Hours", place.hours) }
            ForEach(place.facts, id: \.label) { fact($0.label, $0.value) }
            if !place.phone.isEmpty, let url = URL(string: "tel:" + place.phone.filter { $0.isNumber || $0 == "+" }) { link("Phone", place.phone, url) }
            if let url = website { link("Website", url.host()?.replacingOccurrences(of: "www.", with: "") ?? "", url) }
            if Community.canFix, place.isOnOpenStreetMap, place.kind.group != "place" {
                Line()
                Button { model.edit(place) } label: { Label("Fix information", systemImage: "pencil").fontWeight(.medium).foregroundStyle(Theme.transit).frame(minHeight: 44).contentShape(.rect) }.buttonStyle(.plain)
            }
        }
        .font(.subheadline)
    }

    private var website: URL? {
        guard !place.website.isEmpty else { return nil }
        let url = URL(string: place.website.contains("://") ? place.website : "https://" + place.website)
        return url?.host() == nil ? nil : url
    }

    @ViewBuilder private func fact(_ label: String, _ value: String) -> some View {
        Line()
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func link(_ label: String, _ value: String, _ url: URL) -> some View {
        Line()
        HStack(spacing: 16) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            Button(value) { openURL(url) }.buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Theme.transit).lineLimit(1)
        }
        .frame(minHeight: 44)
    }
}

/// Offers the map that a place without one needs. It only asks for the list of maps when the person wants it.
struct MapOffer: View {
    @Environment(AppModel.self) private var model
    let place: Place
    var text = "You have no offline map of this place, so there are no directions. You can save it for later."

    var body: some View {
        let downloads = model.downloads
        VStack(alignment: .leading, spacing: 10) {
            Text(text).foregroundStyle(Theme.muted)
            if let map = downloads.map(at: place.coordinate) {
                Text(map.info.title).font(.headline)
                DownloadRow(map: map, label: "Download map").buttonStyle(BoxButton())
                note
            } else if downloads.maps != nil {
                Text("There’s no map to download for this place yet.").foregroundStyle(Theme.muted)
            } else if downloads.isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 46)
            } else {
                if downloads.couldNotLoad { Text("The list of maps couldn’t be loaded. Check your connection.").foregroundStyle(Theme.red) }
                Button(downloads.couldNotLoad ? "Try again" : "Look for a map") { Task { await downloads.load() } }.buttonStyle(BoxButton())
                note
            }
        }
        .font(.subheadline)
    }

    private var note: some View { Text(DownloadRow.note).font(.footnote).foregroundStyle(Theme.muted) }
}

/// What leaves next from a stop.
private struct Departures: View {
    @Environment(AppModel.self) private var model
    let place: Place
    @State private var next: [Timetable.Departure] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !next.isEmpty {
                SectionTitle("Next departures")
                ForEach(Array(next.enumerated()), id: \.offset) { i, d in
                    let day = Units.day(d.time, in: model.zone)
                    if !day.isEmpty, i == 0 || day != Units.day(next[i - 1].time, in: model.zone) {
                        Text(day.capitalizedFirst).font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).padding(.top, i == 0 ? 0 : 10).padding(.bottom, 6)
                    }
                    Line()
                    HStack(spacing: 10) {
                        LineBadge(line: d.line)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.headsign).font(.subheadline).lineLimit(1)
                            if d.line.isOnRequest { Text("Book ahead").font(.footnote).foregroundStyle(Theme.muted) }
                        }
                        Spacer()
                        Text(Units.clock(d.time, in: model.zone)).font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                    .frame(minHeight: 42)
                }
                if let time = next.map(\.time).max(), let last = model.endedTimetable(at: [place], before: time) { OldTimetable(last: last).padding(.top, 8) }
            }
        }
        .task(id: place.id) {
            guard let timetable = model.library.pack(at: place.coordinate)?.timetable else { return }
            let c = place.coordinate, reach = place.kindID == "station" ? 200.0 : 40.0
            // What has left goes away, also while the page stays open
            repeat {
                next = await Task.detached { timetable.nextDepartures(near: c, within: reach, after: Date(), limit: 10) }.value
                while !Task.isCancelled, let first = next.first, first.time > Date() { try? await Task.sleep(for: .seconds(20)) }
            } while !Task.isCancelled && !next.isEmpty
        }
    }
}

/// Says that times are those of the last week of a timetable that has ended.
struct OldTimetable: View {
    /// Its last day, such as "2027-03-02".
    let last: String

    var body: some View {
        if let day = try? Date(last, strategy: .iso8601.year().month().day()) {
            Text("Some timetables ended in \(day.formatted(.dateTime.month(.wide).year())). Their times are those of their last weeks.").font(.footnote).foregroundStyle(Theme.muted)
        }
    }
}
