import PDFKit
import PencilKit
import SwiftUI

/// 開啟中的 PDF
struct ReaderItem: Identifiable, Hashable {
    let book: RemoteBook
    let fileURL: URL
    /// 目前下載的版本（筆記依版本分開存）
    let version: String
    var id: String { book.id + "@" + version }
}

enum ReaderMode: String, CaseIterable, Identifiable {
    case read = "閱讀", ink = "手寫", sticky = "便利貼"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .read: return "book"
        case .ink: return "pencil.tip"
        case .sticky: return "note.text.badge.plus"
        }
    }
}

enum InkChoice: String, CaseIterable, Identifiable {
    case black, red, blue, highlighter, eraser
    var id: String { rawValue }

    var tool: PKTool {
        switch self {
        case .black: return PKInkingTool(.pen, color: .black, width: 3)
        case .red: return PKInkingTool(.pen, color: .systemRed, width: 3)
        case .blue: return PKInkingTool(.pen, color: .systemBlue, width: 3)
        case .highlighter: return PKInkingTool(.marker, color: UIColor.systemYellow.withAlphaComponent(0.6), width: 22)
        case .eraser: return PKEraserTool(.vector)
        }
    }

    var label: String {
        switch self {
        case .black: return "黑筆"
        case .red: return "紅筆"
        case .blue: return "藍筆"
        case .highlighter: return "螢光筆"
        case .eraser: return "橡皮擦"
        }
    }
}

/// 要新增或編輯的便利貼
struct StickyDraft: Identifiable {
    var sticky: Sticky
    var isNew: Bool
    var id: String { sticky.id }
}

// MARK: - 閱讀器畫面

struct PDFReaderView: View {
    let item: ReaderItem
    @Environment(\.dismiss) private var dismiss
    @State private var controller: ReaderController
    @State private var showNotes = false

    init(item: ReaderItem) {
        self.item = item
        _controller = State(initialValue: ReaderController(item: item))
    }

    var body: some View {
        NavigationStack {
            PDFKitView(controller: controller)
                .ignoresSafeArea(edges: .bottom)
                .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
                .navigationTitle(item.book.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") { close() }
                    }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(item.book.title).font(.headline).lineLimit(1)
                            if controller.pageCount > 0 {
                                Text("\(controller.currentPage + 1) / \(controller.pageCount)")
                                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showNotes = true } label: { Image(systemName: "list.bullet.rectangle") }
                            .accessibilityLabel("筆記")
                    }
                }
                .sheet(item: $controller.stickyDraft) { draft in
                    StickyEditor(draft: draft,
                                 onSave: { controller.saveSticky($0) },
                                 onDelete: { controller.deleteSticky(id: $0) })
                }
                .sheet(isPresented: $showNotes) {
                    NotesSheet(book: item.book, version: item.version, reader: controller) { page in
                        showNotes = false
                        controller.go(to: page)
                    }
                }
        }
        .onDisappear { controller.saveAll() }
    }

    private func close() {
        controller.saveAll()
        dismiss()
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if controller.mode == .ink { inkTools }
            if controller.mode == .sticky {
                Text("點頁面任何地方貼一張便利貼；點已經貼的便利貼可以修改").font(.footnote).foregroundStyle(.secondary)
            }
            Picker("模式", selection: $controller.mode) {
                ForEach(ReaderMode.allCases) { m in Label(m.rawValue, systemImage: m.icon).tag(m) }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.bar)
    }

    private var inkTools: some View {
        HStack(spacing: 14) {
            ForEach(InkChoice.allCases) { choice in
                Button { controller.ink = choice } label: { inkIcon(choice) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.label)
            }
            Spacer()
            Button { controller.undo() } label: { Image(systemName: "arrow.uturn.backward").font(.title3) }
                .disabled(!controller.canUndo)
                .accessibilityLabel("復原")
            Button { controller.redo() } label: { Image(systemName: "arrow.uturn.forward").font(.title3) }
                .disabled(!controller.canRedo)
                .accessibilityLabel("重做")
        }
    }

    @ViewBuilder
    private func inkIcon(_ choice: InkChoice) -> some View {
        let selected = controller.ink == choice
        ZStack {
            Circle().fill(selected ? Color.accentColor.opacity(0.18) : .clear)
            switch choice {
            case .black: Circle().fill(.black).frame(width: 20, height: 20)
            case .red: Circle().fill(.red).frame(width: 20, height: 20)
            case .blue: Circle().fill(.blue).frame(width: 20, height: 20)
            case .highlighter: Image(systemName: "highlighter").foregroundStyle(.yellow).font(.title3)
            case .eraser: Image(systemName: "eraser").font(.title3)
            }
        }
        .frame(width: 38, height: 38)
        .overlay(Circle().stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
    }
}

// MARK: - PDFView 包裝

private struct PDFKitView: UIViewRepresentable {
    let controller: ReaderController
    func makeUIView(context: Context) -> PDFView { controller.pdfView }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}

// MARK: - 控制器：PDF、手寫、便利貼

@MainActor
@Observable
final class ReaderController: NSObject {
    let item: ReaderItem
    @ObservationIgnored let pdfView = PDFView()

    var mode: ReaderMode = .read { didSet { applyMode() } }
    var ink: InkChoice = .black { didSet { canvases.values.forEach { $0.tool = ink.tool } } }
    var currentPage = 0
    var pageCount = 0
    var stickies: [Sticky] = []
    var stickyDraft: StickyDraft?
    private(set) var canUndo = false
    private(set) var canRedo = false

    @ObservationIgnored private var canvases: [Int: PKCanvasView] = [:]
    @ObservationIgnored private var drawings: [Int: PKDrawing] = [:]      // 每頁目前的手寫（含還沒存的）
    @ObservationIgnored private var dirtyPages: Set<Int> = []
    @ObservationIgnored private var undoStack: [(page: Int, drawing: PKDrawing)] = []
    @ObservationIgnored private var redoStack: [(page: Int, drawing: PKDrawing)] = []
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(item: ReaderItem) {
        self.item = item
        super.init()
        pdfView.backgroundColor = .secondarySystemBackground
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = true
        // 手寫層：每一頁疊一張透明畫布（要在設定文件之前指定）
        pdfView.pageOverlayViewProvider = self

        if let doc = PDFDocument(url: item.fileURL) {
            pdfView.document = doc
            pageCount = doc.pageCount
        }
        stickies = NoteStore.stickies(bookID: item.book.id, version: item.version)
        stickies.forEach(addAnnotation)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        pdfView.addGestureRecognizer(tap)

        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged),
                                               name: .PDFViewPageChanged, object: pdfView)
        let last = NoteStore.lastPage(bookID: item.book.id, version: item.version)
        if last > 0 {
            DispatchQueue.main.async { [weak self] in self?.go(to: last) }
        }
    }

    // MARK: 頁面

    func go(to page: Int) {
        guard let doc = pdfView.document, let p = doc.page(at: min(max(page, 0), doc.pageCount - 1)) else { return }
        pdfView.go(to: p)
    }

    @objc private func pageChanged() {
        guard let doc = pdfView.document, let page = pdfView.currentPage else { return }
        currentPage = doc.index(for: page)
    }

    // MARK: 模式

    private func applyMode() {
        let drawing = mode == .ink
        pdfView.isInMarkupMode = drawing
        canvases.values.forEach { $0.isUserInteractionEnabled = drawing }
        // 手寫時一指畫線、兩指捲動
        scrollView(in: pdfView)?.panGestureRecognizer.minimumNumberOfTouches = drawing ? 2 : 1
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        for sub in view.subviews {
            if let s = sub as? UIScrollView { return s }
            if let s = scrollView(in: sub) { return s }
        }
        return nil
    }

    // MARK: 手寫：復原 / 重做

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((last.page, drawings[last.page] ?? PKDrawing()))
        setDrawing(last.drawing, page: last.page)
        updateUndoState()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((next.page, drawings[next.page] ?? PKDrawing()))
        setDrawing(next.drawing, page: next.page)
        updateUndoState()
    }

    private func setDrawing(_ d: PKDrawing, page: Int) {
        drawings[page] = d
        dirtyPages.insert(page)
        if let canvas = canvases[page] {
            restoring = true
            canvas.drawing = d
            restoring = false
        }
        scheduleSave()
    }

    private func updateUndoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: 儲存

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveInk()
        }
    }

    private func saveInk() {
        for page in dirtyPages {
            NoteStore.saveDrawing(drawings[page] ?? PKDrawing(), bookID: item.book.id, version: item.version, page: page)
        }
        dirtyPages.removeAll()
    }

    func saveAll() {
        saveTask?.cancel()
        saveInk()
        NoteStore.saveLastPage(currentPage, bookID: item.book.id, version: item.version)
    }

    // MARK: 便利貼

    @objc private func handleTap(_ gr: UITapGestureRecognizer) {
        let point = gr.location(in: pdfView)
        guard let page = pdfView.page(for: point, nearest: true), let doc = pdfView.document else { return }
        let p = pdfView.convert(point, to: page)
        // 點到已經貼的便利貼：編輯
        if let hit = page.annotations.first(where: { $0.userName != nil && $0.bounds.insetBy(dx: -8, dy: -8).contains(p) }),
           let sticky = stickies.first(where: { $0.id == hit.userName }) {
            stickyDraft = StickyDraft(sticky: sticky, isNew: false)
            return
        }
        guard mode == .sticky else { return }
        stickyDraft = StickyDraft(sticky: Sticky(page: doc.index(for: page), x: p.x, y: p.y, text: ""), isNew: true)
    }

    func saveSticky(_ sticky: Sticky) {
        var s = sticky
        s.updated = Date()
        if let i = stickies.firstIndex(where: { $0.id == s.id }) { stickies[i] = s } else { stickies.append(s) }
        removeAnnotation(id: s.id)
        addAnnotation(s)
        NoteStore.saveStickies(stickies, bookID: item.book.id, version: item.version)
    }

    func deleteSticky(id: String) {
        stickies.removeAll { $0.id == id }
        removeAnnotation(id: id)
        NoteStore.saveStickies(stickies, bookID: item.book.id, version: item.version)
    }

    private func addAnnotation(_ s: Sticky) {
        guard let page = pdfView.document?.page(at: s.page) else { return }
        let a = PDFAnnotation(bounds: CGRect(x: s.x - 12, y: s.y - 12, width: 24, height: 24), forType: .text, withProperties: nil)
        a.iconType = .note
        a.color = .systemYellow
        a.contents = s.text
        a.userName = s.id
        page.addAnnotation(a)
    }

    private func removeAnnotation(id: String) {
        guard let doc = pdfView.document else { return }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for a in page.annotations where a.userName == id { page.removeAnnotation(a) }
        }
    }
}

extension ReaderController: @preconcurrency PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        guard let doc = view.document else { return nil }
        let index = doc.index(for: page)
        let canvas = canvases[index] ?? PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.tool = ink.tool
        canvas.delegate = self
        canvas.tag = index
        canvas.isUserInteractionEnabled = mode == .ink
        if drawings[index] == nil {
            drawings[index] = NoteStore.drawing(bookID: item.book.id, version: item.version, page: index) ?? PKDrawing()
        }
        restoring = true
        canvas.drawing = drawings[index] ?? PKDrawing()
        restoring = false
        canvases[index] = canvas
        return canvas
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        guard let canvas = overlayView as? PKCanvasView else { return }
        drawings[canvas.tag] = canvas.drawing
        canvases[canvas.tag] = nil
    }
}

extension ReaderController: @preconcurrency PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !restoring else { return }
        let page = canvasView.tag
        undoStack.append((page, drawings[page] ?? PKDrawing()))
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
        drawings[page] = canvasView.drawing
        dirtyPages.insert(page)
        updateUndoState()
        scheduleSave()
    }
}

extension ReaderController: @preconcurrency UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

// MARK: - 便利貼編輯

struct StickyEditor: View {
    @Environment(\.dismiss) private var dismiss
    let draft: StickyDraft
    let onSave: (Sticky) -> Void
    let onDelete: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(draft: StickyDraft, onSave: @escaping (Sticky) -> Void, onDelete: @escaping (String) -> Void) {
        self.draft = draft
        self.onSave = onSave
        self.onDelete = onDelete
        _text = State(initialValue: draft.sticky.text)
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .padding(12)
                .background(Color.yellow.opacity(0.18))
                .navigationTitle("第 \(draft.sticky.page + 1) 頁的便利貼")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("儲存") {
                            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if t.isEmpty {
                                if !draft.isNew { onDelete(draft.sticky.id) }
                            } else {
                                var s = draft.sticky
                                s.text = t
                                onSave(s)
                            }
                            dismiss()
                        }
                    }
                    if !draft.isNew {
                        ToolbarItem(placement: .bottomBar) {
                            Button("刪除這張便利貼", role: .destructive) {
                                onDelete(draft.sticky.id)
                                dismiss()
                            }
                        }
                    }
                }
                .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}
