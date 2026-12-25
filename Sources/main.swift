import AppKit
import UniformTypeIdentifiers
import WebKit

private let appName = "Markdown Reader"
private let markdownExtensions = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext"]
private let readerPage = URL(string: "mdreader://app/index.html")!

private func isMarkdown(_ url: URL) -> Bool {
    markdownExtensions.contains(url.pathExtension.lowercased())
}

private struct MarkdownFile {
    let url: URL
    let text: String

    init(url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw ReaderError("Choose a regular Markdown file.")
        }
        guard (values.fileSize ?? 0) <= 12_000_000 else {
            throw ReaderError("This file is larger than the 12 MB reading limit.")
        }

        let data = try Data(contentsOf: url)
        let encoding: String.Encoding
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16
        } else {
            encoding = .utf8
        }

        guard let decoded = String(data: data, encoding: encoding), !decoded.contains("\0") else {
            throw ReaderError("This file could not be read as UTF-8 or UTF-16 text.")
        }
        self.url = url
        self.text = decoded.hasPrefix("\u{FEFF}") ? String(decoded.dropFirst()) : decoded
    }
}

private struct ReaderError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

private final class ReaderResources: NSObject, WKURLSchemeHandler {
    private static let imageTypes = [
        "avif": "image/avif", "bmp": "image/bmp", "gif": "image/gif", "heic": "image/heic",
        "ico": "image/x-icon", "jpeg": "image/jpeg", "jpg": "image/jpeg", "png": "image/png",
        "svg": "image/svg+xml", "tif": "image/tiff", "tiff": "image/tiff", "webp": "image/webp"
    ]
    private static let webTypes = [
        "css": "text/css", "html": "text/html", "js": "text/javascript", "png": "image/png"
    ]
    private var folder: URL?
    private var imageToken = UUID().uuidString

    func updateDocument(_ url: URL) -> String {
        folder = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        imageToken = UUID().uuidString
        return imageToken
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let (file, mime) = resource(for: url),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) <= 30_000_000,
              let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        // The same local page serves scripts and styles. File contents have a separate image scheme.
        let encoding = mime.hasPrefix("text/") ? "utf-8" : nil
        task.didReceive(URLResponse(
            url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: encoding
        ))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func resource(for url: URL) -> (URL, String)? {
        if url.scheme == "mdreader", url.host == "app",
           let resources = Bundle.main.resourceURL {
            let path = String(url.path.dropFirst())
            guard path == "index.html" || path == "reader.css" || path == "reader.js" ||
                ((path.hasPrefix("vendor/") || path.hasPrefix("icons/")) && !path.contains("..")) else { return nil }
            let file = resources.appendingPathComponent(path)
            guard let mime = Self.webTypes[file.pathExtension] else { return nil }
            return (file, mime)
        }

        guard url.scheme == "mdimage", url.host == "document",
              let folder,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.path == "/" + imageToken,
              let path = parts.queryItems?.first(where: { $0.name == "path" })?.value,
              !path.hasPrefix("/"),
              let relative = URL(string: path, relativeTo: URL(fileURLWithPath: folder.path, isDirectory: true)),
              relative.isFileURL else { return nil }

        let file = relative.absoluteURL.resolvingSymlinksInPath().standardizedFileURL
        guard file.pathComponents.starts(with: folder.pathComponents),
              let mime = Self.imageTypes[file.pathExtension.lowercased()] else { return nil }
        return (file, mime)
    }
}

private final class ReaderWebView: WKWebView {
    var receiveFiles: (([URL]) -> Void)?

    private func markdownFiles(in info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]
        return (urls ?? []).filter(isMarkdown)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let available = !markdownFiles(in: sender).isEmpty
        evaluateJavaScript("reader.setDropTarget(\(available))")
        return available ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        markdownFiles(in: sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        evaluateJavaScript("reader.setDropTarget(false)")
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !markdownFiles(in: sender).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        evaluateJavaScript("reader.setDropTarget(false)")
        let urls = markdownFiles(in: sender)
        guard !urls.isEmpty else { return false }
        receiveFiles?(urls)
        return true
    }
}

private final class ReaderWindow: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private let resources = ReaderResources()
    private let webView: ReaderWebView
    private weak var app: ReaderApp?
    private var pageReady = false
    private var fragment: String?
    private(set) var file: MarkdownFile?

    init(app: ReaderApp) {
        self.app = app
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(resources, forURLScheme: "mdreader")
        configuration.setURLSchemeHandler(resources, forURLScheme: "mdimage")
        webView = ReaderWebView(frame: .zero, configuration: configuration)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = appName
        window.contentMinSize = NSSize(width: 490, height: 360)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.center()
        super.init(window: window)

        window.delegate = self
        webView.navigationDelegate = self
        webView.registerForDraggedTypes([.fileURL])
        webView.receiveFiles = { [weak app] urls in app?.openFiles(urls) }
        configuration.userContentController.add(self, name: "reader")
        webView.load(URLRequest(url: readerPage))
    }

    required init?(coder: NSCoder) { nil }

    func display(_ file: MarkdownFile, fragment: String? = nil, preservePosition: Bool = false) {
        self.file = file
        self.fragment = fragment
        window?.setTitleWithRepresentedFilename(file.url.path)
        window?.subtitle = file.url.deletingLastPathComponent().lastPathComponent
        window?.representedURL = file.url
        if pageReady { showDocument(preservePosition: preservePosition) }
    }

    func jump(to fragment: String) {
        self.fragment = fragment
        guard pageReady else { return }
        webView.callAsyncJavaScript(
            "reader.jump(fragment)", arguments: ["fragment": fragment], in: nil, in: .page
        )
        self.fragment = nil
    }

    func run(_ command: String) {
        guard pageReady else { return }
        webView.callAsyncJavaScript(
            "reader.command(command)", arguments: ["command": command], in: nil, in: .page
        )
    }

    func reload() {
        guard let url = file?.url else { return }
        do {
            display(try MarkdownFile(url: url), preservePosition: true)
        } catch {
            presentError(error)
        }
    }

    private func showDocument(preservePosition: Bool = false) {
        guard let file else { return }
        let token = resources.updateDocument(file.url)
        webView.callAsyncJavaScript(
            "reader.showDocument(documentData)",
            arguments: ["documentData": [
                "name": file.url.lastPathComponent,
                "text": file.text,
                "imageToken": token,
                "fragment": fragment ?? "",
                "preservePosition": preservePosition
            ]],
            in: nil, in: .page
        ) { [weak self] result in
            if case let .failure(error) = result { self?.presentError(error) }
        }
        fragment = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        showDocument()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageReady = false
        webView.load(URLRequest(url: readerPage))
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == readerPage ? .allow : .cancel)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url == readerPage,
              let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        switch action {
        case "open":
            app?.openPanel(nil)
        case "reload":
            reload()
        case "copy":
            if let text = body["value"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case "link":
            if let link = body["value"] as? String { openLink(link) }
        default:
            break
        }
    }

    private func openLink(_ link: String) {
        guard let file, let url = URL(string: link, relativeTo: file.url)?.absoluteURL else { return }
        switch url.scheme?.lowercased() {
        case "https", "http", "mailto":
            NSWorkspace.shared.open(url)
        case "file":
            guard !link.hasPrefix("//"), isMarkdown(url),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.host == nil || components.host == "" || components.host == "localhost" else { return }
            app?.openFiles([URL(fileURLWithPath: url.path)], fragment: url.fragment)
        default:
            break
        }
    }

    func windowWillClose(_ notification: Notification) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
        app?.remove(self)
    }
}

private final class ReaderApp: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var windows: [ReaderWindow] = []
    private var activeWindow: ReaderWindow? { NSApp.keyWindow?.windowController as? ReaderWindow }

    func applicationWillFinishLaunching(_ notification: Notification) {
        makeMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if windows.isEmpty { makeWindow().showWindow(nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows, windows.isEmpty { makeWindow().showWindow(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openFiles(urls)
    }

    func openFiles(_ urls: [URL], fragment: String? = nil) {
        for url in urls where url.isFileURL {
            let url = url.standardizedFileURL
            let resolvedURL = url.resolvingSymlinksInPath()
            if let existing = windows.first(where: { $0.file?.url.resolvingSymlinksInPath() == resolvedURL }) {
                if let fragment { existing.jump(to: fragment) }
                existing.showWindow(nil)
                continue
            }

            do {
                let file = try MarkdownFile(url: url)
                let reader = windows.first(where: { $0.file == nil }) ?? makeWindow()
                reader.display(file, fragment: fragment)
                reader.showWindow(nil)
            } catch {
                NSApp.presentError(error)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openPanel(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = "Open Markdown"
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = markdownExtensions.compactMap { UTType(filenameExtension: $0, conformingTo: .text) }
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .OK { self?.openFiles(panel.urls) }
        }
        if let window = activeWindow?.window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func remove(_ reader: ReaderWindow) {
        windows.removeAll { $0 === reader }
    }

    private func makeWindow() -> ReaderWindow {
        let reader = ReaderWindow(app: self)
        if let previous = windows.last?.window {
            let anchor = NSPoint(x: previous.frame.minX + 22, y: previous.frame.maxY - 22)
            reader.window?.cascadeTopLeft(from: anchor)
        }

        windows.append(reader)
        return reader
    }

    @objc private func reload(_ sender: Any?) { activeWindow?.reload() }
    @objc private func preview(_ sender: Any?) { activeWindow?.run("preview") }
    @objc private func source(_ sender: Any?) { activeWindow?.run("source") }
    @objc private func outline(_ sender: Any?) { activeWindow?.run("outline") }
    @objc private func find(_ sender: Any?) { activeWindow?.run("find") }
    @objc private func findNext(_ sender: Any?) { activeWindow?.run("findNext") }
    @objc private func findPrevious(_ sender: Any?) { activeWindow?.run("findPrevious") }
    @objc private func reveal(_ sender: Any?) {
        if let url = activeWindow?.file?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(openPanel(_:)) || activeWindow?.file != nil
    }

    private func makeMenus() {
        let menuBar = NSMenu()
        NSApp.mainMenu = menuBar

        func submenu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: name)
            item.submenu = menu
            menuBar.addItem(item)
            return menu
        }

        func command(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }

        let app = submenu(appName)
        app.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("File")
        file.addItem(command("Open…", #selector(openPanel(_:)), "o"))
        file.addItem(command("Reveal in Finder", #selector(reveal(_:))))
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu("Edit")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(command("Find…", #selector(find(_:)), "f"))
        edit.addItem(command("Find Next", #selector(findNext(_:)), "g"))
        edit.addItem(command("Find Previous", #selector(findPrevious(_:)), "g"))
        edit.items.last?.keyEquivalentModifierMask = [.command, .shift]

        let view = submenu("View")
        view.addItem(command("Preview", #selector(preview(_:)), "1"))
        view.addItem(command("Source", #selector(source(_:)), "2"))
        view.addItem(command("Show or Hide Outline", #selector(outline(_:)), "0"))
        view.addItem(.separator())
        view.addItem(command("Reload File", #selector(reload(_:)), "r"))
        view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]

        let window = submenu("Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
    }
}

let application = NSApplication.shared
private let delegate = ReaderApp()
application.setActivationPolicy(.regular)
application.delegate = delegate
application.run()
