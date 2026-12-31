import SwiftUI
import WayfinderKit

struct Stars: View {
    let rating: Double
    var size: CGFloat = 13

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1 ... 5, id: \.self) { i in
                Image(systemName: "star.fill").font(.system(size: size)).foregroundStyle(Double(i) <= rating + 0.25 ? Theme.star : Color(hex: "D5D2CA"))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(rating.formatted(.number.precision(.fractionLength(0 ... 1)))) of 5 stars")
    }
}

/// The reviews on a place's page.
struct ReviewList: View {
    @Environment(AppModel.self) private var model
    let place: Place

    var body: some View {
        let all = model.community.reviews(of: place)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                SectionTitle("Reviews")
                Spacer()
                if !all.isEmpty {
                    Image(systemName: "star.fill").font(.footnote).foregroundStyle(Theme.star).accessibilityHidden(true)
                    Text((Double(all.reduce(0) { $0 + $1.rating }) / Double(all.count)).formatted(.number.precision(.fractionLength(1)))).font(.subheadline.bold())
                    Text("from \(all.count)").font(.subheadline).foregroundStyle(Theme.muted)
                }
            }
            if all.isEmpty { Text("No reviews yet.").font(.subheadline).foregroundStyle(Theme.muted) }
            ForEach(all, id: \.self) { ReviewRow(review: $0) }
        }
        .task(id: place.id) { await model.community.refresh(place) }
    }
}

private struct ReviewRow: View {
    @Environment(AppModel.self) private var model
    let review: Review

    var body: some View {
        let isWaiting = model.community.isWaiting(review), isOwn = isWaiting || model.community.ownReviews.contains(review)
        Line()
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if let url = URL(string: "https://bsky.app/profile/" + review.author), !isWaiting { Link("@" + review.handle, destination: url).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink) } else { Text("@" + review.handle).font(.subheadline.weight(.semibold)) }
                Spacer()
                Text(isWaiting ? "Waiting to send" : review.date.formatted(.relative(presentation: .named))).font(.footnote).foregroundStyle(Theme.muted)
                if isOwn {
                    Menu {
                        Button("Delete review", systemImage: "trash", role: .destructive) { Task { model.say(await model.community.delete(review) ? "Deleted" : "Couldn’t be deleted. Try again later.") } }
                    } label: { Image(systemName: "ellipsis").frame(width: 30, height: 24).contentShape(.rect) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("More")
                }
            }
            Stars(rating: Double(review.rating))
            if !review.text.isEmpty { Text(review.text).font(.subheadline).textSelection(.enabled) }
        }
        .padding(.vertical, 12)
    }
}

/// Writing a review.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    let place: Place
    @State private var rating = 0
    @State private var text = ""
    @State private var isPosting = false
    @State private var isSigningIn = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelHeader(title: "Review \(place.title)") { model.back() }
                HStack(spacing: 6) {
                    ForEach(1 ... 5, id: \.self) { i in
                        Button { rating = i } label: { Image(systemName: "star.fill").font(.system(size: 30)).foregroundStyle(i <= rating ? Theme.star : Color(hex: "D5D2CA")).frame(width: 46, height: 46) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(i == 1 ? "1 star" : "\(i) stars")
                            .accessibilityAddTraits(i == rating ? .isSelected : [])
                    }
                }
                .padding(.leading, -6)
                TextField("What was it like?", text: $text, axis: .vertical)
                    .lineLimit(5 ... 12)
                    .padding(14)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: "C9C6BE")) }
                    .padding(.vertical, 12)
                if let handle = model.community.handle {
                    HStack(spacing: 4) {
                        Text("Posting as").foregroundStyle(Theme.muted)
                        Button("@" + handle) { model.showsSettings = true }.buttonStyle(.plain).underline().foregroundStyle(Theme.transit)
                    }
                    .font(.subheadline)
                    .padding(.bottom, 14)
                    Button("Post review") {
                        isPosting = true
                        Task {
                            let isOut = await model.community.post(rating, text, about: place)
                            model.back()
                            model.say(isOut ? "Review posted" : "Saved, sends when online")
                        }
                    }
                    .buttonStyle(BoxButton.main)
                    .disabled(rating == 0 || isPosting)
                } else {
                    Button("Sign in to post") { isSigningIn = true }.buttonStyle(BoxButton.main)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .sheet(isPresented: $isSigningIn) {
            NavigationStack { SignInView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { isSigningIn = false } } } }
                .environment(model).preferredColorScheme(.light).tint(Theme.accent)
        }
        .onChange(of: model.community.handle) { if model.community.handle != nil { isSigningIn = false } }
    }
}

/// Correcting what the map says about a place.
struct FixView: View {
    @Environment(AppModel.self) private var model
    let place: Place
    @State private var values: [String: String] = [:]
    @State private var isAsking = false
    @State private var isSending = false

    private static let yesNo = [("", "Not known"), ("yes", "Yes"), ("no", "No")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PanelHeader(title: "Fix information") { model.back() }
                field("Name", "name")
                VStack(alignment: .leading, spacing: 6) {
                    field("Opening hours", "opening_hours", hint: "Tu-Sa 09:00-19:00; Su 10:00-13:00")
                    let text = value("opening_hours")
                    if !text.isEmpty {
                        if let hours = OpeningHours(text, at: place.coordinate) {
                            ForEach(hours.week(of: Date(), in: model.zone), id: \.day) { day, hours in HStack { Text(day); Spacer(); Text(hours) } }.font(.footnote).foregroundStyle(Theme.muted)
                        } else { Text("Write it like this: Tu-Sa 09:00-19:00; Su 10:00-13:00").font(.footnote).foregroundStyle(Theme.red) }
                    }
                }
                field("Phone", "phone").keyboardType(.phonePad)
                field("Website", "website").keyboardType(.URL).textInputAutocapitalization(.never)
                picker("Seats outside", "outdoor_seating", Self.yesNo)
                picker("Wi-Fi", "internet_access", [("", "Not known"), ("wlan", "Yes"), ("no", "No")])
                picker("Wheelchair access", "wheelchair", [("", "Not known"), ("yes", "Yes"), ("limited", "Limited"), ("no", "No")])
                if let mapper = model.community.mapper {
                    HStack(spacing: 4) {
                        Text("Saving to OpenStreetMap as").foregroundStyle(Theme.muted)
                        Button(mapper) { model.showsSettings = true }.buttonStyle(.plain).underline().foregroundStyle(Theme.transit)
                    }
                    .font(.subheadline)
                    Button("Save") { send(Fix(place: place, tags: changes)) }.buttonStyle(BoxButton.main).disabled(changes.isEmpty || isSending || !hoursAreFine)
                    Button("Report as closed") { isAsking = true }.buttonStyle(BoxButton(ink: Theme.red)).disabled(isSending)
                } else {
                    Button("Sign in to OpenStreetMap") { Task { if let problem = await model.community.signInToMap() { model.say(problem) } } }.buttonStyle(BoxButton.main)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .confirmationDialog("Has \(place.title) closed for good?", isPresented: $isAsking, titleVisibility: .visible) {
            Button("Report as closed", role: .destructive) { send(Fix(place: place, isClosed: true)) }
        } message: { Text("Someone who maps the area will check it.") }
    }

    private var hoursAreFine: Bool { changes["opening_hours"].map { $0.isEmpty || OpeningHours($0, at: place.coordinate) != nil } ?? true }

    private func original(_ key: String) -> String {
        switch key {
        case "name": place.name
        case "opening_hours": place.hours
        case "phone": place.phone
        case "website": place.website
        default: place.tags[key] ?? ""
        }
    }

    private func value(_ key: String) -> String { (values[key] ?? original(key)).trimmingCharacters(in: .whitespaces) }

    private var changes: [String: String] { values.mapValues { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.value != original($0.key) } }

    private func binding(_ key: String) -> Binding<String> { .init(get: { values[key] ?? original(key) }, set: { values[key] = $0 }) }

    private func field(_ label: String, _ key: String, hint: String = "") -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.footnote).foregroundStyle(Theme.muted)
            TextField(hint, text: binding(key)).autocorrectionDisabled().padding(.horizontal, 14).frame(minHeight: 46).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: "C9C6BE")) }.accessibilityLabel(label)
        }
    }

    private func picker(_ label: String, _ key: String, _ all: [(String, String)]) -> some View {
        // A value this list doesn't know, such as "terrace", stays what it is
        let known = all.contains { $0.0 == original(key) } ? all : all + [(original(key), original(key).replacingOccurrences(of: "_", with: " "))]
        return HStack {
            Text(label)
            Spacer()
            Picker(label, selection: binding(key)) { ForEach(known, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden()
        }
        .frame(minHeight: 40)
    }

    private func send(_ fix: Fix) {
        isSending = true
        Task {
            let isOut = await model.community.send(fix)
            model.back()
            model.say(isOut ? "Saved to OpenStreetMap" : "Saved, sends when online")
        }
    }
}

// MARK: Accounts

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var handle = ""
    @State private var problem = ""
    @State private var isBusy = false

    var body: some View {
        List {
            Section {
                TextField("you.bsky.social", text: $handle).autocorrectionDisabled().textInputAutocapitalization(.never).textContentType(.username).keyboardType(.URL).accessibilityLabel("Handle")
            } header: {
                Text("Sign in with your handle to post reviews. A Bluesky account works.").font(.subheadline).textCase(nil).foregroundStyle(Theme.muted).padding(.bottom, 8)
            } footer: { if !problem.isEmpty { Text(problem).foregroundStyle(Theme.red) } }
            Section {
                Button {
                    isBusy = true
                    Task {
                        problem = await model.community.signIn(handle) ?? ""
                        isBusy = false
                        if model.community.handle != nil { dismiss() }
                    }
                } label: { HStack { Text("Continue in browser"); if isBusy { Spacer(); ProgressView() } } }
                    .disabled(!handle.contains(".") || isBusy)
                if let url = URL(string: "https://bsky.app") { Link("Create an account", destination: url).foregroundStyle(Theme.transit) }
            }
        }
        .navigationTitle("AT Protocol")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AccountView: View {
    @Environment(AppModel.self) private var model
    @State private var isAsking = false

    var body: some View {
        if let handle = model.community.handle {
            List {
                Section {
                    LabeledContent("Handle", value: "@" + handle)
                    if let server = model.community.server { LabeledContent("Hosted by", value: server) }
                }
                Section("Your reviews") {
                    if model.community.ownReviews.isEmpty { Text("None yet").foregroundStyle(Theme.muted) }
                    ForEach(model.community.ownReviews, id: \.self) { r in
                        LabeledContent { Stars(rating: Double(r.rating)) } label: {
                            Text(r.placeName)
                            Text(model.community.isWaiting(r) ? "Waiting to send" : r.date.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                }
                RejectedSection()
                Section { Button("Sign out") { isAsking = true }.foregroundStyle(Theme.red) }
            }
            .foregroundStyle(Theme.ink)
            .navigationTitle("AT Protocol")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Sign out?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await model.community.signOut() } }
            } message: { if model.community.ownReviews.contains(where: model.community.isWaiting) { Text("Reviews that haven’t been sent will be deleted.") } }
        } else { SignInView() }
    }
}

struct MapAccountView: View {
    @Environment(AppModel.self) private var model
    @State private var problem = ""
    @State private var isAsking = false

    var body: some View {
        List {
            if let mapper = model.community.mapper {
                Section { LabeledContent("User name", value: mapper) }
                Section("Waiting to send") {
                    if model.community.fixes.isEmpty { Text("Nothing").foregroundStyle(Theme.muted) }
                    ForEach(model.community.fixes) { f in LabeledContent(f.place.title, value: f.isClosed ? "Closed" : f.tags.keys.sorted().joined(separator: ", ").replacingOccurrences(of: "_", with: " ")) }
                }
                RejectedSection()
                Section { Button("Sign out") { isAsking = true }.foregroundStyle(Theme.red) }
            } else {
                Section {
                    Button("Continue in browser") { Task { problem = await model.community.signInToMap() ?? "" } }
                    if let url = URL(string: "https://www.openstreetmap.org/user/new") { Link("Create an account", destination: url).foregroundStyle(Theme.transit) }
                } header: {
                    Text("Sign in to fix opening hours, names and other place information.").font(.subheadline).textCase(nil).foregroundStyle(Theme.muted).padding(.bottom, 8)
                } footer: { if !problem.isEmpty { Text(problem).foregroundStyle(Theme.red) } }
            }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle("OpenStreetMap")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out?", isPresented: $isAsking, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await model.community.signOutOfMap() } }
        } message: { if !model.community.fixes.isEmpty { Text("Fixes that haven’t been sent will be deleted.") } }
    }
}

private struct RejectedSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.community.rejected.isEmpty {
            Section("Not accepted") {
                ForEach(model.community.rejected, id: \.self) { r in VStack(alignment: .leading) { Text(r.title); Text(r.reason).font(.footnote).foregroundStyle(Theme.muted) } }
                Button("Clear") { model.community.forgetRejected() }.foregroundStyle(Theme.transit)
            }
        }
    }
}
