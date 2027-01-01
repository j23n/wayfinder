import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import WayfinderKit

/// The reviews on a place's page.
struct ReviewList: View {
    @Environment(AppModel.self) private var model
    let place: Place

    var body: some View {
        let all = model.community.reviews(of: place), average = Reviews.average(all)
        // Stars alone only count for the average, unless they are the person's own or have pictures
        let shown = all.filter { !$0.text.isEmpty || !$0.pictures.isEmpty || model.community.ownReviews.contains($0) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle("Reviews")
                Spacer()
                if let average {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill").foregroundStyle(Theme.star)
                        Text(average.stars.formatted(.number.precision(.fractionLength(1)))).fontWeight(.semibold)
                        Text("from \(average.count)").foregroundStyle(Theme.muted)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(average.stars.formatted(.number.precision(.fractionLength(1)))) of 5 stars, from \(average.count)")
                }
            }
            if all.isEmpty { Text("No reviews yet.").font(.subheadline).foregroundStyle(Theme.muted) }
            ForEach(shown, id: \.self) { ReviewRow(review: $0) }
        }
        .task { await model.community.refresh() }
    }
}

private struct ReviewRow: View {
    @Environment(AppModel.self) private var model
    let review: Review
    @State private var showsPictures = false
    /// What the review is in, when the device can translate it for the person.
    @State private var language: String?
    @State private var translator = Translator()

    var body: some View {
        let isWaiting = model.community.isWaiting(review), isOwn = isWaiting || model.community.ownReviews.contains(review)
        Line()
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                author.font(.subheadline.weight(.semibold))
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
            if let stars = review.stars { Stars(count: stars) }
            if !review.text.isEmpty { Text(translator.texts[0] ?? review.text).font(.subheadline).textSelection(.enabled) }
            if let language, !isOwn { translation(from: language) }
            if !review.pictures.isEmpty {
                // Their server sees which ones someone opens, so that's up to the person. Waiting ones are on this device
                if showsPictures || isWaiting { PictureStrip(pictures: review.pictures.map(model.community.stored)) } else {
                    Button { showsPictures = true } label: { Label(review.pictures.count == 1 ? "Show picture" : "Show \(review.pictures.count) pictures", systemImage: "photo") }
                        .labelStyle(EvenLabel()).buttonStyle(.plain).font(.subheadline.weight(.medium)).foregroundStyle(Theme.transit).frame(minHeight: 36)
                }
            }
            Text(review.license.map { review.source.rawValue + ", " + $0 } ?? review.source.rawValue).font(.footnote).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 12)
        .task(id: review.text) {
            guard let found = Language.foreign(review.text, preferred: Locale.preferredLanguages), await Language.canTranslate(found, to: Language.own) else { return }
            language = found
        }
        .translates(with: translator)
    }

    @ViewBuilder private func translation(from language: String) -> some View {
        if translator.texts[0] != nil {
            HStack {
                Text("Translated from \(Language.name(language)) on this device").foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                Button("Show original") { translator.clear() }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.transit).frame(minHeight: 36).contentShape(.rect)
            }
            .font(.footnote)
        } else {
            Button {
                // Not disabled, as that would dim the progress
                if !translator.isBusy || translator.isWaiting { translator.translate([review.text], from: language) }
            } label: {
                Group {
                    if let progress = translator.progress { Label { Text(progress) } icon: { ProgressView().tint(Theme.transit) } } else { Label("Translate to \(Language.name(Language.own))", systemImage: "translate") }
                }
                .labelStyle(EvenLabel()).frame(minHeight: 36).contentShape(.rect)
            }
            .buttonStyle(.plain).font(.subheadline.weight(.medium)).foregroundStyle(Theme.transit)
            if translator.progress == nil { TranslationNote(translator: translator) }
        }
    }

    @ViewBuilder private var author: some View {
        if review.source == .mangrove { Text(review.handle.isEmpty ? "No name" : review.handle) } else if !review.id.isEmpty, let url = URL(string: "https://bsky.app/profile/" + review.author) {
            Link("@" + review.handle, destination: url).foregroundStyle(Theme.ink)
        } else { Text("@" + review.handle) }
    }
}

/// Gives all icons the same width, so that the words of buttons below each other line up.
private struct EvenLabel: LabelStyle {
    @ScaledMetric(relativeTo: .subheadline) private var width = 22.0

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.icon.frame(width: width); configuration.title }
    }
}

private struct Stars: View {
    let count: Int

    var body: some View {
        HStack(spacing: 2) { ForEach(1 ... 5, id: \.self) { Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle($0 <= count ? Theme.star : Theme.line) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(count == 1 ? "1 star" : "\(count) stars")
    }
}

/// A review's pictures side by side. A tap shows one in full.
private struct PictureStrip: View {
    let pictures: [URL]
    @State private var open: Opened?

    private struct Opened: Identifiable { let id: URL }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(pictures, id: \.self) { url in
                    Button { open = Opened(id: url) } label: { Picture(url: url, side: 600, fills: true).frame(width: 150, height: 112).clipShape(.rect(cornerRadius: 12)) }
                        .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
        .fullScreenCover(item: $open) { one in
            NavigationStack {
                TabView(selection: Binding(get: { one.id }, set: { open = Opened(id: $0) })) {
                    ForEach(pictures, id: \.self) { Picture(url: $0, side: 2000, fills: false).tag($0) }
                }
                .tabViewStyle(.page(indexDisplayMode: pictures.count > 1 ? .always : .never))
                .background(.black)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { open = nil } } }
            }
        }
    }
}

private struct Picture: View {
    let url: URL
    let side: Int
    let fills: Bool
    @State private var image: CGImage?
    @State private var isMissing = false

    var body: some View {
        ZStack {
            if fills { Theme.soft }
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fills ? .fill : .fit) } else if isMissing {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(Theme.muted)
            } else { ProgressView() }
        }
        .task(id: url) {
            image = await Pictures.load(url, side: side)
            isMissing = image == nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isMissing ? "Picture, couldn’t be loaded" : "Picture from the review")
    }
}

/// Writing a review.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    let place: Place
    @State private var stars = 0
    @State private var text = ""
    @State private var picked: [PhotosPickerItem] = []
    @State private var pictures: [Data] = []
    @State private var showsCamera = false
    @State private var isPosting = false
    @State private var account: Account?

    private enum Account: Identifiable { case mangrove, cartes; var id: Self { self } }

    var body: some View {
        @Bindable var settings = model.settings
        let community = model.community
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelHeader(title: "Review \(place.title)") { model.back() }
                if sources != [.cartes] { starButtons }
                TextField("What was it like?", text: $text, axis: .vertical)
                    .lineLimit(4 ... 12)
                    .padding(14)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: "C9C6BE")) }
                    .padding(.vertical, 12)
                if sources != [.cartes] { pictureButtons }
                SectionTitle("Post to")
                target("Mangrove", "Stars, text and pictures", $settings.reviewsOnMangrove, community.reviewer.map { $0.isEmpty ? "No name" : $0 }, .mangrove)
                target("cartes.app", "Only the text", $settings.reviewsOnCartes, community.handle.map { "@" + $0 }, .cartes)
                Line()
                Text(note).font(.footnote).foregroundStyle(isTooLong ? Theme.red : Theme.muted).padding(.vertical, 12)
                if community.reviewer == nil, community.handle == nil {
                    Button("Create an account to post") { account = .mangrove }.buttonStyle(BoxButton.main)
                } else { Button("Post review", action: post).buttonStyle(BoxButton.main).disabled(!canPost) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .sheet(item: $account) { which in
            NavigationStack {
                Group { if which == .mangrove { ReviewerView() } else { AccountView() } }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", role: .close) { account = nil } } }
            }
            .environment(model).preferredColorScheme(.light).tint(Theme.accent)
        }
        // Whoever makes an account from here wants to post with it
        .onChange(of: community.reviewer == nil) { _, isGone in if !isGone { (model.settings.reviewsOnMangrove, account) = (true, nil) } }
        .onChange(of: community.handle == nil) { _, isGone in if !isGone { (model.settings.reviewsOnCartes, account) = (true, nil) } }
        .onChange(of: picked) { if !picked.isEmpty { add(picked) } }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraView { image in
                showsCamera = false
                if let image { Task { add(await Pictures.reduced(image)) } }
            }
            .ignoresSafeArea()
        }
    }

    /// Where the review goes. Without any account, the page looks as it does for Mangrove.
    private var sources: Set<Review.Source> {
        var out: Set<Review.Source> = []
        if model.settings.reviewsOnMangrove, model.community.reviewer != nil { out.insert(.mangrove) }
        if model.settings.reviewsOnCartes, model.community.handle != nil { out.insert(.cartes) }
        return out
    }

    private var hasText: Bool { !text.allSatisfy(\.isWhitespace) }
    private var longest: Int { sources.map(\.longest).min() ?? 1000 }
    private var isTooLong: Bool { text.unicodeScalars.count > longest }
    private var canPost: Bool {
        !isPosting && !isTooLong && !sources.isEmpty && (!sources.contains(.mangrove) || stars > 0 || hasText) && (!sources.contains(.cartes) || hasText)
    }

    private var note: String {
        if isTooLong { return "Too long. \(longest) characters fit." }
        let licenses = [sources.contains(.mangrove) ? "CC BY 4.0" : nil, sources.contains(.cartes) ? "the Open Database License" : nil].compactMap { $0 }
        return licenses.isEmpty ? "Anyone can read and reuse your review." : "Anyone can read and reuse your review, under \(licenses.formatted(.list(type: .and)))."
    }

    private var starButtons: some View {
        HStack(spacing: 4) {
            ForEach(1 ... 5, id: \.self) { n in
                // A second tap takes the only star away again
                Button { stars = stars == n && n == 1 ? 0 : n } label: { Image(systemName: "star.fill").font(.system(size: 30)).foregroundStyle(n <= stars ? Theme.star : Theme.line).frame(width: 48, height: 48).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(n == 1 ? "1 star" : "\(n) stars")
                    .accessibilityAddTraits(n == stars ? .isSelected : [])
            }
        }
        .padding(.leading, -8)
    }

    private var pictureButtons: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(pictures, id: \.self) { data in
                    if let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFill().frame(width: 68, height: 68).clipShape(.rect(cornerRadius: 12))
                            .accessibilityLabel("Picture")
                            .overlay(alignment: .topTrailing) {
                                Button { pictures.removeAll { $0 == data } } label: { Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.palette).foregroundStyle(.white, Theme.ink).frame(width: 36, height: 36).contentShape(.rect) }
                                    .buttonStyle(.plain).offset(x: 12, y: -12).accessibilityLabel("Remove picture")
                            }
                    }
                }
                if pictures.count < Mangrove.mostPictures {
                    if CameraView.isAvailable {
                        Button(action: openCamera) { tile("camera") }.buttonStyle(.plain).accessibilityLabel("Take a picture")
                    }
                    PhotosPicker(selection: $picked, maxSelectionCount: Mangrove.mostPictures - pictures.count, matching: .images) { tile("photo.badge.plus") }
                        .accessibilityLabel("Add pictures")
                }
            }
            .padding(.top, 10)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    /// Not tied to the main actor, because the label of `PhotosPicker` isn't either.
    private nonisolated func tile(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3).foregroundStyle(Theme.ink).frame(width: 68, height: 68).background(Theme.soft, in: .rect(cornerRadius: 12))
    }

    private func target(_ title: String, _ use: String, _ isOn: Binding<Bool>, _ name: String?, _ which: Account) -> some View {
        VStack(spacing: 0) {
            Line()
            HStack(spacing: 12) {
                Button { if name == nil { account = which } else { isOn.wrappedValue.toggle() } } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isOn.wrappedValue && name != nil ? "checkmark.square.fill" : "square").font(.title3).foregroundStyle(isOn.wrappedValue && name != nil ? Theme.ink : Theme.muted)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title)
                            Text(use).font(.footnote).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn.wrappedValue && name != nil ? .isSelected : [])
                Button(name ?? (which == .mangrove ? "Create an account" : "Sign in")) { account = which }
                    .buttonStyle(.plain).font(.subheadline).underline().lineLimit(1).foregroundStyle(Theme.transit).frame(minHeight: 44)
            }
            .padding(.vertical, 6)
        }
    }

    private func add(_ items: [PhotosPickerItem]) {
        picked = []
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) { add(await Pictures.reduced(data)) } else { add(nil) }
            }
        }
    }

    private func add(_ small: Data?) {
        guard let small else { model.say("A picture couldn’t be read"); return }
        if !pictures.contains(small), pictures.count < Mangrove.mostPictures { pictures.append(small) }
    }

    private func openCamera() {
        Task {
            // The system asks the person once. After a no, its camera would only be black
            if await AVCaptureDevice.requestAccess(for: .video) { showsCamera = true } else {
                model.say("The camera is off for Wayfinder", button: "Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            }
        }
    }

    private func post() {
        isPosting = true
        let before = model.community.rejected.count
        Task {
            let isOut = await model.community.post(text, stars: stars == 0 ? nil : stars, pictures: pictures, about: place, to: sources)
            model.back()
            model.say(model.community.rejected.count > before ? "Not accepted. Your account says why." : isOut ? "Review posted" : "Saved, sends when online")
        }
    }
}

/// The system's camera, for one picture. It doesn't go into the person's photos.
private struct CameraView: UIViewControllerRepresentable {
    /// Gets nil when the person took none.
    let done: (UIImage?) -> Void

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let done: (UIImage?) -> Void

        init(done: @escaping (UIImage?) -> Void) { self.done = done }

        func imagePickerController(_ camera: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { done(info[.originalImage] as? UIImage) }
        func imagePickerControllerDidCancel(_ camera: UIImagePickerController) { done(nil) }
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
                Text("Sign in with your handle to post reviews on cartes.app. A Bluesky account works.").font(.subheadline).textCase(nil).foregroundStyle(Theme.muted).padding(.bottom, 8)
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
                OwnReviews(source: .cartes)
                RejectedSection()
                Section { Button("Sign out") { isAsking = true }.foregroundStyle(Theme.red) }
            }
            .foregroundStyle(Theme.ink)
            .navigationTitle("AT Protocol")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Sign out?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await model.community.signOut() } }
            } message: { if model.community.ownReviews.contains(where: { $0.source == .cartes && model.community.isWaiting($0) }) { Text("Reviews that haven’t been sent will be deleted.") } }
            .task { await model.community.readOwn() }
        } else { SignInView() }
    }
}

private struct OwnReviews: View {
    @Environment(AppModel.self) private var model
    let source: Review.Source

    var body: some View {
        let all = model.community.ownReviews.filter { $0.source == source }
        Section("Your reviews") {
            if all.isEmpty { Text("None yet").foregroundStyle(Theme.muted) }
            ForEach(all, id: \.self) { r in
                LabeledContent {
                    Text(model.community.isWaiting(r) ? "Waiting to send" : r.date.formatted(date: .abbreviated, time: .omitted))
                } label: {
                    Text(model.name(of: r))
                    if !r.text.isEmpty { Text(r.text).lineLimit(2) }
                }
            }
        }
    }
}

/// The Mangrove account.
struct ReviewerView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var key = ""
    @State private var problem = ""
    @State private var copy: String?
    @State private var asksForKey = false
    @State private var isPicking = false
    @State private var isAsking = false
    @State private var isBusy = false

    var body: some View {
        List {
            if let reviewer = model.community.reviewer { account(reviewer) } else { choices }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle("Mangrove")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.community.reviewer) {
            name = model.community.reviewer ?? ""
            copy = await model.community.reviewerKey()
        }
        .task { await model.community.readOwn() }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.json, .plainText]) { result in
            guard let url = try? result.get() else { return }
            let isOurs = url.startAccessingSecurityScopedResource()
            defer { if isOurs { url.stopAccessingSecurityScopedResource() } }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { problem = "This file can’t be read."; return }
            use(text)
        }
        .confirmationDialog("Sign out?", isPresented: $isAsking, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await model.community.signOutReviewer() } }
        } message: { Text("This removes the key from all your devices with iCloud Keychain. Without a copy of it, you can’t delete your reviews any more.") }
    }

    @ViewBuilder private var choices: some View {
        Section {
            TextField("Optional", text: $name).textContentType(.nickname).accessibilityLabel("Name on your reviews")
            Button("Create an account") {
                Task { if !(await model.community.createReviewer(String(name.prefix(Mangrove.longestName)))) { problem = "The account’s key can’t be kept on this device." } }
            }
            .foregroundStyle(Theme.transit)
        } header: {
            VStack(alignment: .leading, spacing: 14) {
                Text("Post reviews with stars and pictures. No email address or password needed.").font(.subheadline).foregroundStyle(Theme.muted)
                Text("Name on your reviews").font(.subheadline.weight(.semibold))
            }
            .textCase(nil).padding(.bottom, 4)
        } footer: { if !problem.isEmpty { Text(problem).foregroundStyle(Theme.red) } }
        Section {
            if asksForKey {
                SecureField("Password from mangrove.reviews", text: $key).autocorrectionDisabled().textInputAutocapitalization(.never).textContentType(.password)
                Button { use(key) } label: { HStack { Text("Use it"); if isBusy { Spacer(); ProgressView() } } }.foregroundStyle(Theme.transit).disabled(key.isEmpty || isBusy)
                Button("Choose a file") { isPicking = true }.foregroundStyle(Theme.transit).disabled(isBusy)
            } else { Button("Use the account I have") { asksForKey = true }.foregroundStyle(Theme.transit) }
        }
    }

    @ViewBuilder private func account(_ reviewer: String) -> some View {
        Section {
            TextField("No name", text: $name).submitLabel(.done).onSubmit { Task { await model.community.renameReviewer(String(name.prefix(Mangrove.longestName))) } }
        } header: { Text("Name on your next reviews") }
        OwnReviews(source: .mangrove)
        RejectedSection()
        Section {
            if let copy { ShareLink("Save a copy of your key", item: KeyFile(text: copy), preview: SharePreview("Mangrove key")).labelStyle(.titleOnly).foregroundStyle(Theme.transit) }
        } footer: { Text("Your account is a key, which iCloud Keychain keeps for you. Use the copy to sign in on mangrove.reviews or in another app. Whoever has it can post and delete in your name.") }
        Section { Button("Sign out") { isAsking = true }.foregroundStyle(Theme.red) }
    }

    private func use(_ text: String) {
        isBusy = true
        Task {
            problem = await model.community.useReviewer(key: text) ?? ""
            (isBusy, key) = (false, "")
        }
    }
}

private struct KeyFile: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { Data($0.text.utf8) }.suggestedFileName("Mangrove key.json")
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
                    Button("Continue in browser") { Task { problem = await model.community.signInToMap() ?? "" } }.foregroundStyle(Theme.transit)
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
