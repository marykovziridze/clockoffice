import AppKit
import SwiftUI
import ClockOfficeCore
import ClockOfficeUI

/// The app's own window (Dock icon, "Open ClockOffice"). The dropdown is for a glance and a quick answer;
/// this is for sitting with the sessions: all of them on the left, one conversation in full on the right with its
/// message box always at hand, and room to drag files in.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    let store: Store
    let surface = SurfaceModel(kind: .window)
    private var window: NSWindow?

    init(store: Store) {
        self.store = store
        super.init()
    }

    /// The largest the window gets.
    static let largest = NSSize(width: 1440, height: 1000)

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "ClockOffice"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 760, height: 480)
            // No full screen, and no larger than this: a conversation spread over a whole screen scrolled with a lag
            // and left its column stranded in the middle (Mary, 2026-12-09). The green button zooms up to this size.
            w.maxSize = Self.largest
            w.collectionBehavior = [.fullScreenNone]
            // First time: a comfortable size in the middle of the screen. After that: exactly the size and place the user
            // gave it, held to the largest size (a frame saved from a full-screen or larger window). The window never
            // resizes itself otherwise.
            if !w.setFrameUsingName("ClockOfficeWindow") { w.center() }
            if w.frame.width > Self.largest.width || w.frame.height > Self.largest.height {
                w.setContentSize(NSSize(width: min(w.frame.width, Self.largest.width), height: min(w.frame.height, Self.largest.height)))
                w.center()
            }
            w.setFrameAutosaveName("ClockOfficeWindow")
            w.delegate = self
            window = w
        }
        // A minimised window is still open: bringing it back must not reset it or count it twice.
        if window?.isVisible != true && window?.isMiniaturized != true {
            surface.reset()
            let host = WindowHost(rootView: WindowRoot().environment(store).environment(surface).environment(\.windowTakesDrops, true))
            let store = store, surface = surface
            host.store = store
            // The session on show: the one picked, or the one the window shows first.
            host.target = { surface.detail.flatMap { store.session($0)?.id } ?? store.firstForWindow?.id }
            // Without this the content dictates the window's size, and the window jumped whenever a conversation
            // was longer or shorter.
            host.sizingOptions = []
            let frame = window?.frame
            window?.contentView = host
            if let frame { window?.setFrame(frame, display: true) }
            store.watching += 1
        }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    var isKey: Bool { window?.isKeyWindow == true }
    /// ⌘W.
    func close() { window?.performClose(nil) }
    /// Open where the user is: a window on another desktop or behind a full-screen app does not count, so the menu-bar
    /// icon still gives them the dropdown there.
    var isOpen: Bool { window?.isVisible == true && window?.isMiniaturized != true && window?.isOnActiveSpace == true }
    var exists: Bool { window?.isVisible == true || window?.isMiniaturized == true }

    /// Covered, minimised or on another desktop: the dials stop turning until it is seen again.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        surface.hidden = window?.occlusionState.contains(.visible) != true
    }

    /// The green button and a drag stay within the largest size (zoom and tiling filled the whole screen).
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
        let w = min(defaultFrame.width, Self.largest.width), h = min(defaultFrame.height, Self.largest.height)
        return NSRect(x: defaultFrame.midX - w / 2, y: defaultFrame.midY - h / 2, width: w, height: h)
    }
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: min(frameSize.width, Self.largest.width), height: min(frameSize.height, Self.largest.height))
    }

    func windowWillClose(_ notification: Notification) {
        store.watching -= 1
        window?.contentView = nil // nothing animates while the window is closed
    }
}

struct WindowRoot: View {
    @Environment(SurfaceModel.self) private var surface
    var body: some View { Themed { WindowBody() }.environment(\.dialsPaused, surface.hidden) }
}

private struct WindowBody: View {
    static let sidebar: CGFloat = 300
    @Environment(Store.self) private var store
    @Environment(SurfaceModel.self) private var surface
    @Environment(\.theme) private var theme

    /// The last picture of the session on show, kept for the moments it is missing from a read.
    @State private var held: Session?
    @State private var goneSince: Date?

    /// The session the user picked (or the one first shown). A session that is missing from one read is not gone:
    /// its last picture stays up for ten seconds before the window moves on.
    private var shown: Session? {
        if let id = surface.detail {
            if let s = store.session(id) { return s }
            if let held, held.id == id { return held }
        }
        return first
    }

    /// The one that has waited longest, or simply the first.
    private var first: Session? { store.firstForWindow }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(theme.hair).frame(width: 1)
            if let s = shown {
                ConversationPane(session: s).id(s.id)
            } else {
                Text(store.loaded ? "No sessions are running." : "Looking for sessions…")
                    .font(Theme.body).foregroundStyle(theme.sub)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.panel)
        .ignoresSafeArea()
        // The session first shown becomes the selection. Without this the pane re-decided "whichever is first"
        // on every refresh and could switch session under their hands while they typed.
        .onAppear(perform: pin)
        .onChange(of: store.sessions.map(\.id)) { _, _ in pin() }
        .onChange(of: surface.detail) { _, _ in pin() }
    }

    private func pin() {
        guard let id = surface.detail else {
            goneSince = nil
            if let first { held = first; surface.show(first.id) }
            return
        }
        if let s = store.session(id) { held = s; goneSince = nil; return }
        // A session the user closed: nothing to hold on to, on to the next one at once (it stayed for ten
        // seconds with live buttons, as if the close had failed).
        if store.closed.contains(id) {
            goneSince = nil; held = nil
            if let first { held = first; surface.show(first.id) } else { surface.reset() }
            return
        }
        guard let since = goneSince else {
            goneSince = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { pin() }
            return
        }
        if Date().timeIntervalSince(since) >= 10 {
            goneSince = nil; held = nil
            if let first { held = first; surface.show(first.id) } else { surface.reset() }
        }
    }

    /// Every session, one line each: questions first (longest wait on top), then working, then finished.
    private var sidebar: some View {
        // Every session under its folder's name, in a fixed order: a row never moves when its state changes.
        // A question shows by its glowing dial and its pink waiting time, where it stands.
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if !store.staleWindows.isEmpty {
                    ReloadNotice(windows: store.staleWindows)
                        .padding(EdgeInsets(top: 2, leading: 12, bottom: 14, trailing: 12))
                    Rectangle().fill(theme.hair).frame(height: 1).padding(.horizontal, 12).padding(.bottom, 8)
                }
                ForEach(store.folders(store.sessions)) { folder in
                    if store.manyFolders { FolderHeading(name: folder.name, edge: 12) } // 12 row padding; the 26 dial fills its 26 column
                    ForEach(folder.sessions) { s in
                        QuietRow(session: s, sentText: store.sentText(s), sentAt: store.sentAt(s), selected: s.id == shown?.id,
                                 lines: 2, bleed: 8, dialColumn: 26, grouped: true, limited: store.limited(s)) {
                            surface.open(s.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 12)
        }
        .padding(.top, 38) // clear of the window buttons
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The limits sit at the foot of the list, always in view.
            if store.usage != nil {
                VStack(alignment: .leading, spacing: 10) {
                    Rectangle().fill(theme.hair).frame(height: 1)
                    // The same single line as the dropdown's foot. Two lines of different length under each other
                    // ("Session 39% used · resets 22:10" over "Week 7% used · resets Sun 19:00") lined up with
                    // nothing. The week's reset time is in the tooltip.
                    UsageLines()
                }
                // On the dials' left edge (20), and on the same baseline as the foot of the conversation beside it.
                .padding(.horizontal, 20).padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.panel)
            }
        }
        .frame(width: Self.sidebar)
    }
}

/// One conversation in the window: who it is, what was said (scrolling, newest at the bottom), and the message
/// box fixed underneath, as in any messaging app. Everything sits in one reading column, centred in the pane, so
/// a wide or full-screen window does not leave the text stranded on the left.
private struct TalkHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ConversationPane: View {
    /// The reading column: as wide as the window allows up to this, with `gutter` on each side. At the window's
    /// largest (1440, the list taking about 400) it fills the pane; it was 760 with 28 aside, and a wide window left
    /// broad empty bands beside it (Mary's screenshot, 2026-12-09).
    static let column: CGFloat = 920
    static let gutter: CGFloat = 40
    let session: Session
    /// How tall the conversation is now: taller than its room means it scrolls.
    @State private var talk: CGFloat = 0
    /// Whether it is taller than its room. Kept apart from the height and written only when it flips: with the
    /// messages built as they come into view the height changes while scrolling, and each change redrew the pane.
    @State private var tall = false
    /// Scrolled up from the newest words by more than a screenful's part (macOS 15+).
    @State private var away = false
    /// Until when the view follows the conversation down as it grows: a few minutes after the user sent something.
    @State private var following = Date.distantPast
    private static let end = "conversation-end"

    private func toEnd(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.22)) { proxy.scrollTo(Self.end, anchor: .bottom) }
        }
    }
    @Environment(Store.self) private var store
    @Environment(SurfaceModel.self) private var surface
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            column {
                // The link sits on the title's line, not between the title and the state under it.
                HStack(alignment: .firstTextBaseline) {
                    SessionHeader(session: session, folder: false)
                    if store.canShow(session) { LinkButton(store.goLabel(session), key: "O") { store.openWindow(session) } }
                }
            }
            .padding(.top, 30).padding(.bottom, 16)
            Rectangle().fill(theme.hair).frame(height: 1)
            // A short conversation starts at the top; a long one opens at its newest words.
            GeometryReader { area in
                ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        column { ConversationView(session: session, limit: 8, roomy: true, scrolls: tall) }
                            .background(GeometryReader { g in Color.clear.preference(key: TalkHeight.self, value: g.size.height) })
                            .onPreferenceChange(TalkHeight.self) { h in
                                let now = h + 44 > area.size.height
                                if now != tall { tall = now }
                                // Only macOS 14 follows the height itself (see below).
                                if !BottomPinned.native { talk = h }
                            }
                            .padding(.vertical, 22)
                        // The very end, below the padding: going there shows the newest words with their room under
                        // them. (Going to the message itself put it flush with the bottom edge, and the view then
                        // snapped the last 22 points: the lift after sending.)
                        Color.clear.frame(height: 0).id(Self.end)
                    }
                    .frame(minHeight: area.size.height, alignment: .top)
                }
                .defaultScrollAnchor(.bottom)
                // A new message (the user's, Claude's) rises in at the foot while the ones above move up in the same
                // motion, as in common chat apps: the system keeps the foot in place as the content grows (macOS 15+).
                // The app's own way (scroll after the message had appeared) moved the earlier messages up a moment
                // later, out of step.
                .modifier(BottomPinned())
                .modifier(AwayFromEnd(away: $away))
                // Scrolled up a good way: a round arrow over the foot takes the user back to the newest words, as in
                // common chat apps. Gone again once they are back there.
                .overlay(alignment: .bottom) {
                    if away {
                        Button { toEnd(proxy) } label: {
                            Image(systemName: "arrow.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.ink)
                                .frame(width: 34, height: 34)
                                .background(theme.panel, in: Circle())
                                .overlay(Circle().strokeBorder(theme.hair, lineWidth: 1))
                                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                                .contentShape(Circle())
                        }
                        .buttonStyle(PressStyle())
                        .clickable()
                        .help("Scroll to the newest messages")
                        .accessibilityLabel("Scroll to the newest messages")
                        .padding(.bottom, 14)
                        .transition(Motion.reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                    }
                }
                .animation(Motion.quick, value: away)
                // macOS 14 has no such anchor: the old way, one glide after a send and following for a while.
                .onChange(of: store.echo[session.id]?.at) { _, at in
                    guard let at, !BottomPinned.native else { return }
                    following = at.addingTimeInterval(180)
                    toEnd(proxy)
                }
                .onChange(of: talk) { _, _ in if !BottomPinned.native, Date() < following { toEnd(proxy) } }
                }
            }
            Rectangle().fill(theme.hair).frame(height: 1)
            column {
                VStack(alignment: .leading, spacing: 14) {
                    // The message box keeps its place while a message is on its way, dimmed and resting. It used
                    // to go the moment the user sent and come back when the session's record caught up: the
                    // conversation above grew and shrank by the box's height each time, and jumped in one frame
                    // (filmed in the rig, 2026-11-17, T-27).
                    // It now stays as it is, ready for the next message, as in common chat apps: the message leaves it
                    // the moment Return is pressed. (Dimmed and resting, the box took the caret away and gave it back,
                    // a second state change on every send.)
                    AnswerArea(session: session)
                    SessionFooter(session: session)
                }
            }
            .padding(.top, 16).padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A file dropped anywhere on the conversation is attached to the next message (T-32).
        .modifier(DropsAttachments(session: session, radius: 0))

    }

    private func column<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(maxWidth: Self.column, alignment: .leading)
            .padding(.horizontal, Self.gutter)
            .frame(maxWidth: .infinity)
    }
}

/// Keeps a scrolling conversation's foot in place when its content grows, where the system can (macOS 15+).
private struct BottomPinned: ViewModifier {
    static var native: Bool { if #available(macOS 15, *) { true } else { false } }
    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.defaultScrollAnchor(.bottom, for: .sizeChanges) } else { content }
    }
}

/// Tells whether the conversation is scrolled up from its foot by more than 240 points; macOS 14 cannot tell, and
/// the arrow back down never shows there.
private struct AwayFromEnd: ViewModifier {
    @Binding var away: Bool
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onScrollGeometryChange(for: Bool.self) { g in
                g.contentSize.height - (g.contentOffset.y + g.containerSize.height) > 240
            } action: { _, now in if now != away { away = now } }
        } else { content }
    }
}

/// The window takes a dropped file anywhere over it, the AppKit way. Each SwiftUI drop area is a view of its own
/// inside the window's view (seen in the view tree, macOS 27.2: `_PlatformDraggingDestinationView`, one per `.onDrop`),
/// and a drag goes to the innermost view under the pointer that asked for it: over those areas SwiftUI got the drag
/// and this view never did, and where another view lay over an area (the scrolling conversation) the area got
/// nothing. So inside the window SwiftUI's areas are left out (`\.windowTakesDrops`) and every drop comes here.
/// The floating thumbnail of a fresh screenshot came to SwiftUI with a "+" and then with nothing to load (drop
/// note, 2026-12-09); here it is read from the drag itself: a file, a file still to be written (a promise), or a
/// bare picture. What each drag offers and which of the three was taken is written to drop-log.txt.
final class WindowHost<Content: View>: NSHostingView<Content> {
    var store: Store?
    var target: () -> String? = { nil }
    private let incoming = OperationQueue()
    private var noted = -1

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func ready() -> String? {
        guard let store, let id = target(), Attach.accepts(id, store: store) else { return nil }
        return id
    }
    private func light(_ id: String?) { if store?.dropOver != id { store?.dropOver = id } }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Attach.keepFilesOutOfTextEditors()
        let id = ready(); light(id)
        if noted != sender.draggingSequenceNumber {
            noted = sender.draggingSequenceNumber
            Attach.note("window entered \(id == nil ? "(not taken: no session to attach to) " : "")" + Attach.offered(sender.draggingPasteboard))
        }
        return id == nil ? [] : .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let id = ready(); light(id)
        return id == nil ? [] : .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { light(nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { light(nil) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { ready() != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        light(nil)
        guard let store, let id = ready() else { Attach.note("window dropped: not taken, no session to attach to"); return false }
        let board = sender.draggingPasteboard
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let readable = files.filter { FileManager.default.isReadableFile(atPath: $0.path) }
        let promises = (board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
        let picture = Attach.picture(on: board)
        let route = Attach.route(readableFiles: readable.count, promises: promises.count, picture: picture != nil)
        Attach.note("window dropped \(Attach.offered(board)) · files \(files.count), readable \(readable.count), promises \(promises.count), picture \(picture?.count ?? 0) bytes · taken as \(route)")
        for f in files where !readable.contains(f) { Attach.note("  cannot read \(f.path)") }
        switch route {
        case .files:
            // By its own path and name; a file in a temporary place (the screenshot's thumbnail hands over one that
            // is removed afterwards) is copied into the attachments folder first.
            var paths: [String] = []
            for f in readable {
                if Attach.passing(f.path) {
                    if let copy = Attach.keep(f) { paths.append(copy.path); Attach.note("  copied \(f.path)") }
                    else { Attach.note("  could not copy \(f.path)") }
                } else { paths.append(f.path) }
            }
            if paths.isEmpty, let picture { return save(picture, to: id, store: store) }
            store.attach(id, paths: paths)
            return !paths.isEmpty
        case .promises:
            // A file still to be written: received into the attachments folder.
            let dir = Store.supportDirectory.appendingPathComponent("attachments")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for p in promises {
                Attach.note("  promise of \(p.fileTypes.joined(separator: ",")) named \(p.fileNames.joined(separator: ","))")
                p.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: incoming) { url, error in
                    if let error {
                        Attach.note("  promise failed: \(error.localizedDescription)")
                        // The picture itself, when the drag carried it too.
                        if let picture { Task { @MainActor in _ = self.save(picture, to: id, store: store) } }
                        return
                    }
                    Attach.note("  promise kept \(url.path)")
                    Task { @MainActor in store.attach(id, paths: [url.path]) }
                }
            }
            return true
        case .picture:
            return picture.map { save($0, to: id, store: store) } ?? false
        case .nothing:
            return false
        }
    }

    /// A bare picture (from a browser, or a thumbnail without its file): saved as a PNG under a name of its own.
    private func save(_ png: Data, to id: String, store: Store) -> Bool {
        let dir = Store.supportDirectory.appendingPathComponent("attachments")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Dropped-\(UUID().uuidString.prefix(8)).png")
        guard (try? png.write(to: file)) != nil else { Attach.note("  could not write \(file.path)"); return false }
        Attach.note("  picture saved \(file.path)")
        store.attach(id, paths: [file.path])
        return true
    }
}

/// True inside the main window: a drop there is taken by the window's own view (`WindowHost`), and the SwiftUI drop
/// areas, which would take it first, are left out.
private struct WindowTakesDropsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var windowTakesDrops: Bool {
        get { self[WindowTakesDropsKey.self] }
        set { self[WindowTakesDropsKey.self] = newValue }
    }
}
