import SwiftUI
import Kingfisher

struct SettingsView: View {
    /// Navigates to the Help page in the content area (provided by RootView).
    var onShowHelp: () -> Void = {}
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var creds: Credentials
    @EnvironmentObject var user: UserStore
    @ObservedObject private var eq = Equalizer.shared
    @State private var albumCount = 0
    @State private var songCount = 0
    @State private var playlistCount = 0
    @State private var username = ""
    @State private var password = ""
    @State private var checking = false
    @State private var result: SignInResult?
    @State private var cacheText = "Calculating…"
    @State private var audioCacheText = "Calculating…"
    @State private var downloadsText = "Calculating…"
    @State private var imageCacheBytes: Int64 = 0   // raw size; trash shown only when > 0
    @State private var audioCacheBytes: Int64 = 0
    @State private var downloadsBytes: Int64 = 0
    @State private var showWhyNotEvil = false
    @State private var showFoundersRant = false
    @AppStorage(AppAppearance.key) private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage("audio.cache.enabled") private var audioCacheEnabled = true
    @AppStorage("crossfade.enabled") private var crossfadeEnabled = true
    @AppStorage("crossfade.duration") private var crossfadeDuration = 6.0
    @AppStorage(StreamQuality.defaultsKey) private var streamQualityRaw = StreamQuality.normal.rawValue
    @AppStorage("download.album.format") private var dlAlbumFormat = "vbr"
    @AppStorage("download.song.format") private var dlSongFormat = "mp3"
    private let albumDownloadFormats: [(String, String)] = [("vbr", "MP3 — high quality VBR (~88MB)"), ("mp3", "MP3 — 128k (smaller)"), ("aac", "AAC — for iTunes / iPod"), ("alac", "ALAC — Apple Lossless"), ("flac", "FLAC — lossless, open"), ("ogg", "OGG — high quality, open"), ("wav", "WAV — lossless, exact copy")]
    private let songDownloadFormats: [(String, String)] = [("mp3", "MP3 — high quality"), ("ogg", "OGG"), ("flac", "FLAC — lossless"), ("wav", "WAV — lossless")]

    enum SignInResult { case success, failure(String) }

    private var favoritesCount: Int {
        user.favoriteSongIDs.count + user.favoriteAlbumIDs.count + user.favoriteArtistIDs.count
    }
    private var dislikedCount: Int {
        user.dislikedSongIDs.count + user.dislikedAlbumIDs.count
            + user.dislikedArtistIDs.count + user.dislikedGenreIDs.count
    }

    private func refreshCounts() {
        albumCount = model.catalog?.albumCount() ?? 0
        songCount = model.catalog?.songCount() ?? 0
        playlistCount = user.playlists().count
    }

    var body: some View {
        Form {
            Section("Magnatune Membership") {
                if creds.isMember {
                    Label("Signed in as \(creds.username)", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Button("Sign Out", role: .destructive) {
                        creds.clear(); username = ""; password = ""; result = nil
                    }
                    Text("Tracks stream without the voice overlay.")
                        .font(.caption).foregroundStyle(.secondary)
                    Link("Your membership, licence & billing →", destination: URL(string: "https://magnatune.com/member/account")!)
                } else {
                    if let notice = creds.membershipNotice {
                        Label(notice, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("Password", text: $password)
                    Button {
                        signIn()
                    } label: {
                        HStack {
                            Text("Sign In & Verify")
                            if checking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(username.isEmpty || password.isEmpty || checking)

                    switch result {
                    case .success:
                        Label("Credentials verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failure(let message):
                        Label(message, systemImage: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                    case nil:
                        Text("Log in to stream tracks without the voice overlay.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(spacing: 6) {
                        Link(destination: URL(string: "https://magnatune.com/member/signup")!) {
                            Text("Become a member")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle)
                        .controlSize(.large)
                        .tint(.accentColor)
                        Text("$10 a month, $99 a year, or $299 for life.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
            }

            groupDivider

            Section {
                Toggle("Crossfade between songs", isOn: $crossfadeEnabled)
                if crossfadeEnabled {
                    HStack(spacing: 12) {
                        Text("Duration")
                        Slider(value: $crossfadeDuration, in: 1...10, step: 1)
                        Text("\(Int(crossfadeDuration))s")
                            .monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                }
            } header: { Text("Playback") } footer: {
                Text("Smoothly fades the end of each track into the next, over the chosen duration (1–10 seconds).")
            }

            groupDivider

            Section {
                NavLink(value: EqualizerRef()) {
                    HStack {
                        Text("Equalizer").foregroundStyle(Color.primary)
                        Spacer(minLength: 12)
                        Text(eq.label).foregroundStyle(.secondary)
                        if #available(iOS 16.0, *) {   // iOS 15's NavigationLink draws its own chevron
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
            } header: { Text("Sound") } footer: {
                Text("Boost or cut bass, mids and treble, with presets and your own saved settings.")
            }

            groupDivider

            Section {
                Picker("Theme", selection: $appearanceRaw) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
            } header: { Text("Appearance") } footer: {
                Text("“System” follows your device’s Light/Dark setting. Choose Light or Dark to override it.")
            }

            groupDivider

            Section {
                if creds.isMember {
                    Picker("Audio quality", selection: $streamQualityRaw) {
                        ForEach(StreamQuality.allCases) { q in
                            Text("\(q.label) — \(q.detail)").tag(q.rawValue)
                        }
                    }
                }
                Toggle("Cache streamed music on device", isOn: $audioCacheEnabled)
            } header: { Text("Streaming") } footer: {
                Text(creds.isMember
                     ? "Members stream Opus — Normal (96 kbps) or High (192 kbps) — with automatic AAC fallback. When caching is on, tracks you play are saved so they don't re-download next time (and the next track is prefetched to remove gaps). Up to 1 GB."
                     : "Tracks stream as AAC (.m4a). When caching is on, tracks you play are saved so they don't re-download next time (and the next track is prefetched to remove gaps). Up to 1 GB.")
            }

            groupDivider

            if creds.isMember {
                Section {
                    Picker("Album", selection: $dlAlbumFormat) {
                        ForEach(albumDownloadFormats, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Picker("Songs", selection: $dlSongFormat) {
                        ForEach(songDownloadFormats, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } header: { Text("Download formats") } footer: {
                    Text("The format used when you tap the download button on an album or a single song. Downloads open in your browser.")
                }

                groupDivider
            }

            Section {
                Toggle("Auto-download favorites", isOn: Binding(
                    get: { model.autoDownloadFavorites },
                    set: { model.setAutoDownloadFavorites($0); refreshCacheSize() }))
                LabeledRow("Downloaded music") {
                    HStack(spacing: 12) {
                        Text(downloadsText).foregroundStyle(.secondary)
                        if downloadsBytes > 0 {
                            Button(role: .destructive) {
                                DownloadStore.shared.clear()
                                model.refreshDownloadedSets()
                                refreshCacheSize()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            } header: { Text("Downloads") } footer: {
                Text(creds.isMember
                     ? "Automatically downloads every song, album, and artist you favorite so they're available offline — no extra steps. When you're offline, the app shows only your downloaded music."
                     : "Requires a Magnatune membership. Sign in above to download your favorites for offline listening.")
            }

            groupDivider

            Section {
                Toggle("Share & control on local network", isOn: Binding(
                    get: { model.peerSharingEnabled },
                    set: { model.setPeerSharingEnabled($0) }))
                if model.peerSharingEnabled && !model.localNetworkGranted {
                    Button { model.requestLocalNetworkAccess() } label: {
                        Label("Requires device permission", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if model.peerSharingEnabled {
                    Toggle("Auto-stop other music", isOn: Binding(
                        get: { model.autoStopOtherMusic },
                        set: { model.setAutoStopOtherMusic($0) }))
                }
            } header: { Text("Local Network") } footer: {
                Text("Lets this app see other Magnatune apps on your Wi-Fi. When you're not playing here, the player shows what's playing on another device and its buttons control it. Auto-stop other music pauses other Magnatune apps when you start playing here (both devices must have it on).")
            }

            groupDivider

            StereoPairSection(pair: model.stereoPair, audio: model.audio, peers: model.peerService,
                              sharingOn: model.peerSharingEnabled)

            groupDivider

            Section {
                Toggle("Hide things I dislike", isOn: Binding(
                    get: { model.hideDislikes },
                    set: { model.setHideDislikes($0) }))
            } header: { Text("Dislikes") } footer: {
                Text("Tap the broken-heart icon next to the heart on any song, album, or artist to dislike it. While this is on, disliked things are hidden everywhere. Turn it off to see them again and tap the broken-heart icon to un-dislike.")
            }

            groupDivider

            Section {
                if !model.catalogReady {
                    LabeledRow("Status", value: "Loading…")
                } else if model.isRefreshing {
                    LabeledRow("Status") {
                        HStack(spacing: 8) {
                            Text("Updating…").foregroundStyle(.secondary)
                            ProgressView().controlSize(.small)
                        }
                    }
                } else {
                    LabeledRow("Music catalog", value: "\(albumCount.formatted()) albums · \(songCount.formatted()) songs")
                }
            } header: { Text("Catalog") } footer: {
                Text("Kept up to date automatically — new catalog versions from magnatune.com download in the background.")
            }

            groupDivider

            Section {
                LabeledRow("On this device", value:
                    "\(favoritesCount) favorites · \(playlistCount) playlists · \(dislikedCount) disliked")
            } header: { Text("Library") } footer: {
                Text("Your favorites, playlists, and dislikes are stored on this device.")
            }

            groupDivider

            Section {
                LabeledRow("Cached art & photos") {
                    HStack(spacing: 12) {
                        Text(cacheText).foregroundStyle(.secondary)
                        if imageCacheBytes > 0 {
                            Button(role: .destructive) {
                                KingfisherManager.shared.cache.clearMemoryCache()
                                KingfisherManager.shared.cache.clearDiskCache { refreshCacheSize() }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                LabeledRow("Cached music") {
                    HStack(spacing: 12) {
                        Text(audioCacheText).foregroundStyle(.secondary)
                        if audioCacheBytes > 0 {
                            Button(role: .destructive) {
                                AudioCache.shared.clear(); refreshCacheSize()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            } header: { Text("Storage") } footer: {
                Text("Album art, artist photos, and played tracks are stored on this device so they don't reload over the network.")
            }

            groupDivider

            Section {
                Link("Magnatune for Mac", destination: URL(string: "https://github.com/johnbuckman/magnatune-app/releases")!)
                Link("Magnatune for Android", destination: URL(string: "https://github.com/johnbuckman/magnatune-android/releases")!)
            } header: { Text("Apps") } footer: {
                Text("Magnatune also has native players for Mac and Android, published on GitHub releases.")
            }

            groupDivider

            Section("About") {
                LabeledRow("App", value: "Magnatune Player \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                Text("Music © the artists, licensed Creative Commons BY-NC-SA for non-commercial use; commercial use with the Magnatune Project Licence.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Why we are not evil") { showWhyNotEvil = true }
                Button("Founder's Rant") { showFoundersRant = true }
                Link("FAQ", destination: URL(string: "https://magnatune.com/info/faq")!)
                Link("Magnatune Project Licence", destination: URL(string: "https://magnatune.com/info/licensing")!)
                Link("Creative Commons", destination: URL(string: "https://magnatune.com/info/cc_licensed")!)
                Link("Give away our music", destination: URL(string: "https://magnatune.com/info/give")!)
                Link("Podcast our music", destination: URL(string: "https://magnatune.com/info/podcast")!)
                Link("Gift cards", destination: URL(string: "https://magnatune.com/buy/gift_cards")!)
                Link("Terms of use", destination: URL(string: "https://magnatune.com/terms_of_use")!)
                Link("APIs, RSS & XML", destination: URL(string: "https://magnatune.com/info/api")!)
                Link("For musicians", destination: URL(string: "https://magnatune.com/info/terms")!)
                Link("Contact Magnatune", destination: URL(string: "https://magnatune.com/info/contact")!)
                Button {
                    onShowHelp()
                } label: {
                    Label("App Help", systemImage: "questionmark.circle")
                }
            }
        }
        .groupedFormCompat()
        .navigationTitle("Settings")
        .onAppear { username = creds.username; refreshCacheSize(); model.refreshLocalNetworkStatus(); refreshCounts() }
        .onChange(of: model.catalogReady) { _ in refreshCounts() }
        .task { await model.checkCatalogUpdate() }
        .overlay {
            if showWhyNotEvil {
                InfoOverlay(title: "Why we are not evil", onClose: { showWhyNotEvil = false }) {
                    Text("Why Magnatune is not evil").font(.title3.bold())
                    ForEach(whyNotEvilPoints, id: \.self) { point in
                        HStack(alignment: .top, spacing: 8) {
                            Text("•").bold()
                            Text(point)
                        }
                    }
                }
            }
        }
        .overlay {
            if showFoundersRant {
                InfoOverlay(title: "Founder's Rant", onClose: { showFoundersRant = false }) {
                    Text(foundersRantText)
                }
            }
        }
    }

    /// A thick full-width rule shown between settings groups.
    private var groupDivider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.55))
            .frame(height: 3)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }

    private func refreshCacheSize() {
        KingfisherManager.shared.cache.calculateDiskStorageSize { result in
            switch result {
            case .success(let bytes):
                imageCacheBytes = Int64(bytes)
                cacheText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            case .failure:
                imageCacheBytes = 0
                cacheText = "—"
            }
        }
        let bytes = AudioCache.shared.totalSize()
        audioCacheBytes = bytes
        audioCacheText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let dl = DownloadStore.shared.totalSize()
        let n = DownloadStore.shared.count()
        downloadsBytes = dl
        downloadsText = n == 0 ? "None" : "\(ByteCountFormatter.string(fromByteCount: dl, countStyle: .file)) · \(n) tracks"
    }

    private func signIn() {
        checking = true
        result = nil
        Task {
            let status = await Credentials.verify(username: username, password: password)
            await MainActor.run {
                checking = false
                switch status {
                case .member:
                    creds.save(username: username, password: password)
                    result = .success
                case .notMember(_, let error):
                    result = .failure(error ?? "Login failed — check your username and password")
                case .unreachable:
                    result = .failure("Can't reach magnatune.com — check your connection.")
                }
            }
        }
    }
}

// MARK: - Info page content (from magnatune.com/info/whynotevil and /info/why)

let whyNotEvilPoints: [String] = [
    "Fantastic music: we work with artists directly, not with record labels, and all our music is hand-picked. On average, we accept 3% of submissions.",
    "Perfect audio quality: our music is available in both lossless and smaller-size \"lossy\" formats.",
    "Many audio formats: albums download as WAV, super-high-quality VBR MP3, AAC, Apple Lossless (ALAC), and open-source-friendly FLAC, OGG and OPUS.",
    "Listen to everything: listen to every album in full, free. Free streams have a short spoken voice every 30 seconds; members hear the music without it.",
    "Download everything: members can download anything from our entire catalog, no limits.",
    "Musicians get paid: when you buy an album for $8, 100% goes straight to the musician. Magnatune keeps nothing.",
    "Make things with our music: members can use our music in their own projects under the Magnatune Project Licence.",
    "Give to your friends: we encourage you to give 3 copies of any music from your membership to your friends.",
    "Creative Commons: all our music is licensed Creative Commons BY-NC-SA for non-commercial sharing and reuse.",
    "Remix friendly: tons of our music, acapellas and samples are available for remixing at CC Mixter.",
    "100% legal: Magnatune is completely legal all over the world.",
    "Artists direct: we sign contracts directly with musicians — no middlemen in the way of the artist's royalties.",
    "Podcast-legal: non-commercial podcasters can use our music for free.",
    "No major labels: we have nothing to do with major labels, their lawyers or the RIAA.",
    "Supports Open Source: we financially support open source projects such as Amarok and Rhythmbox.",
    "No DRM: no copy protection, so you can do what you like with your music.",
]

let foundersRantText = """
by John Buckman, founder/owner

Magnatune was born out of some observations I'd gathered about the music industry, along with personal experiences from my wife releasing her CD on an Indie record label.

Personal experience:

When my wife was signed to an Indie record label, we were really excited. In the end, she sold close to 1000 CDs, lost all rights to her music for 8 years (even though the CD had been out of print for several years), and earned a little over $100 in royalties (no one is really sure), some of which was paid to her as CD copies of her own CD which she then gave away for promotion.

The record label that signed her wasn't evil: they were one of the good guys, and gave her a 70/30 split of the profits (of which there were few). The label got screwed at every turn: distributors refused to carry their CDs unless they spent thousands on useless print ads, or they didn't pay for the CDs sold, etc. In general, all forces colluded to prevent this small, progressive label from succeeding.

She was one of the lucky ones. We knew several musicians, signed to various labels, who were also frustrated, who received no money ever and who lost the rights to their music forever.

Industry observations:

Radio is boring: everyone I know is into interesting music, yet good music is rarely played on the air. I'm into everything from Ambient, Industrial, Goth and Metal to Renaissance, Baroque, Tango, Indian Classical and New Age — and so are many of my friends. Yet these genres are barely visible in record stores, and totally absent from the airwaves.

CDs cost too much, and artists only get 20 cents to a dollar for each CD sold — if they're lucky. And most CDs quickly go out of print.

Online sales often cost the artist 50% of their already-pathetic royalty (due to a common record-contract provision). International sales and mark-downs often net the artist no royalties.

Record labels lock their artists into legal agreements that hold them for a decade or more. If it's not working out, labels don't print the band's recordings but nonetheless keep them locked into the contract. Even hugely successful artists often end up owing their record label money.

Peer-to-peer software has proven there's a huge, continuing demand for music, and people want to share it. Clearly there's a huge public demand for Open Music.

Using the Internet to listen to music is usually tedious: too many ads, too many clicks, and the sound quality is usually bad. A well-run Internet radio station solves that, but the entrenched record industry wants to kill that too, using extremely high fees as the weapon.

My solution:

I thought: why not make a record label that has a clue? One that helps artists get exposure, make at least as much money as they would with traditional labels, and helps them get fans and concerts.

Magnatune is my project. The goal is to find a way to run a record label in the Internet reality: file trading, Internet radio, musicians' rights, the whole nine yards.

If you think Magnatune is a worthy goal, please support it. There are powerful forces who want it to fail, so I need your help if this is going to work.

Magnatune was founded in April 2003, and is located in the People's Republic of Berkeley, California.
"""

// MARK: - In-app help (what Magnatune is, how the player works, every feature)

/// One block of help content — either a paragraph or a bulleted point.
/// Bullet/paragraph text accepts simple markdown (e.g. **bold**).
enum HelpBlock {
    case text(String)
    case bullet(String)
}

struct HelpSection: Identifiable {
    let id = UUID()
    let title: String
    let blocks: [HelpBlock]
}

/// Navigation target for the Help page. Help is a pushed destination (not a top-level
/// section) so it gets the native ‹ Back chevron and joins the browser-style history.
struct HelpRef: Hashable, Codable {}

/// The Help page, pushed onto the nav stack from the sidebar mascot or Settings → "App
/// Help". Bolded section names in the text are tappable links that jump to that section
/// (see linkifyHelp); tapping one switches sections through the router.
struct HelpView: View {
    @EnvironmentObject private var router: NavRouter

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ForEach(helpSections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.title).font(.title2.bold())
                        ForEach(section.blocks.indices, id: \.self) { i in
                            blockView(section.blocks[i])
                        }
                    }
                }
            }
            .frame(maxWidth: 820, alignment: .leading)   // comfortable reading measure
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Help")
        .navigationBarTitleDisplayMode(.inline)
        .navBar(hidden: false)   // show the native ‹ Back chevron (root hides the bar)
        // Intercept the in-text "mag:<section>" links and navigate instead of opening a URL.
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "mag" {
                if let item = SidebarItem(rawValue: String(url.absoluteString.dropFirst(4))) {
                    router.go(toSection: item.rawValue, updateSection: true)
                }
                return .handled
            }
            return .systemAction
        })
    }

    @ViewBuilder private func blockView(_ block: HelpBlock) -> some View {
        switch block {
        case .text(let s):
            Text(.init(linkifyHelp(s)))
                .font(.system(size: 18))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let s):
            HStack(alignment: .top, spacing: 10) {
                Text("•").font(.system(size: 18)).bold()
                Text(.init(linkifyHelp(s)))
                    .font(.system(size: 18))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Bolded words that name a navigable section → which section they open.
/// (.playlists is titled "Featured"; .myPlaylists is titled "Playlists".)
private let helpLinkMap: [String: SidebarItem] = [
    "Popular": .popular, "Artists": .artists, "Albums": .albums, "Songs": .songs,
    "Genres": .genres, "Tags": .tags, "Featured": .playlists, "Search": .search,
    "Favorites": .favorites, "Playlists": .myPlaylists, "Settings": .settings,
]

/// Turn `**Section**` into a markdown link `[Section](mag:rawValue)` so it's tappable;
/// other `**bold**` terms (Play, Shuffle, AirPlay, …) are left as plain bold.
private func linkifyHelp(_ s: String) -> String {
    var out = s
    for (word, item) in helpLinkMap {
        out = out.replacingOccurrences(of: "**\(word)**", with: "[\(word)](mag:\(item.rawValue))")
    }
    return out
}

let helpSections: [HelpSection] = [
    HelpSection(title: "Welcome to Magnatune", blocks: [
        .text("Magnatune is an independent record label founded in 2003 on a simple idea: be fair to musicians and fair to listeners. Our motto is \u{201C}we are not evil.\u{201D}"),
        .text("Every album is hand-picked — we accept about 3% of submissions — and you can listen to everything in full, for free. When you buy an album, 100% of the money goes straight to the musician. All the music is Creative Commons licensed, with no copy protection (DRM)."),
        .text("This app streams Magnatune's entire catalog: hundreds of artists across classical, jazz, electronica, rock, ambient, world and more."),
    ]),
    HelpSection(title: "Finding your way around", blocks: [
        .text("On a Mac or iPad the sections live in the sidebar on the left. On iPhone they're split between a bar at the top (for browsing) and a bar at the bottom."),
        .bullet("**Popular** — the most-loved albums, grouped by genre."),
        .bullet("**Artists**, **Albums**, **Songs** — browse the whole catalog."),
        .bullet("**Genres** — pick a style, then drill into its artists and albums."),
        .bullet("**Tags** — albums grouped by mood and theme (\u{201C}Tagged as\u{2026}\u{201D})."),
        .bullet("**Featured** — playlists hand-curated by Magnatune."),
        .bullet("**Search** — find any artist, album or song by name."),
        .bullet("**Favorites**, **Playlists**, **Settings** — your own music and options."),
    ]),
    HelpSection(title: "Browsing music", blocks: [
        .text("Tap any artist, album or genre to open it. Album pages list every track; artist pages list their albums."),
        .bullet("Tap album art or an artist photo to see it full-screen — pinch to zoom."),
        .bullet("At the bottom of an album or artist page you'll find **\u{201C}You might also like\u{201D}** — related music chosen for you."),
        .bullet("Genre and tag chips on a detail page are tappable, taking you to everything in that genre or tag."),
    ]),
    HelpSection(title: "Playing music", blocks: [
        .text("Tap a song to play it. The **Play** button on an album or artist plays the whole thing; turn on **Shuffle** to mix up the order."),
        .text("The mini-player sits at the bottom (Mac/iPad) or above the tab bar (iPhone). Tap it to open the full **Now Playing** screen — there you can tap the art, song or album to jump to that album, or the artist name to open the artist."),
        .bullet("**Play / Pause**, **Previous**, **Next** — the usual transport controls."),
        .bullet("**Shuffle** plays the queue in random order. **Repeat** loops the queue forever once it reaches the end."),
        .bullet("Drag the progress bar to skip to any point in a track."),
        .bullet("**Volume** — a slider on Mac/iPad, or the speaker button on iPhone."),
        .bullet("**Crossfade** smoothly fades each track into the next. Turn it on or off, and set its length, in **Settings**."),
        .bullet("**AirPlay** — tap the AirPlay button (the output pill next to the volume control) to play through AirPlay speakers, a HomePod, an Apple TV, or any AirPlay-compatible device on your network. The pill shows the current output and highlights when you're playing to an external device."),
        .bullet("Playback also works from the lock screen, Control Center and your keyboard's media keys, and keeps going in the background."),
    ]),
    HelpSection(title: "Favorites & dislikes", blocks: [
        .text("Use the heart and broken-heart icons that appear next to every song, album and artist."),
        .bullet("**Heart** — add to your Favorites. Everything you favorite lives under **Favorites**."),
        .bullet("**Broken heart** — mark something you'd rather not see. With **Hide things I dislike** on (**Settings**), disliked music disappears everywhere; turn it off to bring it back."),
    ]),
    HelpSection(title: "Your playlists", blocks: [
        .text("Build your own playlists under **Playlists**."),
        .bullet("Tap the **add-to-playlist** button next to any heart to add a song, a whole album, or an artist's entire catalog — or to create a new playlist on the spot."),
        .bullet("Inside a playlist you can reorder tracks, remove them, or delete the playlist."),
    ]),
    HelpSection(title: "Membership & sound quality", blocks: [
        .text("You can listen to everything for free. Free streams have a short spoken voice overlaid on the music every 30 seconds."),
        .text("A Magnatune membership ($10 a month, $99 a year or $299 for life) removes the voice overlay, unlocks higher-quality audio, and lets you download any album. Join or sign in under **Settings** → Magnatune Membership."),
        .text("You can also buy any single album for $8: 100% of your payment goes to the musician."),
        .text("Make things with our music: members can use it in their own projects (videos, podcasts, games, client work) under the Magnatune Project Licence."),
        .bullet("Members can choose **Normal** or **High** Opus quality in **Settings**."),
    ]),
    HelpSection(title: "Offline listening", blocks: [
        .text("Members can keep music on the device to play without a connection."),
        .bullet("**Auto-download favorites** (**Settings**) saves every song, album and artist you favorite, automatically. When you're offline, the app shows just your downloaded music."),
        .bullet("Tracks you play are also cached automatically so they don't re-download. See and clear storage under **Settings** → Storage."),
        .bullet("The download buttons on albums and songs (members only) save music in your chosen format via your browser."),
    ]),
    HelpSection(title: "Listening across your devices", blocks: [
        .text("If you run Magnatune on more than one device on the same Wi-Fi, they can see each other."),
        .bullet("With **Share & control on local network** on, when you're not playing here the player shows what's playing on another device — and its buttons control that device."),
        .bullet("**Auto-stop other music** pauses your other Magnatune apps when you start playing here (both devices need it on)."),
    ]),
    HelpSection(title: "Settings & storage", blocks: [
        .text("Everything above is configurable under **Settings**: membership, playback, audio quality, downloads, local network, dislikes and storage. The catalog updates itself automatically in the background."),
        .text("Tap **Why we are not evil** or **Founder's Rant** in **Settings** to learn more about what Magnatune stands for."),
        .text("Enjoy the music — and thanks for supporting independent artists."),
    ]),
]


/// Settings → Stereo speakers: this device's channel, and pairing with another device on
/// the local network so one plays left and the other right (see StereoPair.swift).
struct StereoPairSection: View {
    @ObservedObject var pair: StereoPair
    @ObservedObject var audio: AudioPlayer
    @ObservedObject var peers: PeerService
    let sharingOn: Bool

    var body: some View {
        Section {
            if let id = pair.partnerID {
                let name = peers.peers.first(where: { $0.id == id })?.name ?? "other device"
                LabeledRow("Paired with", value: name)
                LabeledRow("This device plays", value: pair.myChannel == .left ? "Left" : "Right")
                LabeledRow("Sync", value: pair.clockReady
                           ? String(format: "%.1f ms off · link %.0f ms", audio.stereoDriftMs, pair.bestRTTms)
                           : "Measuring…")
                Button("Stop stereo pair", role: .destructive) { pair.unpair() }
            } else {
                Picker("Speaker channel", selection: $audio.soloChannelMode) {
                    ForEach(ChannelMode.allCases) { Text($0.label).tag($0) }
                }
                if sharingOn {
                    if peers.peers.isEmpty {
                        Text("No other Magnatune devices found on this network.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(peers.peers) { p in
                        Menu {
                            Button("This device = Left, \(p.name) = Right") { pair.requestPair(with: p.id, channel: .left) }
                            Button("This device = Right, \(p.name) = Left") { pair.requestPair(with: p.id, channel: .right) }
                        } label: {
                            Label("Stereo pair with \(p.name)", systemImage: "hifispeaker.2")
                        }
                    }
                }
            }
        } header: { Text("Stereo speakers") } footer: {
            Text(sharingOn
                 ? "Put two devices side by side and pair them: one plays the left channel and the other the right, in sync. Both need this app open on the same Wi-Fi. Speaker channel lets this device play only one side on its own."
                 : "Speaker channel lets this device play only the left or right side. Turn on Share & control on local network to pair two devices as left and right speakers.")
        }
    }
}
