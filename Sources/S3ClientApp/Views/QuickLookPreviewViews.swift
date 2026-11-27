import AppKit
import PDFKit
import QuickLookUI
import SwiftUI

/// Thread-safe coordinator managing macOS's native floating Quick Look preview panel (Spacebar / "大窗预览").
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, @unchecked Sendable {
    static let shared = QuickLookCoordinator()

    private let lock = NSLock()
    private var previewURLBox: NSURL?

    var currentURL: URL? {
        lock.lock()
        let url = previewURLBox as URL?
        lock.unlock()
        return url
    }

    @MainActor
    func show(url: URL, toggleIfSameAndVisible: Bool = false) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if toggleIfSameAndVisible && panel.isVisible && currentURL == url {
            panel.orderOut(nil)
            return
        }

        lock.lock()
        previewURLBox = url as NSURL
        lock.unlock()

        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        lock.lock()
        let hasItem = previewURLBox != nil
        lock.unlock()
        return hasItem ? 1 : 0
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        lock.lock()
        let item = previewURLBox
        lock.unlock()
        return item
    }
}

/// Native PDFKit inline viewer for `.pdf` files in the right Inspector pane.
struct PDFKitInlineView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = .textBackgroundColor
        pdfView.document = PDFDocument(url: url)
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}

/// Native Quick Look inline viewer for Word / Excel / PowerPoint / Pages / Numbers / Keynote / Media.
struct QuickLookInlineView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let previewView = QLPreviewView(frame: .zero, style: .normal)!
        previewView.shouldCloseWithWindow = false
        previewView.autostarts = false
        previewView.previewItem = url as NSURL
        return previewView
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        if (nsView.previewItem as? URL) != url {
            nsView.previewItem = url as NSURL
        }
    }

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: ()) {
        nsView.previewItem = nil
        nsView.close()
    }
}
