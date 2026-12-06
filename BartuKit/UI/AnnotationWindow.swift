import AppKit
import SwiftUI

/// Separate window for marking up a screenshot (or any image on the
/// shelf). A normal, activating window: annotating is focused work, so it
/// doesn't live in the island. Everything stays on this Mac.
@MainActor
final class AnnotationWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [AnnotationWindowController] = []

    /// Opens `url` for annotation. `save` receives the annotated PNG.
    @discardableResult
    static func show(_ url: URL, save: @escaping (Data, String) -> Void) -> AnnotationDocument? {
        guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let document = AnnotationDocument(image: image, sourceURL: url)
        let controller = AnnotationWindowController(document: document, save: save)
        open.append(controller)
        NSApp.activate()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return document
    }

    #if DEBUG
    static var lastWindowNumber: Int? { open.last?.window?.windowNumber }
    static func closeAll() { open.forEach { $0.close() } }
    #endif

    private init(document: AnnotationDocument, save: @escaping (Data, String) -> Void) {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let imageSize = document.size
        let scale = min(1, (screen.width * 0.7) / imageSize.width, (screen.height * 0.7 - 60) / imageSize.height)
        let content = CGSize(width: max(860, imageSize.width * scale), height: max(360, imageSize.height * scale + 60))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: content),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = document.sourceURL?.lastPathComponent ?? "Annotate"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        let baseName = document.sourceURL.map { ($0.lastPathComponent as NSString).deletingPathExtension } ?? "Screenshot"
        window.contentView = NSHostingView(rootView: AnnotationEditorView(
            document: document,
            onSave: { [weak self] data in
                save(data, baseName + " (annotated)")
                self?.close()
            }
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
    }
}

struct AnnotationEditorView: View {
    @Bindable var document: AnnotationDocument
    let onSave: (Data) -> Void

    @State private var composited: CGImage?
    @State private var note: String?
    /// One drag = one mark (single-click tools place once per press).
    @State private var dragging = false
    @State private var typedText = ""
    @SwiftUI.FocusState private var textFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 12)
                .padding(.top, 30)
                .padding(.bottom, 8)
            GeometryReader { proxy in
                let size = document.size
                let scale = min(proxy.size.width / size.width, proxy.size.height / size.height)
                let fitted = CGSize(width: size.width * scale, height: size.height * scale)
                ZStack {
                    Image(decorative: composited ?? document.image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                    Canvas { context, _ in
                        guard let draft = document.draft else { return }
                        context.withCGContext { cg in
                            cg.scaleBy(x: scale, y: scale)
                            AnnotationRenderer.draw(draft, in: cg, source: document.image)
                        }
                    }
                }
                .frame(width: fitted.width, height: fitted.height)
                .overlay(alignment: .topLeading) {
                    if let point = document.pendingTextPoint {
                        TextField("Text", text: $typedText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                            .focused($textFieldFocused)
                            .offset(x: point.x * scale, y: point.y * scale)
                            .onSubmit(commitText)
                            .onExitCommand { typedText = ""; document.cancelText() }
                            .onAppear { textFieldFocused = true }
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                        if !dragging {
                            dragging = true
                            if document.pendingTextPoint != nil { commitText() }
                            document.begin(at: point)
                        } else {
                            document.extend(to: point)
                        }
                    }
                    .onEnded { _ in
                        dragging = false
                        document.end()
                    })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(12)
            .background(Color(white: 0.12))
        }
        .frame(minWidth: 860, minHeight: 360)
        .onAppear(perform: recomposite)
        .onChange(of: document.marks) { _, _ in recomposite() }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Tool", selection: $document.tool) {
                ForEach(AnnotationMark.Tool.allCases) { tool in
                    Image(systemName: tool.symbol).help(tool.title).tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            HStack(spacing: 4) {
                ForEach(AnnotationColor.allCases) { color in
                    Button { document.color = color } label: {
                        Circle().fill(Color(nsColor: color.nsColor))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.white.opacity(document.color == color ? 0.9 : 0.25), lineWidth: document.color == color ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.rawValue.capitalized)
                    .accessibilityAddTraits(document.color == color ? .isSelected : [])
                }
            }
            .opacity(document.tool.ignoresColor ? 0.35 : 1)
            .disabled(document.tool.ignoresColor)
            Divider().frame(height: 18)
            Button { document.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!document.canUndo).keyboardShortcut("z", modifiers: .command).help("Undo")
            Button { document.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!document.canRedo).keyboardShortcut("z", modifiers: [.command, .shift]).help("Redo")
            Spacer(minLength: 8)
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary).transition(.opacity)
            }
            frameMenu
            Button(action: copyText) { Label("Copy Text", systemImage: "text.viewfinder").labelStyle(.iconOnly) }
                .help("Recognize text in the image on this Mac and copy it")
            Button(action: copyImage) { Label("Copy Image", systemImage: "doc.on.doc").labelStyle(.iconOnly) }
                .keyboardShortcut("c", modifiers: .command)
                .help("Copy the image (⌘C)")
            Button("Save to Shelf") {
                if let data = exportedPNG() { onSave(data) }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
            .fixedSize()
        }
        .controlSize(.regular)
    }

    /// Background + padding for the exported image (the editor shows the
    /// screenshot itself; the frame is added on Copy / Save).
    private var frameMenu: some View {
        Menu {
            Picker("Background", selection: $document.frame.background) {
                ForEach(ExportFrame.Background.allCases) { Text($0.title).tag($0) }
            }
            Picker("Padding", selection: $document.frame.padding) {
                ForEach(ExportFrame.Padding.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!document.frame.isActive)
        } label: {
            Label(document.frame.isActive ? document.frame.background.title : "Frame", systemImage: "square.on.square")
        }
        .fixedSize()
        .help("Add a background and padding when copying or saving")
    }

    private func commitText() {
        document.placeText(typedText)
        typedText = ""
    }

    private func recomposite() {
        composited = document.marks.isEmpty ? nil : AnnotationRenderer.render(document.image, marks: document.marks)
    }

    private func exportedPNG() -> Data? {
        let image = document.marks.isEmpty ? document.image : (composited ?? AnnotationRenderer.render(document.image, marks: document.marks))
        return image.flatMap { AnnotationRenderer.framed($0, frame: document.frame) }.flatMap(AnnotationRenderer.pngData)
    }

    private func copyImage() {
        guard let data = exportedPNG() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
        flash("Copied")
    }

    private func copyText() {
        let image = composited ?? document.image
        Task.detached(priority: .userInitiated) {
            let text = CaptureService.recognizeText(in: image)
            await MainActor.run {
                guard let text, !text.isEmpty else { return flash("No text found") }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                flash("Copied \(text.count) characters")
            }
        }
    }

    private func flash(_ text: String) {
        withAnimation { note = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { note = nil }
        }
    }
}
