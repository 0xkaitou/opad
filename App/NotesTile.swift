import SwiftUI
import Combine
import UIKit
import GameController

/// Offline monospace Markdown scratchpad tile persisted under `Documents/notes/<id>.md`.
struct NotesTile: View {
    @ObservedObject var wm: WindowManager
    let tile: Tile
    let focused: Bool

    @State private var noteID: String = ""
    @State private var content: String = ""
    /// Batch B r5 P0-1: bumped with every `content` set from outside the editor (load, switch, new note).
    @State private var textSource = 0
    @State private var notes: [NoteDocument] = []
    @State private var showFiles = false
    @State private var showSearch = false
    @State private var searchQuery = ""
    /// R24m k-N3: the query the editor highlights and counts, behind `searchQuery` by `NotesStore.findDelay` in a big note.
    @State private var appliedQuery = ""
    @State private var findTask: Task<Void, Never>?
    @State private var matchCount = 0
    @State private var saveState = "Saved"
    @State private var autosaveTask: Task<Void, Never>?
    /// What is on disk for `noteID` as far as this tile knows; saves happen only when `content` differs.
    @State private var savedContent: String?
    @State private var loadGeneration = 0
    @State private var listGeneration = 0

    private var theme: Theme { wm.theme }
    @Environment(\.scenePhase) private var scenePhase
    /// App lifecycle moments that save a dirty buffer at once instead of waiting out the autosave debounce.
    static let flushTriggers: [Notification.Name] = [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification]

    var body: some View {
        VStack(spacing: 0) {
            if showSearch {
                searchBar
            }
            if showFiles {
                fileDrawer
            }
            MarkdownEditorSurface(
                text: $content,
                source: textSource,
                theme: theme,
                focused: focused && wm.panel == nil && !wm.lock.isLocked && wm.presentation == nil,
                // R24b n-N2: Find open only stops the editor *taking* focus; a tap back into the note keeps it.
                claims: !showSearch,
                searchQuery: showSearch ? appliedQuery : "",
                onSaveShortcut: { saveNow() },
                onLiveEdit: { text in wm.notesBuffers.edited(tile.id, noteID: noteID, content: text); liveEdited(text) },
                onLiveDirty: { wm.notesBuffers.editedLive(tile.id, noteID: noteID) },
                attachReader: { read in wm.notesBuffers.attach(tile.id, read: read) },
                tileID: tile.id,
                responders: wm.tileResponders,
                loaded: !noteID.isEmpty,
                isCurrent: { [weak manager = wm, id = tile.id] in manager?.currentTile?.id == id && manager?.panel == nil
                    && manager?.lock.isLocked != true }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footerBar
        }
        .background(Color(theme.bg))
        .onAppear { loadInitialNote() }
        .onDisappear { flushSave(); wm.notesBuffers.detach(tile.id) }
        // R24b n-N4: going Home within the 2 s autosave debounce lost the last words; save the moment the app leaves.
        .onChange(of: scenePhase) { _, phase in if phase != .active { flushSave() } }
        .onReceive(Publishers.MergeMany(Self.flushTriggers.map { NotificationCenter.default.publisher(for: $0) })) { _ in flushSave() }
        .onChange(of: ByteText(content)) {
            scheduleAutosave()
            updateSearchMatches()
            publishContext()
        }
        .onChange(of: searchQuery) { applyQuery() }
        .onChange(of: showSearch) { updateSearchMatches() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.copyNote"))) { message in
            if message.object as? UUID == tile.id { copyNote() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.sendNote"))) { message in
            if message.object as? UUID == tile.id { sendToTerminal() }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            NerdIcon(BarGlyph.magnify)
                .foregroundStyle(Color(theme.accent))
            ChromeTextInput(
                placeholder: "Find in note",
                text: $searchQuery,
                theme: theme,
                size: 11,
                submit: { findTask?.cancel(); appliedQuery = searchQuery; updateSearchMatches() }
            )
            if !searchQuery.isEmpty {
                Text("\(matchCount)")
                    .foregroundStyle(Color(matchCount > 0 ? theme.ok : theme.fgMuted))
            }
            Button("Done") { showSearch = false; searchQuery = ""; findTask?.cancel(); appliedQuery = "" }
                .foregroundStyle(Color(theme.fgMuted))
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Color(theme.surface))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
        }
        .font(StockAppearance.font(size: 11))
    }

    private var fileDrawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("notes/").foregroundStyle(Color(theme.accent)).fontWeight(.semibold)
                Spacer()
                Button("+ New") { createAndSwitchNote() }
                    .foregroundStyle(Color(theme.ok))
                    .accessibilityLabel("New note file")
                Button("Close") { showFiles = false }
                    .foregroundStyle(Color(theme.fgMuted))
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(notes) { doc in
                        HStack(spacing: 6) {
                            Button {
                                switchTo(doc.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(doc.title).lineLimit(1)
                                    Spacer()
                                    Text(NotesStore.displayName(doc.id))
                                        .foregroundStyle(Color(theme.fgMuted))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .background(Color(doc.id == noteID ? theme.bg : theme.surface))
                                .overlay(alignment: .leading) {
                                    if doc.id == noteID {
                                        Rectangle().fill(Color(theme.accent)).frame(width: 2)
                                    }
                                }
                            }
                            .foregroundStyle(Color(doc.id == noteID ? theme.accent : theme.fg))
                        }
                    }
                }
            }
            .frame(maxHeight: 130)
        }
        .background(Color(theme.surface))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
        }
        .font(StockAppearance.font(size: 11))
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button {
                refreshList()
                showFiles.toggle()
            } label: {
                HStack(spacing: 4) {
                    NerdIcon(BarGlyph.file)
                    Text(NotesStore.displayName(noteID)).lineLimit(1)
                }
            }
            .foregroundStyle(Color(showFiles ? theme.accent : theme.fg))
            .accessibilityLabel("Switch note")

            Button { createAndSwitchNote() } label: {
                NerdIcon(BarGlyph.plus).frame(width: NotesFooter.iconWidth).expandedHitArea(0, 14)
            }
            .foregroundStyle(Color(theme.fgMuted))
            .accessibilityLabel("New note")

            Button { showSearch.toggle() } label: {
                NerdIcon(BarGlyph.magnify).frame(width: NotesFooter.iconWidth).expandedHitArea(0, 14)
            }
            .foregroundStyle(Color(showSearch ? theme.accent : theme.fgMuted))
            .accessibilityLabel("Search note")

            Button { present() } label: {
                NerdIcon(BarGlyph.g(0xF0429)).frame(width: NotesFooter.iconWidth).expandedHitArea(0, 14)   // md-presentation-play
            }
            .foregroundStyle(Color(theme.fgMuted))
            .accessibilityLabel("Present")
            .accessibilityHint("Shows the note as slides, split at --- lines")
            .accessibilityIdentifier("notes-present")

            Spacer(minLength: 4)

            Text(saveState)
                .foregroundStyle(Color(theme.fgMuted))
                .lineLimit(1)

            Button { sendToTerminal() } label: {
                HStack(spacing: 3) {
                    NerdIcon(BarGlyph.console)
                    Text(NotesFooter.sendLabel)
                }
            }
            .foregroundStyle(Color(theme.fg))
            .accessibilityLabel("Send to terminal")

            Button { pushOverSFTP() } label: {
                HStack(spacing: 3) {
                    NerdIcon(BarGlyph.upload)
                    Text("SFTP")
                }
            }
            .foregroundStyle(Color(theme.accent))
            .accessibilityLabel("Push note over SFTP")
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Color(theme.surface))
        .overlay(alignment: .top) {
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
        }
        .font(StockAppearance.font(size: 11))
        .buttonStyle(.plain)
    }

    private func loadInitialNote() {
        // The same view appearing again still has its note (and maybe unsaved keys) in memory: never read it over them.
        guard noteID.isEmpty else { publishContext(); return }
        let initialID = NotesStore.initialNoteID(
            address: tile.address,
            latest: NotesStore.lastNoteID(in: wm.documents),
            heldBefore: NotesStore.heldNoteIDs(in: wm.desk, before: tile.id),
            heldByOthers: NotesStore.heldNoteIDs(in: wm.desk, excluding: tile.id),
            tileID: tile.id
        )
        // Batch B r2 P0-3: a 3 MB note took ~1.6 s of main thread on every open. It is read off the main thread; until it
        // is in, `loaded` stays false so the editor never claims the keyboard, and keys typed meanwhile are held by the
        // shell (HeldReplay.notesWait) and replayed in order once it claims.
        // Claim the note at once, so the next Notes tile opens a different one.
        persistTileAddress(initialID)
        let documents = wm.documents
        loadGeneration &+= 1
        let generation = loadGeneration
        Task.detached(priority: .userInitiated) {
            let loaded = NotesStore.load(id: initialID, in: documents)
            let exists = FileManager.default.fileExists(atPath: NotesStore.url(for: initialID, in: documents).path)
            await MainActor.run {
                guard generation == loadGeneration, noteID.isEmpty else { return }
                noteID = initialID
                textSource &+= 1
                if loaded.isEmpty && !exists {
                    content = "# Notes\n\n"
                    saveNow()
                } else {
                    content = loaded
                    savedContent = loaded
                }
                refreshList()
                publishContext()
            }
        }
    }

    /// r2 P0-3: `NotesStore.list` reads every note to find its title; never on the main thread.
    private func refreshList() {
        let documents = wm.documents
        listGeneration &+= 1
        let generation = listGeneration
        Task.detached(priority: .utility) {
            let list = NotesStore.list(in: documents)
            await MainActor.run { if generation == listGeneration { notes = list } }
        }
    }

    private func switchTo(_ id: String) {
        // R24b P0-3: a note open in another tile is focused there instead of loaded into a second editor.
        if NotesStore.heldNoteIDs(in: wm.desk, excluding: tile.id).contains(NotesStore.sanitizedID(id)) {
            showFiles = false
            wm.focusNote(id, excluding: tile.id)
            return
        }
        flushSave()
        noteID = id
        textSource &+= 1
        content = NotesStore.load(id: id, in: wm.documents)
        savedContent = content
        persistTileAddress(id)
        showFiles = false
        saveState = "Saved"
        publishContext()
    }

    private func createAndSwitchNote() {
        flushSave()
        do {
            let doc = try NotesStore.createNew(in: wm.documents)
            noteID = doc.id
            textSource &+= 1
            content = NotesStore.load(id: doc.id, in: wm.documents)
            savedContent = content
            persistTileAddress(doc.id)
            refreshList()
            showFiles = false
            saveState = "Saved"
            publishContext()
        } catch {
            wm.notice = "Could not create note"
        }
    }

    /// Hype: the note as full-screen slides, split at its `---` lines.
    private func present() {
        let text = wm.notesBuffers.liveText(tile.id) ?? content
        let deck = SlideDeck(markdown: text)
        guard !deck.isEmpty else { wm.notice = "Nothing to present: the note is empty"; return }
        wm.presentation = deck
    }

    private func persistTileAddress(_ id: String) {
        if wm.desk.scratchpad?.tile.id == tile.id {
            wm.desk.scratchpad?.tile.address = id
            return
        }
        for i in wm.desk.spaces.indices {
            if wm.desk.spaces[i].root?.tiles.contains(where: { $0.id == tile.id }) == true {
                wm.desk.spaces[i].root = wm.desk.spaces[i].root?.replacing(tile.id) {
                    var updated = $0
                    updated.address = id
                    return .leaf(updated)
                }
                break
            }
        }
    }

    /// r6: an edit that only changes normalisation (NFC to NFD) is `==` to the old text, so SwiftUI never runs the
    /// binding's onChange for it. The editor's own push starts the autosave then, with its exact bytes.
    private func liveEdited(_ text: String) {
        guard autosaveTask == nil, NotesStore.needsSave(content: text, lastSaved: savedContent) else { return }
        scheduleAutosave(text)
    }

    private func scheduleAutosave(_ edited: String? = nil) {
        let content = edited ?? content
        guard NotesStore.needsSave(content: content, lastSaved: savedContent) else {
            autosaveTask?.cancel(); autosaveTask = nil
            wm.notesBuffers.saved(tile.id)
            saveState = "Saved"
            return
        }
        // R24f n-P0-1: a closed tile's late onChange must not queue a save (or a buffer) that lands after newer text.
        guard !wm.notesBuffers.isClosed(tile.id) else { autosaveTask?.cancel(); autosaveTask = nil; return }
        // R24d n-NEW-1: the shell can write this out the moment the tile closes, before its own late flush.
        wm.notesBuffers.edited(tile.id, noteID: noteID, content: content)
        saveState = "Edited"
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            // R24o P0-1: checked when the timer fires, not only when it was set: the tile may have closed meanwhile.
            guard !wm.notesBuffers.isClosed(tile.id) else { return }
            saveNow()
        }
    }

    /// R24e f-N3: the editor's live text, when the binding has not caught up to the last keys yet.
    /// Returns the text to write: the live text itself, as SwiftUI may keep the old bytes of a `==` value.
    @discardableResult private func syncLive() -> String {
        guard let live = wm.notesBuffers.liveText(tile.id) else { return content }
        if !NotesTextSync.same(live, content) { content = live }
        return live
    }

    private func flushSave() {
        syncLive()
        autosaveTask?.cancel()
        autosaveTask = nil
        // R24g n-NEW-P0-1: the shell's close already wrote this tile's text (after its last keys landed) and froze it.
        // A sealed tile never writes again: by now a new tile may have loaded the note, and this would land behind it.
        if wm.notesBuffers.isClosed(tile.id) {
            wm.notesBuffers.saved(tile.id)
            return
        }
        // R24d n-NEW-1: the close already wrote this exact text; writing it again later could overwrite the new tile's.
        if wm.notesBuffers.takeWritten(tile.id, noteID: noteID, content: content) {
            // R24f n-P0-1: nothing is pending any more; a buffer left here was written over newer text by flushAll.
            wm.notesBuffers.saved(tile.id)
            savedContent = content
            saveState = "Saved"
            return
        }
        if NotesStore.needsSave(content: content, lastSaved: savedContent) { saveNow() }
    }

    private func saveNow() {
        // R24o P0-1: a closed tile never writes. Its close already wrote its last text; a late save (the 2 s autosave,
        // a deferred push's onChange) landed over the reopened tile's newer text on a 3 MB note.
        guard !noteID.isEmpty, !wm.notesBuffers.isClosed(tile.id) else { autosaveTask?.cancel(); return }
        let text = syncLive()
        do {
            try NotesStore.save(id: noteID, content: text, in: wm.documents)
            savedContent = text
            wm.notesBuffers.saved(tile.id)
            saveState = "Saved"
            refreshList()
        } catch {
            saveState = "Save failed"
            wm.notice = "Could not save note"
        }
    }

    private func updateSearchMatches() {
        matchCount = NotesStore.countMatches(query: appliedQuery, in: content as NSString)
    }

    private func applyQuery() {
        findTask?.cancel()
        let delay = NotesStore.findDelay(length: (content as NSString).length)
        guard delay > 0 else { appliedQuery = searchQuery; updateSearchMatches(); return }
        findTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            appliedQuery = searchQuery
            updateSearchMatches()
        }
    }

    private func publishContext() {
        let title = NotesStore.extractTitle(from: content, fallback: noteID.isEmpty ? "Notes" : noteID)
        wm.setContext(TileContext(title: title, host: "notes"), for: tile.id)
    }

    private func copyNote() {
        syncLive()
        let trimmed = content.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { wm.notice = "Note is empty"; return }
        AppPasteboard.board.string = trimmed
        wm.clipboard.record(trimmed, source: .localCopy)
        wm.notifications.post(title: "Copied note to clipboard", kind: .confirmation)
    }

    private func sendToTerminal() {
        syncLive()
        let trimmed = content.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { wm.notice = "Note is empty"; return }
        wm.remote.sendText(trimmed)
    }

    private func pushOverSFTP() {
        saveNow()
        let filename = (noteID.isEmpty ? "note" : noteID) + ".md"
        wm.remote.uploadMarkdown(filename: filename, content: content)
    }
}

final class NotesEditorView: UITextView {
    /// R24i: how often the whole note was restyled and how often only the edited lines (tests read these).
    var fullHighlights = 0
    var incrementalHighlights = 0
    /// R24i: the edit a key is about to make, for the incremental restyle when UIKit does not ask the delegate first
    /// (a direct `insertText`/`deleteBackward`). Taken by the coordinator's `textViewDidChange`.
    var keyEdit: (range: NSRange, length: Int)?

    /// R24k k-L4: UIKit's accessibility reads `attributedText` on its own queue (AXUITextViewLinkQueue: VoiceOver, Full
    /// Keyboard Access, Voice Control, the simulator's AX tools). Reading the live TextKit 1 storage there while the
    /// main thread edits it crashed in the layout tree. Off the main thread the editor answers with a plain copy taken
    /// on the main thread a moment after the text last changed.
    private let offMainLock = NSLock()
    private var offMainCopy = NSAttributedString()
    private var offMainRefresh: DispatchWorkItem?
    static let offMainCopyDelay: TimeInterval = 0.15

    override var attributedText: NSAttributedString! {
        get {
            guard !Thread.isMainThread else { return super.attributedText }
            offMainLock.lock(); defer { offMainLock.unlock() }
            return offMainCopy
        }
        set { super.attributedText = newValue; textChangedForOffMainReaders(now: true) }
    }

    override var text: String! {
        get {
            guard !Thread.isMainThread else { return super.text }
            offMainLock.lock(); defer { offMainLock.unlock() }
            return offMainCopy.string
        }
        set { super.text = newValue; textChangedForOffMainReaders(now: true) }
    }

    /// Main thread: the text changed. `now` copies at once (a load or restyle), else after a pause in typing.
    /// Batch B r4: at most `offMainCopyDelay` behind while keys keep coming. It was a debounce (each key restarted the
    /// wait), so in a burst an off-main reader saw none of the keys until a pause.
    func textChangedForOffMainReaders(now: Bool = false) {
        if now { offMainRefresh?.cancel(); offMainRefresh = nil; refreshOffMainCopy(); return }
        guard offMainRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.offMainRefresh = nil; self?.refreshOffMainCopy() }
        offMainRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.offMainCopyDelay, execute: work)
    }

    private func refreshOffMainCopy() {
        let copy = NSAttributedString(string: textStorage.string)
        offMainLock.lock(); offMainCopy = copy; offMainLock.unlock()
    }

    /// What an off-main reader sees now (tests).
    var offMainText: String { offMainLock.lock(); defer { offMainLock.unlock() }; return offMainCopy.string }

    override func insertText(_ text: String) {
        keyEdit = markedTextRange == nil ? (selectedRange, (text as NSString).length) : nil
        super.insertText(text)
        keyEdit = nil
    }

    override func deleteBackward() {
        let selection = selectedRange, string = self.text as NSString? ?? ""
        if markedTextRange != nil { keyEdit = nil }
        else if selection.length > 0 { keyEdit = (selection, 0) }
        else if selection.location > 0, selection.location <= string.length {
            keyEdit = (string.rangeOfComposedCharacterSequence(at: selection.location - 1), 0)
        } else { keyEdit = nil }
        super.deleteBackward()
        keyEdit = nil
    }

    var onSave: (() -> Void)?
    private var hasHardwareKeyboard = GCKeyboard.coalesced != nil
    private var savedLeadingGroups: [UIBarButtonItemGroup]?
    private var savedTrailingGroups: [UIBarButtonItemGroup]?

    /// R24j k-NEW-P0-2: an editor on an explicit TextKit 1 stack, laid out non-contiguously.
    static func textKit1() -> NotesEditorView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        return NotesEditorView(frame: .zero, textContainer: container)
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        writingToolsBehavior = .none
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hardwareKeyboardConnected), name: .GCKeyboardDidConnect, object: nil)
        center.addObserver(self, selector: #selector(hardwareKeyboardDisconnected), name: .GCKeyboardDidDisconnect, object: nil)
        center.addObserver(self, selector: #selector(hardwareKeyboardDisconnected), name: UIApplication.didBecomeActiveNotification, object: nil)
        applyHardwareKeyboardState(hasHardwareKeyboard, reload: false)
        // R24c n-NEW-1: a restored Notes tile on cold launch outlived its 1 s claim before it had a key window. Claim again
        // whenever the editor can actually take keys: it joins a window, the app or scene turns active, a window becomes
        // key, or a flow that held the keyboard hands it back (the terminal's refocus signal).
        for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification,
                     UIWindow.didBecomeKeyNotification, TerminalFocusPolicy.refocusNotification] {
            center.addObserver(self, selector: #selector(focusChanceArrived), name: name, object: nil)
        }
    }

    /// Set by the tile: true while its tile is focused and the editor owns the keys. Nil means never claim.
    var wantsFocus: (() -> Bool)?
    /// The tile's bounded claim (FirstResponderRetry); called at each chance below.
    var claimFocus: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { focusChanceArrived() }
    }

    @objc func focusChanceArrived() {
        guard NotesEditorFocus.reclaims(wanted: wantsFocus?() == true, isFirstResponder: isFirstResponder, inWindow: window != nil)
        else { return }
        claimFocus?()
    }

    required init?(coder: NSCoder) {
        fatalError("Create NotesEditorView programmatically")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        let save = UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(triggerSave))
        save.wantsPriorityOverSystemBehavior = true
        commands.append(save)
        return commands
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        // R24l k-M3: only when UIKit put something back; re-setting the accessory on every claim churned input sessions.
        if hasHardwareKeyboard, !inputAssistantItem.leadingBarButtonGroups.isEmpty
            || !inputAssistantItem.trailingBarButtonGroups.isEmpty || inputAccessoryView != nil {
            applyHardwareKeyboardState(true, reload: false)
        }
        return super.becomeFirstResponder()
    }

    @objc private func triggerSave() { onSave?() }
    @objc private func hardwareKeyboardConnected() { setHardwareKeyboard(true) }
    @objc private func hardwareKeyboardDisconnected() { setHardwareKeyboard(GCKeyboard.coalesced != nil) }

    func setHardwareKeyboard(_ attached: Bool) {
        guard hasHardwareKeyboard != attached else {
            if attached { applyHardwareKeyboardState(true, reload: false) }
            return
        }
        hasHardwareKeyboard = attached
        applyHardwareKeyboardState(attached, reload: isFirstResponder)
    }

    private func applyHardwareKeyboardState(_ attached: Bool, reload: Bool) {
        if attached {
            if savedLeadingGroups == nil {
                savedLeadingGroups = inputAssistantItem.leadingBarButtonGroups
            }
            if savedTrailingGroups == nil {
                savedTrailingGroups = inputAssistantItem.trailingBarButtonGroups
            }
            inputAssistantItem.leadingBarButtonGroups = []
            inputAssistantItem.trailingBarButtonGroups = []
            inputAccessoryView = nil
            contentInsetAdjustmentBehavior = .never
            automaticallyAdjustsScrollIndicatorInsets = false
        } else {
            if let savedLeadingGroups {
                inputAssistantItem.leadingBarButtonGroups = savedLeadingGroups
            }
            if let savedTrailingGroups {
                inputAssistantItem.trailingBarButtonGroups = savedTrailingGroups
            }
            savedLeadingGroups = nil
            savedTrailingGroups = nil
            contentInsetAdjustmentBehavior = .automatic
            automaticallyAdjustsScrollIndicatorInsets = true
        }
        if reload {
            reloadInputViews()
        }
    }
}

/// Plain monospace Markdown editor using stock theme tokens and live heading/list/code highlighting.
struct MarkdownEditorSurface: UIViewRepresentable {
    @Binding var text: String
    /// Batch B r5 P0-1: bumped by the tile each time it sets `text` from outside (see `NotesTextSync.resolve`).
    var source: Int? = nil
    let theme: Theme
    let focused: Bool
    var claims = true
    let searchQuery: String
    let onSaveShortcut: () -> Void
    /// Every keystroke's text at once, before the SwiftUI binding settles (R24e f-N3).
    var onLiveEdit: ((String) -> Void)? = nil
    /// R24j k-NEW-P0-2: a key in a large note (see `NotesLiveSync`): the tile is dirty, its text follows later.
    var onLiveDirty: (() -> Void)? = nil
    /// Hands the shell a reader of the live editor text for its close flush (R24e f-N3).
    var attachReader: ((@escaping () -> String?) -> Void)? = nil
    /// R24g f-N4: where the editor registers its synchronous claim, and whether its tile is the shell's current one now
    /// (SwiftUI's `focused` lags a key chord by a pass).
    var tileID: UUID? = nil
    var responders: TileResponders? = nil
    /// R24h P0-2: the tile's note is in the editor. Until then a claim fails, so keys held for this tile wait instead
    /// of landing in an empty editor that the loaded note then replaces.
    var loaded = true
    var isCurrent: (() -> Bool)? = nil

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkdownEditorSurface
        var isApplyingAttributes = false
        var lastTheme: Theme?
        var lastSearch: String = ""
        var focused = false
        /// R24g n-NEW-P0-1: the shell closed this tile; it never takes keys again.
        var frozen = false
        var claimTask: Task<Void, Never>?
        var registration: (tile: UUID, token: UUID)?
        var autocorrectObserver: NSObjectProtocol?
        /// R24o k-P1: the editor's text changes, counted; and the count the last push (or outside set) carried.
        var revision = 0
        var pushedRevision = 0
        /// Batch B r5 P0-1: the last outside `source` the editor took.
        var appliedSource: Int?

        init(_ parent: MarkdownEditorSurface) { self.parent = parent }

        /// Wants the keys: SwiftUI says focused and the shell agrees right now (a chord may have moved on since).
        var wants: Bool { focused && !frozen && (parent.isCurrent?() ?? true) }

        /// R22b d-N1: a Notes window opened by ⌥O is often not in a window yet on its first passes, and the old one-shot
        /// claim then never retried, so keys typed in the first ~1.5 s were lost. Retry briefly, like the terminal's claim.
        /// R24g f-N4: try at once first, and a new claim replaces a running one (the old "already claiming" skip let a
        /// stale retry stand while a 0 ms ⌥K/⌥J storm moved on).
        @MainActor func claimFocus(_ editor: UIView) {
            claimTask?.cancel()
            claimTask = nil
            guard wants, !editor.isFirstResponder else { return }
            if editor.window != nil, editor.becomeFirstResponder() { return }
            claimTask = FirstResponderRetry.claim(editor, while: { [weak self] in self?.wants == true })
        }

        /// R24e f-N3: what the editor last pushed to the binding, newest last; a binding still holding one of these is
        /// behind the editor, not a new value from outside.
        var pushed: [String] = []

        func textViewDidChange(_ textView: UITextView) {
            revision &+= 1
            guard !isApplyingAttributes else { return }
            if NotesLiveSync.defers(length: textView.textStorage.length) {
                // R24j k-NEW-P0-2: no whole-text copy or compare per key; the binding catches up after a pause.
                parent.onLiveDirty?()
                schedulePush(textView)
            } else {
                pushNow(textView)
            }
            // R24h P1-2: resetting attributedText while a dead-key accent is marked committed the accent and then the
            // composed letter after it ("´é" at a line start). The edit that ends the composition highlights.
            // R24i n-NEW-P0-1: a typed key restyles only the lines it touched.
            let edit = pendingEdit ?? (textView as? NotesEditorView)?.keyEdit
            pendingEdit = nil
            (textView as? NotesEditorView)?.keyEdit = nil
            if textView.markedTextRange == nil {
                if let edit, lineCache != nil, restyle(textView, range: edit.range, replacementLength: edit.length) {
                    incrementalPasses += 1
                    (textView as? NotesEditorView)?.incrementalHighlights += 1
                } else {
                    applyHighlighting(to: textView)
                }
            } else {
                lineCache = nil
            }
            (textView as? NotesEditorView)?.textChangedForOffMainReaders()
            // R24g: a key the shell counted has landed; a chord waiting on it may run now.
            NotificationCenter.default.post(name: ShellWindow.notesTypedNotification, object: textView)
        }

        private var pushWork: DispatchWorkItem?
        private var lastCaret = 0

        /// R24k k-P1-1: ⌘↓ on a big note put the caret at the end while the view, scrolled by estimated line heights,
        /// stayed thousands of lines above it, so typed keys landed off screen. A long jump lays out up to the caret
        /// (once; later jumps reuse it) and scrolls the caret into view.
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingAttributes, textView.markedTextRange == nil else { return }
            let caret = textView.selectedRange.location + textView.selectedRange.length
            defer { lastCaret = caret }
            guard NotesLiveSync.revealsJump(length: textView.textStorage.length, from: lastCaret, to: caret) else { return }
            Self.reveal(textView)
            DispatchQueue.main.async { [weak textView] in if let textView { Self.reveal(textView) } }
        }

        static func reveal(_ textView: UITextView) {
            let length = textView.textStorage.length
            let caret = min(length, textView.selectedRange.location + textView.selectedRange.length)
            // Batch B r3 P0-3: only the text around the caret. Laying out from the top to the end of a 3 MB note held the
            // main thread 1-3 s, and the keys typed after ⌘↓ then waited past the 3 s write-off (⌥W lost them).
            let from = max(0, caret - NotesLiveSync.revealSpan)
            textView.layoutManager.ensureLayout(forCharacterRange: NSRange(location: from, length: min(length, caret + 1) - from))
            textView.scrollRangeToVisible(NSRange(location: caret, length: 0))
            // scrollRangeToVisible goes by estimated heights above the laid-out part: scroll to the laid-out caret.
            textView.layoutIfNeeded()
            guard let end = textView.selectedTextRange?.end else { return }
            let rect = textView.caretRect(for: end)
            guard rect.origin.y.isFinite, !rect.isNull else { return }
            // The content height can still be the estimate (shorter than the laid-out caret): grow it, then scroll.
            let inset = textView.adjustedContentInset
            if textView.contentSize.height < rect.maxY + 8 { textView.contentSize.height = rect.maxY + 8 }
            let shown = CGRect(x: 0, y: textView.contentOffset.y + inset.top, width: textView.bounds.width,
                               height: textView.bounds.height - inset.top - inset.bottom)
            guard !shown.contains(rect) else { return }
            let y = rect.maxY + 8 - textView.bounds.height + inset.bottom
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: max(-inset.top, y)), animated: false)
        }

        func pushNow(_ textView: UITextView) {
            pushWork?.cancel(); pushWork = nil
            let text = NotesTextSync.native(textView.textStorage.string as NSString)
            // R24o k-P1: a native buffer, so SwiftUI's copy is recognised by identity on later passes (no 3 MB compares).
            pushed = NotesTextSync.remember(text, in: pushed)
            pushedRevision = revision
            parent.text = text
            parent.onLiveEdit?(text)
        }

        func cancelPush() { pushWork?.cancel(); pushWork = nil }
        var pushPending: Bool { pushWork != nil }

        private func schedulePush(_ textView: UITextView) {
            pushWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak textView] in
                guard let self, let textView, !self.frozen else { return }
                self.pushNow(textView)
            }
            pushWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NotesLiveSync.pushDelay, execute: work)
        }

        /// R24i: the edit UIKit is about to make, kept for `textViewDidChange`, and the per-line kinds of the text now shown.
        var pendingEdit: (range: NSRange, length: Int)?
        var lineCache: NotesLineCache?
        private(set) var fullPasses = 0
        private(set) var incrementalPasses = 0

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            pendingEdit = (range, (text as NSString).length)
            return true
        }

        /// Restyles only the lines an edit touched, in place (no `attributedText` reset). False = the caller does a full
        /// pass (the cache does not match, or the fence state after the edit changed).
        /// r24o P0-2: with Find open, only the touched lines are searched again; the other highlights stay, shifted.
        func restyle(_ textView: UITextView, range: NSRange, replacementLength: Int) -> Bool {
            let needle = parent.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.contains("\n"), var cache = lineCache else { return false }
            let storage = textView.textStorage
            let text = storage.string as NSString
            guard let lines = cache.apply(range: range, replacementLength: replacementLength, to: text) else {
                lineCache = nil
                return false
            }
            lineCache = cache
            let fonts = Self.fonts()
            let theme = parent.theme
            isApplyingAttributes = true
            defer { isApplyingAttributes = false }
            let first = cache.range(ofLine: lines.lowerBound), last = cache.range(ofLine: lines.upperBound - 1)
            let span = NSRange(location: first.location, length: last.location + last.length - first.location)
            storage.beginEditing()
            storage.setAttributes([.font: fonts.base, .foregroundColor: theme.fg], range: span)
            for index in lines {
                let lineRange = cache.range(ofLine: index)
                Self.style(storage, line: text.substring(with: lineRange), kind: cache.kinds[index], at: lineRange.location,
                           fonts: fonts, theme: theme)
            }
            if !needle.isEmpty || !searchRanges.isEmpty {
                let found = needle.isEmpty ? [] : NotesStore.searchRanges(query: needle, in: text.substring(with: span) as NSString)
                    .map { NSRange(location: $0.location + span.location, length: $0.length) }
                searchRanges = NotesStore.shiftedSearchRanges(searchRanges, span: span, delta: replacementLength - range.length, fresh: found)
                for match in found { storage.addAttributes([.backgroundColor: theme.accent, .foregroundColor: theme.bg], range: match) }
            }
            storage.endEditing()
            textView.typingAttributes = [.font: fonts.base, .foregroundColor: theme.fg]
            return true
        }

        static func fonts() -> (base: UIFont, bold: UIFont, italic: UIFont) {
            let base = UIFont(name: "JetBrainsMonoNF-Regular", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
            let bold = UIFont(name: "JetBrainsMonoNF-Bold", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .bold)
            let italic = UIFont(name: "JetBrainsMonoNF-Italic", size: 13) ?? base
            return (base, bold, italic)
        }

        static func style(_ attributed: NSMutableAttributedString, line: String, kind: MarkdownLineKind, at offset: Int,
                          fonts: (base: UIFont, bold: UIFont, italic: UIFont), theme: Theme) {
            let length = (line as NSString).length
            let range = NSRange(location: offset, length: length)
            switch kind {
            case .heading:
                attributed.addAttributes([.font: fonts.bold, .foregroundColor: theme.accent], range: range)
            case .bullet:
                attributed.addAttribute(.foregroundColor, value: theme.fg, range: range)
                if let marker = line.firstIndex(where: { !$0.isWhitespace }) {
                    let start = (String(line[..<marker]) as NSString).length
                    let prefixLen = min(length - start, 2)
                    if prefixLen > 0 {
                        attributed.addAttribute(.foregroundColor, value: theme.accent, range: NSRange(location: offset + start, length: prefixLen))
                    }
                }
            case .checklist(let done):
                attributed.addAttribute(.foregroundColor, value: done ? theme.fgMuted : theme.ok, range: range)
            case .quote:
                attributed.addAttributes([.font: fonts.italic, .foregroundColor: theme.fgMuted], range: range)
            case .codeFence:
                attributed.addAttribute(.foregroundColor, value: theme.fgMuted, range: range)
            case .codeBody:
                attributed.addAttributes([.foregroundColor: theme.ok, .backgroundColor: theme.surface], range: range)
            case .rule:
                attributed.addAttribute(.foregroundColor, value: theme.borderInactive, range: range)
            case .body:
                break
            }
        }

        /// R24m k-N3: the highlighted matches now shown.
        var searchRanges: [NSRange] = []

        /// R24m k-N3: Find's query changed and nothing else. R24o k-N3: only the old and new match ranges are touched
        /// (their colours put back from the line's kind), never whole lines: Done after "emphasis" in a 3 MB note restyled
        /// ~20,000 lines on main for 1-17 s. False = the caller does a full pass (no line cache for this text).
        func applySearch(to textView: UITextView) -> Bool {
            guard let cache = lineCache, cache.length == textView.textStorage.length else { return false }
            let storage = textView.textStorage
            let text = storage.string as NSString
            let fresh = NotesStore.searchRanges(query: parent.searchQuery, in: text, limit: NotesStore.highlightLimit)
            let old = searchRanges
            searchRanges = fresh
            guard !old.isEmpty || !fresh.isEmpty else { return true }
            let fonts = Self.fonts()
            let theme = parent.theme
            let selected = textView.selectedRange
            isApplyingAttributes = true
            defer { isApplyingAttributes = false }
            storage.beginEditing()
            var whole = IndexSet()
            for range in old where NSMaxRange(range) <= storage.length {
                let first = cache.line(at: range.location), last = cache.line(at: max(range.location, NSMaxRange(range) - 1))
                guard first == last, let look = Self.plainLook(cache.kinds[first], theme: theme) else {
                    whole.insert(integersIn: first...last); continue
                }
                storage.removeAttribute(.backgroundColor, range: range)
                storage.addAttribute(.foregroundColor, value: look.fg, range: range)
                if let bg = look.bg { storage.addAttribute(.backgroundColor, value: bg, range: range) }
            }
            for index in whole {
                let lineRange = cache.range(ofLine: index)
                storage.setAttributes([.font: fonts.base, .foregroundColor: theme.fg], range: lineRange)
                Self.style(storage, line: text.substring(with: lineRange), kind: cache.kinds[index], at: lineRange.location,
                           fonts: fonts, theme: theme)
            }
            for range in fresh { storage.addAttributes([.backgroundColor: theme.accent, .foregroundColor: theme.bg], range: range) }
            storage.endEditing()
            textView.selectedRange = selected
            return true
        }

        /// The colours `style` gives every character of a line of this kind; nil when they vary along it (a bullet's marker).
        static func plainLook(_ kind: MarkdownLineKind, theme: Theme) -> (fg: UIColor, bg: UIColor?)? {
            switch kind {
            case .heading: return (theme.accent, nil)
            case .bullet: return nil
            case .checklist(let done): return (done ? theme.fgMuted : theme.ok, nil)
            case .quote, .codeFence: return (theme.fgMuted, nil)
            case .codeBody: return (theme.ok, theme.surface)
            case .rule: return (theme.borderInactive, nil)
            case .body: return (theme.fg, nil)
            }
        }

        func applyHighlighting(to textView: UITextView) {
            fullPasses += 1
            (textView as? NotesEditorView)?.fullHighlights += 1
            let raw = textView.text ?? ""
            let selected = textView.selectedRange
            isApplyingAttributes = true
            defer {
                let clampedLocation = min(selected.location, (raw as NSString).length)
                let clampedLength = min(selected.length, max(0, (raw as NSString).length - clampedLocation))
                textView.selectedRange = NSRange(location: clampedLocation, length: clampedLength)
                isApplyingAttributes = false
            }

            let fonts = Self.fonts()
            let theme = parent.theme

            // R24k k-L4: restyle the editor's own storage in place. Swapping in a whole new `attributedText` rebuilt the
            // layout of a multi-MB note on every load, theme or search change (and raced UIKit's off-main AX reads).
            // R24l k-M1: the edit block ends before typingAttributes (and the selection restore) touch layout; UIKit aborts
            // with "attempted layout while textStorage is editing" otherwise.
            let attributed = textView.textStorage
            attributed.beginEditing()
            attributed.setAttributes([.font: fonts.base, .foregroundColor: theme.fg],
                                     range: NSRange(location: 0, length: attributed.length))

            let nsRaw = raw as NSString
            let cache = NotesLineCache(text: nsRaw)
            for (index, kind) in cache.kinds.enumerated() {
                let lineRange = cache.range(ofLine: index)
                Self.style(attributed, line: nsRaw.substring(with: lineRange), kind: kind, at: lineRange.location, fonts: fonts, theme: theme)
            }
            lineCache = cache

            searchRanges = NotesStore.searchRanges(query: parent.searchQuery, in: nsRaw, limit: NotesStore.highlightLimit)
            for range in searchRanges { attributed.addAttributes([.backgroundColor: theme.accent, .foregroundColor: theme.bg], range: range) }
            attributed.endEditing()

            textView.typingAttributes = [.font: fonts.base, .foregroundColor: theme.fg]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> NotesEditorView {
        // R24j k-NEW-P0-2: TextKit 1. A first-responder TextKit 2 view did O(note) work in UIKit's own insert path
        // (7-11 ms a key at 300 KB on the simulator); TextKit 1 with non-contiguous layout stays ~1.6 ms.
        let editor = NotesEditorView.textKit1()
        editor.delegate = context.coordinator
        editor.backgroundColor = theme.bg
        editor.tintColor = theme.accent
        editor.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        Self.applyAutocorrectPreference(to: editor)
        editor.autocapitalizationType = .none
        editor.smartInsertDeleteType = .no
        editor.spellCheckingType = .no
        editor.inlinePredictionType = .no
        editor.alwaysBounceVertical = true
        editor.keyboardDismissMode = .interactive
        editor.onSave = onSaveShortcut
        editor.text = text
        attachReader?({ [weak editor] in editor.map { NotesTextSync.native($0.textStorage.string as NSString) } })
        let coordinator = context.coordinator
        coordinator.pushed = [text]
        coordinator.appliedSource = source
        coordinator.focused = focused && claims
        editor.wantsFocus = { [weak coordinator] in coordinator?.wants == true }
        if let tileID, let responders {
            let token = responders.register(tileID, claim: { [weak editor, weak coordinator] in
                guard let editor, let coordinator, !coordinator.frozen, coordinator.parent.claims, coordinator.parent.loaded,
                      editor.window != nil else { return false }
                coordinator.claimTask?.cancel()
                coordinator.focused = true
                return editor.isFirstResponder || editor.becomeFirstResponder()
            }, freeze: { [weak editor, weak coordinator] in
                coordinator?.frozen = true
                coordinator?.claimTask?.cancel()
                editor?.isEditable = false
                _ = editor?.resignFirstResponder()
            }, holds: { [weak editor] in editor?.isFirstResponder == true })
            coordinator.registration = (tileID, token)
        }
        editor.claimFocus = { [weak coordinator, weak editor] in
            guard let coordinator, let editor else { return }
            coordinator.claimFocus(editor)
        }
        context.coordinator.autocorrectObserver = NotificationCenter.default.addObserver(
            forName: SetupTUIPermissions.notesAutocorrectChangedNotification,
            object: nil,
            queue: .main
        ) { [weak editor] _ in
            guard let editor else { return }
            Self.applyAutocorrectPreference(to: editor)
            editor.reloadInputViews()
        }
        context.coordinator.applyHighlighting(to: editor)
        return editor
    }

    private static func applyAutocorrectPreference(to editor: NotesEditorView) {
        let enabled = SetupTUIPermissions.notesAutocorrectEnabled
        editor.autocorrectionType = enabled ? .default : .no
        editor.smartQuotesType = enabled ? .default : .no
        editor.smartDashesType = enabled ? .default : .no
    }

    static func dismantleUIView(_ editor: NotesEditorView, coordinator: Coordinator) {
        coordinator.claimTask?.cancel()
        if let observer = coordinator.autocorrectObserver {
            NotificationCenter.default.removeObserver(observer)
            coordinator.autocorrectObserver = nil
        }
        if let registration = coordinator.registration {
            coordinator.parent.responders?.unregister(registration.tile, token: registration.token)
        }
    }

    func updateUIView(_ editor: NotesEditorView, context: Context) {
        context.coordinator.parent = self
        editor.onSave = onSaveShortcut
        editor.backgroundColor = theme.bg
        editor.tintColor = theme.accent
        Self.applyAutocorrectPreference(to: editor)
        // R24e f-N3: on a focus change SwiftUI can pass a copy of the text from before the last keys; writing it back
        // dropped them. Only a value from outside (a loaded or switched note) replaces the live text.
        // R24o k-P1: decided by a revision count and buffer identity; the old three whole-text compares per pass kept a
        // 3 MB note's CPU at 100% for ~7 s after typing.
        let coordinator = context.coordinator
        let decided = NotesTextSync.decide(binding: text, pushed: coordinator.pushed, revision: coordinator.revision,
                                           pushedRevision: coordinator.pushedRevision, editor: { NotesTextSync.native(editor.textStorage.string as NSString) })
        // Batch B r5 P0-1: a binding that only looks foreign (an old copy of the editor's text) never overwrites a key.
        let (decision, forcePush) = NotesTextSync.resolve(decided, source: source, applied: coordinator.appliedSource)
        if let source { coordinator.appliedSource = source }
        let needsTextSync = decision == .outside
        if decision == .behind, !coordinator.pushPending {
            // The binding is behind the editor and no push is queued: push once, a turn later, if nothing moved since.
            let revision = coordinator.revision
            DispatchQueue.main.async { [weak editor, weak coordinator] in
                guard let editor, let coordinator, !coordinator.frozen, coordinator.revision == revision,
                      forcePush || coordinator.pushedRevision != revision, !coordinator.pushPending else { return }
                coordinator.pushNow(editor)
            }
        }
        let needsThemeSync = context.coordinator.lastTheme != theme || context.coordinator.lastSearch != searchQuery
        // R24k k-L2: the loaded text counts as pushed. With `[]`, keys typed in the 0.35 s before a large note's deferred
        // push made the next update see editor ≠ binding as an outside change, and it wrote the note back over them.
        if needsTextSync {
            coordinator.cancelPush(); editor.text = text; coordinator.pushed = [text]; coordinator.pushedRevision = coordinator.revision
        } else if decision == .inSync, coordinator.pushed.count > 1 || !(coordinator.pushed.last.map { NotesTextSync.identical($0, text) } ?? false) {
            coordinator.pushed = [text]; coordinator.pushedRevision = coordinator.revision
        }
        if needsTextSync || needsThemeSync {
            let searchOnly = !needsTextSync && context.coordinator.lastTheme == theme
            context.coordinator.lastTheme = theme
            context.coordinator.lastSearch = searchQuery
            if !(searchOnly && context.coordinator.applySearch(to: editor)) { context.coordinator.applyHighlighting(to: editor) }
        }
        context.coordinator.focused = focused && claims
        switch NotesEditorFocus.action(tileFocused: focused, claims: claims, isFirstResponder: editor.isFirstResponder) {
        case .claim: context.coordinator.claimFocus(editor)
        case .resign:
            // R24o k-N2: never resign inside the update pass (the R24m w-M3 terminal fix). UIKit's resign can flush
            // SwiftUI mid-pass, and a remount's transient unfocused pass dropped a key typed during the resign/claim
            // gap. Resign a turn later, only if the tile is still unfocused and this editor still holds the keys.
            let coordinator = context.coordinator
            DispatchQueue.main.async { [weak editor, weak coordinator] in
                guard let editor, let coordinator, !coordinator.focused, editor.isFirstResponder else { return }
                _ = editor.resignFirstResponder()
            }
        case .keep: break
        }
    }
}

/// R24b n-N3: footer glyph buttons own their full width in the layout (no sideways hit expansion), so "+", Find and
/// "Switch note" never overlap; each is still 36 x 44 pt to the finger.
enum NotesFooter {
    static let iconWidth: CGFloat = 36
    /// The button types the note into the last terminal; a bare "Type" read like an edit/draw mode switch.
    static let sendLabel = "Type in terminal"
}

/// R22b d-N1: a bounded first-responder claim for a view that may not be in a window yet (20 × 50 ms, the terminal's
/// budget). `wanted` is re-checked before every try, so a focus change mid-retry stops it; `done` reports success.
enum FirstResponderRetry {
    static let attempts = 20
    static let interval: Duration = .milliseconds(50)

    @MainActor @discardableResult
    static func claim(_ view: UIView, while wanted: @escaping @MainActor () -> Bool,
                      done: (@MainActor (Bool) -> Void)? = nil) -> Task<Void, Never> {
        Task { @MainActor [weak view] in
            var ok = false
            defer { done?(ok) }
            for _ in 0..<attempts {
                guard !Task.isCancelled, wanted(), let view else { return }
                if view.isFirstResponder { ok = true; return }
                if view.window != nil, view.becomeFirstResponder() { ok = true; return }
                try? await Task.sleep(for: interval)
            }
        }
    }
}
