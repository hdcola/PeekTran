import AppKit
import Combine
import PDFKit
import PeekTranCore
import SwiftUI

/// The side-by-side view of a layout-preserving translation: the original's chosen pages on the left, the translation (or the
/// state of the page) on the right. It follows the run: a page shows up on the right as soon as it is done.
@MainActor
final class CompareModel: ObservableObject {
    let session: PDFLayoutSession
    let documents: PDFCompareDocuments
    @Published private(set) var revision = 0
    @Published var currentIndex = 0
    /// Moves both sides to a page (by index). Set by the split view; a plain call, not state: state that a view update reads
    /// and the same update changes makes SwiftUI update again and again (the main thread spun at 100% when the window closed).
    var jumper: ((Int) -> Void)?
    func jump(to index: Int) { jumper?(index) }
    @Published var fitToWidth = true
    /// Where the window opens; it is applied once the views have been laid out.
    private(set) var startIndex = 0
    private var observer: AnyCancellable?

    init?(session: PDFLayoutSession, page: Int?) {
        guard let documents = session.makeCompareDocuments() else { return nil }
        self.session = session
        self.documents = documents
        // Opens on the page asked for, else the page being worked on, else the first one.
        if let page, let index = documents.pages.firstIndex(of: page) {
            currentIndex = index
        } else if let index = documents.pages.firstIndex(where: { session.compareStatus(page: $0) == .working }) {
            currentIndex = index
        }
        startIndex = currentIndex
        observer = session.$compareRevision.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }
    }

    private func refresh() {
        documents.update(statuses: session.compareStatuses(), translated: session.previews)
        revision += 1
    }

    var pageCount: Int { documents.pages.count }
    var currentPageNumber: Int { documents.pages.indices.contains(currentIndex) ? documents.pages[currentIndex] : 0 }
    var currentStatus: CompareStatus { session.compareStatus(page: currentPageNumber) }
    var readyCount: Int { documents.pages.filter { session.compareStatus(page: $0).isDone }.count }
}

struct CompareView: View {
    @ObservedObject var model: CompareModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                header("Original").frame(maxWidth: .infinity)
                Divider().frame(height: 22)
                header("Translation").frame(maxWidth: .infinity)
            }
            Divider()
            CompareSplitView(model: model)
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.caption).foregroundStyle(.secondary).frame(height: 22)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button { model.jump(to: max(0, model.currentIndex - 1)) } label: { Image(systemName: "chevron.left") }
                .disabled(model.currentIndex <= 0).help(Text("Previous page"))
            Button { model.jump(to: min(model.pageCount - 1, model.currentIndex + 1)) } label: { Image(systemName: "chevron.right") }
                .disabled(model.currentIndex >= model.pageCount - 1).help(Text("Next page"))
            Text("Page \(String(model.currentPageNumber)) · \(model.currentIndex + 1) of \(model.pageCount)").monospacedDigit()
            statusChip
            Spacer()
            Text("\(model.readyCount) of \(model.pageCount) pages done").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Button("Fit Width") { model.fitToWidth = true }
        }
        .padding(8)
    }

    @ViewBuilder private var statusChip: some View {
        let status = model.currentStatus
        Text(status.title)
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(color(status).opacity(0.2)))
            .overlay(Capsule().strokeBorder(color(status).opacity(0.6)))
            .lineLimit(1)
            .accessibilityLabel(Text("Page status: \(status.title)"))
    }

    private func color(_ status: CompareStatus) -> Color {
        switch status {
        case .waiting: return .gray
        case .working: return .blue
        case .translated: return .green
        case .partial: return .orange
        case .keptOriginal: return .yellow
        case .failed: return .red
        }
    }
}

/// Two PDFViews side by side. They show pages of the same size, so the same scale and the same place in the document line
/// them up; scrolling, zooming and page changes on either side are copied to the other, and a resize keeps both fitted.
private struct CompareSplitView: NSViewRepresentable {
    @ObservedObject var model: CompareModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSView {
        let container = LayoutNotifyingStackView()
        container.orientation = .horizontal
        container.distribution = .fillEqually
        container.spacing = 1
        let c = context.coordinator
        for view in [c.left, c.right] {
            view.autoScales = true
            view.displayMode = .singlePageContinuous
            view.displayDirection = .vertical
            view.displaysPageBreaks = true
            container.addArrangedSubview(view)
        }
        c.left.document = model.documents.left
        c.right.document = model.documents.right
        c.generation = model.documents.generation
        c.pendingIndex = model.startIndex
        model.jumper = { [weak c] index in c?.jump(to: index) }
        container.onLayout = { [weak c] size in c?.containerLaidOut(size) }
        c.start()
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        c.model = model
        if c.generation != model.documents.generation { c.swapRightDocument() }
        if model.fitToWidth, !c.left.autoScales {
            c.left.autoScales = true; c.right.autoScales = true
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: CompareModel
        let left = PDFView(), right = PDFView()
        var generation = -1
        /// A page to show once the views have a size (going there earlier is lost when they lay out).
        var pendingIndex: Int?
        private var settling = false
        private var syncing = false
        private var tokens: [NSObjectProtocol] = []

        init(model: CompareModel) { self.model = model }

        deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }

        func start() {
            let center = NotificationCenter.default
            for (view, other) in [(left, right), (right, left)] {
                tokens.append(center.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) { [weak self, weak view, weak other] _ in
                    MainActor.assumeIsolated { if let view, let other { self?.copyScale(from: view, to: other) } }
                })
                tokens.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
                    MainActor.assumeIsolated { if let view { self?.pageChanged(in: view) } }
                })
            }
            // The scroll views exist once the documents are laid out.
            DispatchQueue.main.async { [weak self] in self?.hookScrolling() }
        }

        private func hookScrolling() {
            for (view, other) in [(left, right), (right, left)] {
                guard let scroll = view.documentView?.enclosingScrollView else { continue }
                scroll.contentView.postsBoundsChangedNotifications = true
                tokens.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) {
                    [weak self, weak view, weak other] _ in
                    MainActor.assumeIsolated { if let view, let other { self?.copyPlace(from: view, to: other) } }
                })
            }
        }

        private func copyScale(from view: PDFView, to other: PDFView) {
            guard !syncing, !settling, abs(view.scaleFactor - other.scaleFactor) > 0.0005 else { return }
            syncing = true
            defer { syncing = false }
            if !view.autoScales { other.autoScales = false; other.scaleFactor = view.scaleFactor; if model.fitToWidth { model.fitToWidth = false } }
            copyPlaceUnguarded(from: view, to: other)
        }

        private func copyPlace(from view: PDFView, to other: PDFView) {
            guard !syncing, !settling else { return }
            syncing = true
            defer { syncing = false }
            copyPlaceUnguarded(from: view, to: other)
        }

        private func copyPlaceUnguarded(from view: PDFView, to other: PDFView) {
            guard let here = view.currentDestination,
                  let there = model.documents.destination(on: view === left ? .right : .left, matching: here) else { return }
            other.go(to: there)
        }

        private func pageChanged(in view: PDFView) {
            guard view === left, !settling, let page = view.currentPage, let index = model.documents.index(of: page) else { return }
            if model.currentIndex != index { model.currentIndex = index }
        }

        /// The right side is a new document each time a page changed: show it where the left side is.
        func swapRightDocument() {
            syncing = true
            let place = left.currentDestination
            generation = model.documents.generation
            right.document = model.documents.right
            if !left.autoScales { right.autoScales = false; right.scaleFactor = left.scaleFactor }
            syncing = false
            guard let place, let there = model.documents.destination(on: .right, matching: place) else { return }
            syncing = true
            right.go(to: there)
            syncing = false
        }

        /// Publishes only a real change, and never from inside a view update (`jump` is called from buttons and after layout).
        private func setCurrentIndex(_ index: Int) {
            if model.currentIndex != index { model.currentIndex = index }
        }

        func containerLaidOut(_ size: CGSize) {
            guard size.width > 1, size.height > 1, let index = pendingIndex else { return }
            pendingIndex = nil
            DispatchQueue.main.async { [weak self] in self?.jump(to: index) }
        }

        /// Goes to a page on both sides and keeps them there while the views settle (fitting the width changes the scale and the
        /// places, which must not pull the sides, or the page number, somewhere else).
        func jump(to index: Int) {
            guard left.bounds.width > 1 else { pendingIndex = index; return }
            settling = true
            setCurrentIndex(index)
            go(to: index)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.go(to: index)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.go(to: index)
                    self.settling = false
                    self.setCurrentIndex(index)
                }
            }
        }

        private func go(to index: Int) {
            guard let page = left.document?.page(at: index), let target = right.document?.page(at: index) else { return }
            syncing = true
            defer { syncing = false }
            let top = page.bounds(for: .cropBox).maxY
            left.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: top)))
            right.go(to: PDFDestination(page: target, at: CGPoint(x: 0, y: top)))
        }
    }
}

/// Says when it has been laid out, so the windows' first page can be set after the views have their size.
private final class LayoutNotifyingStackView: NSStackView {
    var onLayout: ((CGSize) -> Void)?
    override func layout() {
        super.layout()
        onLayout?(bounds.size)
    }
}
