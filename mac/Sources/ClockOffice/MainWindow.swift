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
            let host = NSHostingView(rootView: WindowRoot().environment(store).environment(surface))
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
    private var first: Session? {
        store.asking.first ?? store.justSent.first ?? store.working.first ?? store.done.first
    }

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
    static let column: CGFloat = 760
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
            .padding(.horizontal, 28)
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
