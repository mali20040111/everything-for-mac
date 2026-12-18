import AppKit
import PDFKit
import QuickLookThumbnailing
import ImageIO
import MacEverythingCore

private final class PreviewTextView: NSTextView {
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?(); return }
        super.keyDown(with: event)
    }
}

private final class PreviewCopyButton: FlippedView {
    var onPress: (() -> Void)?
    private let iconView = NSImageView(frame: .zero)
    private let label = Theme.label(11, .medium, .secondaryLabelColor)
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    private var labelWidth: CGFloat { ceil(label.fittingSize.width) }
    var desiredWidth: CGFloat {
        8 + 12 + 4 + labelWidth + 8
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        iconView.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        iconView.contentTintColor = .secondaryLabelColor
        label.stringValue = L10n.text("hint.copyPath")
        toolTip = L10n.text("hint.copyPath") + " (⌥⌘C)"
        addSubview(iconView)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func localize() {
        label.stringValue = L10n.text("hint.copyPath")
        toolTip = L10n.text("hint.copyPath") + " (⌥⌘C)"
        needsLayout = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(tracking!)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onPress?() }
    }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: 8, y: (bounds.height - 12) / 2, width: 12, height: 12)
        let textW = max(0, min(labelWidth, bounds.width - 30))
        label.frame = NSRect(x: 24, y: (bounds.height - 15) / 2, width: textW, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = pressed ? 0.14 : (hovered ? 0.09 : 0.05)
        NSColor.labelColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
}

/// Hybrid right-hand preview pane supporting images, PDFs, code/Markdown/config text,
/// folders, archives, Quick Look thumbnails, and AI conversation transcripts.
final class PreviewPane: FlippedView {
    var onCopyPath: ((String) -> Void)?
    var onEscape: (() -> Void)?

    private let contentContainer = FlippedView(frame: .zero)
    private let imageView = NSImageView(frame: .zero)
    private let scrollView = NSScrollView(frame: .zero)
    private let textView = PreviewTextView(frame: .zero)
    private let emptyLabel = Theme.label(12, .regular, .tertiaryLabelColor)
    private let metaSeparator = SeparatorView()
    private let titleLabel = Theme.label(13, .semibold, .labelColor)
    private let subtitleLabel = Theme.label(11.5, .regular, .secondaryLabelColor)
    private let pathLabel = Theme.label(11, .regular, .tertiaryLabelColor)
    private let copyPathButton = PreviewCopyButton(frame: .zero)

    private var currentCopyablePath: String?

    private final class CachedImagePreview {
        let image: NSImage
        let subtitlePrefix: String?
        init(image: NSImage, subtitlePrefix: String?) {
            self.image = image
            self.subtitlePrefix = subtitlePrefix
        }
    }

    private let ioQueue = DispatchQueue(label: "com.mali.maceverything.preview", qos: .userInitiated)
    private let imageCache: NSCache<NSString, CachedImagePreview> = {
        let cache = NSCache<NSString, CachedImagePreview>()
        cache.countLimit = 24
        return cache
    }()
    private let stateLock = NSLock()
    private var generation = 0
    private var activeThumbnailRequest: QLThumbnailGenerator.Request?
    private var pendingWork: DispatchWorkItem?
    private var currentKey: String?
    private var lastFileItem: ResultItem?
    private var lastTopic: (item: AdditionalSearchItem, loader: ((@escaping (String, [String]) -> Void) -> Void)?)?

    private func nextToken() -> Int {
        stateLock.lock()
        generation += 1
        let token = generation
        let request = activeThumbnailRequest
        activeThumbnailRequest = nil
        stateLock.unlock()
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        return token
    }

    private func isCurrent(_ token: Int) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return generation == token
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "icns", "ico", "avif", "svg"
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "jar", "war", "ipa", "apk", "tar", "tgz"
    ]
    private static let textExtensions: Set<String> = [
        "swift", "c", "h", "m", "mm", "cpp", "hpp", "cc", "cxx", "rs", "go", "py", "rb", "java", "kt", "kts",
        "js", "jsx", "mjs", "cjs", "ts", "tsx", "vue", "svelte", "astro", "php", "lua", "r", "pl", "dart", "cs",
        "html", "htm", "css", "scss", "less", "xml", "plist", "sql", "graphql", "proto",
        "json", "jsonl", "ndjson", "yaml", "yml", "toml", "ini", "cfg", "conf", "env", "properties",
        "sh", "zsh", "bash", "fish", "bat", "ps1", "awk", "sed", "cmake", "gradle", "podspec", "xcconfig",
        "md", "markdown", "rst", "adoc", "tex", "txt", "log", "csv", "tsv", "diff", "patch", "pbtxt", "lock"
    ]
    private static let textFilenames: Set<String> = [
        "dockerfile", "makefile", "rakefile", "gemfile", "podfile", "procfile", "vagrantfile",
        "readme", "license", "copying", "changelog", "authors", "todo", "cmakelists.txt",
        ".gitignore", ".gitattributes", ".gitmodules", ".dockerignore", ".editorconfig",
        ".zshrc", ".bashrc", ".bash_profile", ".zprofile", ".profile", ".vimrc", ".npmrc", ".nvmrc", ".env"
    ]
    private static let codeKeywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "import", "return", "guard",
        "if", "else", "for", "while", "switch", "case", "break", "continue", "try", "catch", "throw", "throws",
        "async", "await", "public", "private", "internal", "static", "final", "override", "init", "deinit",
        "def", "from", "lambda", "yield", "with", "as", "pass", "None", "True", "False",
        "function", "const", "export", "default", "interface", "type", "new", "this", "null", "undefined",
        "fn", "pub", "mod", "use", "impl", "trait", "match", "mut", "crate", "package", "chan", "defer",
        "SELECT", "FROM", "WHERE", "JOIN", "INSERT", "UPDATE", "DELETE", "CREATE", "TABLE", "INDEX"
    ]

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        imageView.isHidden = true

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onEscape = { [weak self] in self?.onEscape?() }

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.isHidden = true

        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.lineBreakMode = .byTruncatingTail
        pathLabel.lineBreakMode = .byTruncatingMiddle
        let pathClick = NSClickGestureRecognizer(target: self, action: #selector(handleCopyPathClick))
        pathLabel.addGestureRecognizer(pathClick)

        copyPathButton.isHidden = true
        copyPathButton.onPress = { [weak self] in self?.handleCopyPathClick() }

        [imageView, scrollView, emptyLabel].forEach(contentContainer.addSubview)
        [contentContainer, metaSeparator, titleLabel, subtitleLabel, pathLabel, copyPathButton].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleCopyPathClick() {
        guard let path = currentCopyablePath, !path.isEmpty else { return }
        onCopyPath?(path)
    }

    func localize() {
        copyPathButton.localize()
        reloadCurrent()
        needsLayout = true
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, px = Theme.pixel(self)
        let metaHeight: CGFloat = 94
        let contentHeight = max(0, h - metaHeight - px)
        contentContainer.frame = NSRect(x: 0, y: 0, width: w, height: contentHeight)
        imageView.frame = NSRect(x: 16, y: 16, width: max(0, w - 32), height: max(0, contentHeight - 32))
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: contentHeight)
        if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
        if textView.frame.width != w {
            textView.frame.size.width = w
            textView.textContainer?.containerSize = NSSize(
                width: max(1, w - textView.textContainerInset.width * 2),
                height: .greatestFiniteMagnitude
            )
        }
        emptyLabel.frame = NSRect(x: 16, y: max(0, (contentHeight - 20) / 2), width: max(0, w - 32), height: 20)
        metaSeparator.frame = NSRect(x: 0, y: contentHeight, width: w, height: px)
        let inset: CGFloat = 16
        let innerW = max(0, w - inset * 2)
        titleLabel.frame = NSRect(x: inset, y: contentHeight + px + 12, width: innerW, height: 18)
        subtitleLabel.frame = NSRect(x: inset, y: contentHeight + px + 36, width: innerW, height: 16)
        let rowY = contentHeight + px + 58
        if !copyPathButton.isHidden {
            let btnW = min(copyPathButton.desiredWidth, max(0, innerW * 0.45))
            copyPathButton.frame = NSRect(x: w - inset - btnW, y: rowY, width: btnW, height: 22)
            pathLabel.frame = NSRect(x: inset, y: rowY + 3, width: max(0, innerW - btnW - 10), height: 16)
        } else {
            pathLabel.frame = NSRect(x: inset, y: rowY + 3, width: innerW, height: 16)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        reloadCurrent()
    }

    func reloadCurrent() {
        currentKey = nil
        if let item = lastFileItem { show(file: item, immediate: true) }
        else if let topic = lastTopic { show(topic: topic.item, loader: topic.loader) }
    }

    func clear() {
        pendingWork?.cancel(); pendingWork = nil
        _ = nextToken(); currentKey = nil; lastFileItem = nil; lastTopic = nil
        currentCopyablePath = nil
        copyPathButton.isHidden = true
        imageView.image = nil; imageView.isHidden = true
        textView.string = ""; scrollView.isHidden = true
        emptyLabel.stringValue = L10n.text("preview.empty"); emptyLabel.isHidden = false
        titleLabel.stringValue = ""; titleLabel.toolTip = nil
        subtitleLabel.stringValue = ""; pathLabel.stringValue = ""; pathLabel.toolTip = nil
        needsLayout = true
    }

    /// Clears displayed content and purges cached preview bitmaps when the panel hides so idle RAM stays minimal.
    func releaseMemory() {
        clear()
        imageCache.removeAllObjects()
    }

    func show(file item: ResultItem, immediate: Bool = false) {
        let key = "file:\(item.source.id):\(item.source.isOnline):\(item.size):\(item.path):\(item.modified.timeIntervalSince1970):\(Theme.dark(self)):\(L10n.chinese)"
        if key == currentKey { return }
        currentKey = key
        lastFileItem = item; lastTopic = nil
        pendingWork?.cancel()
        let token = nextToken()

        titleLabel.stringValue = item.name
        titleLabel.toolTip = item.name
        let kindText = item.kind == 2 ? L10n.text("meta.app") : (item.flags & SiftFlag.dir != 0 && item.flags & SiftFlag.package == 0 ? L10n.text("meta.folder") : Presentation.sizeText(item.size))
        let dateText = Presentation.dateText(item.modified, now: Date(), calendar: .current, chinese: L10n.chinese)
        subtitleLabel.stringValue = "\(kindText) · \(dateText)"
        pathLabel.stringValue = Presentation.abbreviate(path: item.parentPath, home: NSHomeDirectory())
        pathLabel.toolTip = item.path
        currentCopyablePath = item.path
        copyPathButton.isHidden = false
        needsLayout = true

        guard item.source.isOnline else {
            showMessage(L10n.text("source.unavailable", item.source.displayName))
            return
        }

        let work = DispatchWorkItem { [weak self] in
            self?.loadFilePreview(item, token: token)
        }
        pendingWork = work
        if immediate { work.perform() }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: work) }
    }

    func show(topic item: AdditionalSearchItem, loader: ((@escaping (String, [String]) -> Void) -> Void)?) {
        let key = "topic:\(item.id):\(item.modified.timeIntervalSince1970):\(L10n.chinese)"
        if key == currentKey { return }
        currentKey = key
        lastFileItem = nil; lastTopic = (item, loader)
        pendingWork?.cancel()
        let token = nextToken()

        titleLabel.stringValue = item.title
        titleLabel.toolTip = item.title
        let dateText = item.modified == Date.distantPast ? "" : Presentation.dateText(item.modified, now: Date(), calendar: .current, chinese: L10n.chinese)
        subtitleLabel.stringValue = dateText.isEmpty ? item.location : "\(item.location) · \(dateText)"
        pathLabel.stringValue = L10n.text("topicsTitle")
        pathLabel.toolTip = nil
        currentCopyablePath = nil
        copyPathButton.isHidden = true
        needsLayout = true

        let initialText = item.detail.isEmpty ? item.title : "\(item.title)\n\n\(item.detail)"
        showPlainText(initialText, monospaced: false)

        loader? { [weak self] project, messages in
            guard let self, self.isCurrent(token) else { return }
            if !project.isEmpty {
                let isPath = project.hasPrefix("/") || project.hasPrefix("~")
                self.pathLabel.stringValue = isPath ? Presentation.abbreviate(path: project, home: NSHomeDirectory()) : project
                self.pathLabel.toolTip = isPath ? project : nil
                self.currentCopyablePath = isPath ? project : nil
                self.copyPathButton.isHidden = !isPath
                self.needsLayout = true
            }
            guard !messages.isEmpty else { return }
            let combined = Self.formatTopicPreview(title: item.title, messages: messages)
            self.showAttributedText(combined)
        }
    }

    private func showImage(_ image: NSImage) {
        scrollView.isHidden = true; emptyLabel.isHidden = true
        imageView.image = image; imageView.isHidden = false
    }

    private func showMessage(_ text: String) {
        imageView.image = nil; imageView.isHidden = true
        scrollView.isHidden = true
        emptyLabel.stringValue = text; emptyLabel.isHidden = false
    }

    private func showPlainText(_ text: String, monospaced: Bool) {
        let font = monospaced ? NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular) : NSFont.systemFont(ofSize: 12.5, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        showAttributedText(NSAttributedString(string: text, attributes: attrs))
    }

    private func showAttributedText(_ attributed: NSAttributedString) {
        imageView.image = nil; imageView.isHidden = true; emptyLabel.isHidden = true
        textView.textStorage?.setAttributedString(attributed)
        textView.scrollToBeginningOfDocument(nil)
        scrollView.isHidden = false
    }

    private func deliver(_ token: Int, _ body: @escaping (PreviewPane) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            body(self)
        }
    }

    private func loadFilePreview(_ item: ResultItem, token: Int) {
        let path = item.path, url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased(), lowerName = url.lastPathComponent.lowercased()
        let isFolder = item.flags & SiftFlag.dir != 0 && item.flags & SiftFlag.package == 0
        let isDark = Theme.dark(self)

        let cacheKey = "\(path)#\(item.size)#\(item.modified.timeIntervalSince1970)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            if let prefix = cached.subtitlePrefix {
                subtitleLabel.stringValue = "\(prefix) · " + subtitleLabel.stringValue
            }
            showImage(cached.image)
            return
        }

        ioQueue.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            if isFolder {
                guard let preview = Self.folderPreview(url, isCurrent: { self.isCurrent(token) }) else { return }
                self.deliver(token) { pane in
                    switch preview {
                    case .listing(let text): pane.showAttributedText(text)
                    case .message(let key): pane.showMessage(L10n.text(key))
                    }
                }
                return
            }
            guard FileManager.default.fileExists(atPath: path) else { self.deliver(token) { $0.showMessage(L10n.text("preview.missing")) }; return }
            if Self.imageExtensions.contains(ext), let (image, dims) = Self.loadImage(url) {
                self.imageCache.setObject(CachedImagePreview(image: image, subtitlePrefix: dims), forKey: cacheKey)
                self.deliver(token) {
                    if let dims { $0.subtitleLabel.stringValue = "\(dims) · " + $0.subtitleLabel.stringValue }
                    $0.showImage(image)
                }
                return
            }
            if ext == "pdf", let doc = PDFDocument(url: url), let page = doc.page(at: 0) {
                guard self.isCurrent(token) else { return }
                let thumb = page.thumbnail(of: NSSize(width: 720, height: 960), for: .cropBox), pages = doc.pageCount
                let pagesText = L10n.text("preview.pages", String(pages))
                self.imageCache.setObject(CachedImagePreview(image: thumb, subtitlePrefix: pagesText), forKey: cacheKey)
                self.deliver(token) {
                    $0.subtitleLabel.stringValue = pagesText + " · " + $0.subtitleLabel.stringValue
                    $0.showImage(thumb)
                }
                return
            }
            if Self.archiveExtensions.contains(ext) || lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tar.xz") || lowerName.hasSuffix(".tar.bz2"),
               let listing = Self.archivePreview(url, ext: ext, lowerName: lowerName) {
                self.deliver(token) { $0.showPlainText(listing, monospaced: true) }; return
            }
            let knownText = Self.textExtensions.contains(ext) || Self.textFilenames.contains(lowerName)
            if item.flags & SiftFlag.package == 0 && (knownText || item.size <= 20 * 1024 * 1024),
               let (text, truncated) = Self.readUTF8Sample(url, requireKnown: !knownText) {
                guard self.isCurrent(token) else { return }
                let styled = Self.highlightText(text, ext: ext, truncated: truncated, dark: isDark)
                self.deliver(token) { $0.showAttributedText(styled) }; return
            }
            guard self.isCurrent(token) else { return }
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 512, height: 512), scale: 2, representationTypes: .thumbnail)
            self.stateLock.lock()
            let stillValid = self.generation == token
            if stillValid { self.activeThumbnailRequest = request }
            self.stateLock.unlock()
            guard stillValid else { return }
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
                guard let self, self.isCurrent(token) else { return }
                let image = rep?.nsImage ?? NSWorkspace.shared.icon(forFile: path)
                self.deliver(token) { $0.showImage(image) }
            }
        }
    }

    private static func loadImage(_ url: URL) -> (NSImage, String?)? {
        if url.pathExtension.lowercased() == "svg" {
            guard let img = NSImage(contentsOf: url) else { return nil }
            return (img, nil)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            guard let img = NSImage(contentsOf: url) else { return nil }
            return (img, nil)
        }
        var dims: String?
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int {
            dims = "\(w)×\(h)"
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), dims)
        }
        guard let img = NSImage(contentsOf: url) else { return nil }
        return (img, dims)
    }

    enum FolderPreview {
        case listing(NSAttributedString)
        case message(String)
    }

    /// Read only enough directory entries for a bounded preview. A shallow POSIX
    /// stream also distinguishes an empty folder from a failed open/read.
    static func folderPreview(_ url: URL, isCurrent: () -> Bool = { true }) -> FolderPreview? {
        let inspectCap = 1000, limit = 80
        guard isCurrent() else { return nil }
        func failure(_ code: Int32) -> FolderPreview {
            switch code {
            case ENOENT, ENOTDIR: return .message("preview.missing")
            case EACCES, EPERM: return .message("preview.folderPermissionDenied")
            default: return .message("preview.folderUnreadable")
            }
        }
        var openError: Int32 = EINVAL
        let directory = url.withUnsafeFileSystemRepresentation { path in
            path.flatMap { name in
                let opened = opendir(name)
                if opened == nil { openError = errno }
                return opened
            }
        }
        guard let dir = directory else { return failure(openError) }
        defer { closedir(dir) }
        let dirFD = dirfd(dir)
        var entries: [(name: String, isDir: Bool)] = []
        var truncated = false
        while true {
            if entries.count.isMultiple(of: 64), !isCurrent() { return nil }
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { return failure(errno) }
                break
            }
            let type = Int32(entry.pointee.d_type)
            let needsStat = type == DT_UNKNOWN || type == DT_LNK
            var isDir = type == DT_DIR
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes -> String in
                let ptr = bytes.bindMemory(to: CChar.self).baseAddress!
                let decoded = FileManager.default.string(withFileSystemRepresentation: ptr, length: Int(entry.pointee.d_namlen))
                if needsStat && decoded != "." && decoded != ".." && entries.count < inspectCap {
                    var info = stat()
                    isDir = dirFD >= 0 && fstatat(dirFD, ptr, &info, 0) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
                }
                return decoded
            }
            guard name != ".", name != ".." else { continue }
            guard entries.count < inspectCap else { truncated = true; break }
            entries.append((name, isDir))
        }
        guard isCurrent() else { return nil }
        entries.sort { a, b in a.isDir != b.isDir ? a.isDir : a.name.localizedStandardCompare(b.name) == .orderedAscending }
        let result = NSMutableAttributedString()
        let headerFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let bodyFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let header = L10n.text(truncated ? "preview.folderOverLimit" : "preview.folderItems", Presentation.countText(entries.count))
        result.append(NSAttributedString(string: header + "\n\n", attributes: [.font: headerFont, .foregroundColor: NSColor.secondaryLabelColor]))
        for child in entries.prefix(limit) {
            guard isCurrent() else { return nil }
            result.append(NSAttributedString(string: (child.isDir ? "▸ " : "  ") + child.name, attributes: [.font: bodyFont, .foregroundColor: NSColor.labelColor]))
            if !child.isDir,
               let size = try? url.appendingPathComponent(child.name, isDirectory: false).resourceValues(forKeys: [.fileSizeKey]).fileSize {
                result.append(NSAttributedString(string: "  (\(Presentation.sizeText(UInt64(max(0, size)))))", attributes: [.font: bodyFont, .foregroundColor: NSColor.tertiaryLabelColor]))
            }
            result.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
        }
        if entries.count > limit {
            let footer = truncated ? L10n.text("preview.folderSubset", Presentation.countText(limit)) :
                L10n.text("preview.moreItems", Presentation.countText(entries.count - limit))
            result.append(NSAttributedString(string: "\n" + footer, attributes: [.font: headerFont, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        return .listing(result)
    }

    private static func archivePreview(_ url: URL, ext: String, lowerName: String) -> String? {
        let isTar = ext == "tar" || ext == "tgz" || lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tar.xz") || lowerName.hasSuffix(".tar.bz2")
        let tool = isTar ? "/usr/bin/tar" : "/usr/bin/zipinfo"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = isTar ? ["-tf", url.path] : ["-1", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let maxRead = 64 * 1024
        let data = pipe.fileHandleForReading.readData(ofLength: maxRead)
        let truncatedStream = data.count == maxRead
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.split(separator: "\n").map(String.init)
        if truncatedStream && lines.count > 1 && data.last != 10 { lines.removeLast() }
        guard !lines.isEmpty else { return nil }
        let limit = 100
        let countLabel = truncatedStream ? "\(lines.count)+" : String(lines.count)
        var out = L10n.text("preview.archiveEntries", countLabel) + "\n\n"
        out += lines.prefix(limit).joined(separator: "\n")
        if lines.count > limit {
            let more = truncatedStream ? "\(lines.count - limit)+" : String(lines.count - limit)
            out += "\n\n" + L10n.text("preview.moreItems", more)
        }
        return out
    }

    private static func readUTF8Sample(_ url: URL, requireKnown: Bool) -> (String, Bool)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let maxBytes = 128 * 1024
        guard let data = try? handle.read(upToCount: maxBytes + 1) else { return nil }
        if data.isEmpty { return ("", false) }
        let truncated = data.count > maxBytes
        let slice = truncated ? data.prefix(maxBytes) : data[...]
        // Reject binary data containing NUL bytes or excessive control bytes.
        let sample = slice.prefix(4096)
        if sample.contains(0) { return nil }
        if requireKnown {
            var controlCount = 0
            for b in sample where b < 32 && b != 9 && b != 10 && b != 13 { controlCount += 1 }
            if controlCount * 20 > sample.count { return nil }
        }
        guard let text = String(data: Data(slice), encoding: .utf8) ?? (truncated ? trimPartialUTF8(slice) : nil) else { return nil }
        return (text, truncated)
    }

    private static func trimPartialUTF8(_ data: Data.SubSequence) -> String? {
        for drop in 1...3 where data.count > drop {
            if let s = String(data: Data(data.dropLast(drop)), encoding: .utf8) { return s }
        }
        return nil
    }

    private static func highlightText(_ text: String, ext: String, truncated: Bool, dark: Bool) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let boldFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])

        let commentColor: NSColor = dark ? NSColor(srgbRed: 0.48, green: 0.62, blue: 0.50, alpha: 1) : NSColor(srgbRed: 0.36, green: 0.50, blue: 0.38, alpha: 1)
        let stringColor: NSColor = dark ? NSColor(srgbRed: 0.94, green: 0.56, blue: 0.44, alpha: 1) : NSColor(srgbRed: 0.74, green: 0.24, blue: 0.16, alpha: 1)
        let keywordColor: NSColor = dark ? NSColor(srgbRed: 0.80, green: 0.52, blue: 0.96, alpha: 1) : NSColor(srgbRed: 0.56, green: 0.18, blue: 0.68, alpha: 1)
        let keyColor: NSColor = dark ? NSColor(srgbRed: 0.45, green: 0.75, blue: 0.98, alpha: 1) : NSColor(srgbRed: 0.10, green: 0.40, blue: 0.72, alpha: 1)

        // Lightweight line-by-line highlighting keeps preview rendering instantaneous.
        let ns = text as NSString
        var offset = 0
        let maxHighlightLen = min(ns.length, 48 * 1024)
        let isMarkdown = ext == "md" || ext == "markdown"
        let isConfig = ["json", "jsonl", "yaml", "yml", "toml", "ini", "env", "conf", "cfg"].contains(ext)

        result.beginEditing()
        while offset < maxHighlightLen {
            let lineRange = ns.lineRange(for: NSRange(location: offset, length: 0))
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isMarkdown {
                if trimmed.hasPrefix("#") {
                    result.addAttributes([.font: boldFont, .foregroundColor: keyColor], range: lineRange)
                } else if trimmed.hasPrefix("```") || trimmed.hasPrefix(">") {
                    result.addAttribute(.foregroundColor, value: commentColor, range: lineRange)
                }
            } else if trimmed.hasPrefix("//") || trimmed.hasPrefix("#") || trimmed.hasPrefix("--") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*") {
                result.addAttribute(.foregroundColor, value: commentColor, range: lineRange)
            } else if isConfig {
                if let colon = line.firstIndex(where: { $0 == ":" || $0 == "=" }) {
                    let keyLen = line.utf16.distance(from: line.startIndex, to: colon)
                    if keyLen > 0 && keyLen < 64 {
                        result.addAttribute(.foregroundColor, value: keyColor, range: NSRange(location: lineRange.location, length: keyLen))
                    }
                }
            } else {
                // Highlight quoted string literals and language keywords on the line.
                var inQuote: UInt16 = 0
                var quoteStart = 0
                let lineStart = lineRange.location, lineEnd = NSMaxRange(lineRange)
                var pos = lineStart
                while pos < lineEnd {
                    let c = ns.character(at: pos)
                    if inQuote != 0 {
                        if c == 92 { pos += 2; continue } // backslash escape
                        if inQuote == c {
                            result.addAttribute(.foregroundColor, value: stringColor, range: NSRange(location: quoteStart, length: pos - quoteStart + 1))
                            inQuote = 0
                        }
                        pos += 1; continue
                    }
                    if c == 34 || c == 39 { // " or '
                        inQuote = c
                        quoteStart = pos; pos += 1; continue
                    }
                    if c == 47 && pos + 1 < lineEnd && ns.character(at: pos + 1) == 47 { // //
                        result.addAttribute(.foregroundColor, value: commentColor, range: NSRange(location: pos, length: lineEnd - pos))
                        break
                    }
                    if (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 {
                        let start = pos
                        while pos < lineEnd {
                            let ch = ns.character(at: pos)
                            if (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || (ch >= 48 && ch <= 57) || ch == 95 { pos += 1 }
                            else { break }
                        }
                        let len = pos - start
                        if len >= 2 && len <= 9 {
                            let word = ns.substring(with: NSRange(location: start, length: len))
                            if codeKeywords.contains(word) {
                                result.addAttributes([.font: boldFont, .foregroundColor: keywordColor], range: NSRange(location: start, length: len))
                            }
                        }
                        continue
                    }
                    pos += 1
                }
            }
            offset = NSMaxRange(lineRange)
        }
        result.endEditing()

        if truncated {
            result.append(NSAttributedString(string: "\n\n" + L10n.text("preview.truncated"),
                                             attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        return result
    }

    private static func formatTopicPreview(title: String, messages: [String]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let titleFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: 12, weight: .regular)
        let sepAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.tertiaryLabelColor]
        out.append(NSAttributedString(string: title + "\n\n", attributes: [.font: titleFont, .foregroundColor: NSColor.labelColor]))
        for (i, msg) in messages.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "\n──────────\n\n", attributes: sepAttrs)) }
            out.append(NSAttributedString(string: msg + "\n", attributes: [.font: bodyFont, .foregroundColor: NSColor.labelColor]))
        }
        return out
    }
}

/// Minimalist 1px split divider between the results list and the preview pane.
/// Keeps the original hairline look while providing a 6pt right-side drag strip (no overlap with ResultsView's scrollbar).
final class PreviewDividerView: NSView {
    static let hitWidth: CGFloat = 6
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    private var hovered = false
    private var dragging = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if !dragging { needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        dragging = true
        NSCursor.resizeLeftRight.push()
        needsDisplay = true
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseDragged {
                if let superview {
                    let point = superview.convert(next.locationInWindow, from: nil)
                    onDrag?(point.x)
                }
            } else {
                break
            }
        }
        dragging = false
        NSCursor.pop()
        if let window {
            let loc = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            hovered = bounds.contains(loc)
        }
        needsDisplay = true
        onDragEnd?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let px = Theme.pixel(self)
        let color: NSColor
        if dragging {
            color = NSColor.labelColor.withAlphaComponent(0.35)
        } else if hovered {
            color = NSColor.labelColor.withAlphaComponent(0.22)
        } else {
            color = NSColor.separatorColor
        }
        color.setFill()
        NSRect(x: 0, y: 0, width: px, height: bounds.height).fill()
    }
}
