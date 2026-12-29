import Foundation

/// 所有入口使用同一判定。MIME 可能只描述文件的底层容器，kind 仅作最后的媒体提示。
enum DocumentFormat: Equatable, Sendable {
    case image, animated, video, audio, pdf, markdown, text, html, svg, zip, sqlite, system

    private static let containers: Set<String> = [
        "doc", "docx", "docm", "dotx", "dotm", "xls", "xlsx", "xlsm", "xlsb", "xltx", "xltm",
        "ppt", "pptx", "pptm", "ppsx", "ppsm", "potx", "potm", "odt", "ods", "odp", "odg",
        "pages", "numbers", "key", "epub", "vsdx", "psd", "dwg", "dxf",
    ]
    private static let textNames: Set<String> = [
        "makefile", "dockerfile", "readme", "license", "changelog", "gemfile", "procfile",
        ".gitignore", ".gitattributes", ".editorconfig", ".env",
    ]
    private static let textExtensions: Set<String> = [
        "txt", "log", "xml", "yaml", "yml", "toml", "ini", "conf", "properties", "env", "json", "jsonl",
        "csv", "tsv", "kt", "kts", "java", "go", "py", "ts", "tsx", "js", "jsx", "mjs", "cjs", "lua",
        "rs", "sh", "zsh", "bash", "c", "h", "cpp", "hpp", "cc", "css", "scss", "sql", "cs", "coffee",
        "pl", "pm", "hh", "hxx", "cxx", "cfg", "lock", "gitignore", "gitattributes", "editorconfig",
        "vue", "svelte", "proto", "gradle", "swift", "rb", "php", "diff", "patch", "dart", "m", "mm",
    ]

    init(name: String, mime: String, kind: Int = 0) {
        let type = mime.prefix { $0 != ";" }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let file = (name as NSString).lastPathComponent.lowercased()
        let ext = (file as NSString).pathExtension
        // 网页与 SVG 只进入无脚本的离线查看器，即便发送端把它们标为普通图片。
        if ["html", "htm", "xhtml"].contains(ext) || ["text/html", "application/xhtml+xml"].contains(type) {
            self = .html
        } else if ext == "svg" || type == "image/svg+xml" {
            self = .svg
        } else if Self.containers.contains(ext) || type.hasPrefix("application/vnd.openxmlformats-") ||
                    type.hasPrefix("application/vnd.oasis.opendocument.") || type.hasPrefix("application/vnd.ms-") ||
                    ["application/msword", "image/vnd.adobe.photoshop", "image/vnd.dwg", "image/vnd.dxf"].contains(type) {
            self = .system
        } else if ext == "zip" {
            self = .zip
        } else if ["sqlite", "sqlite3", "db", "db3"].contains(ext) {
            self = .sqlite
        } else if ext == "pdf" || type == "application/pdf" {
            self = .pdf
        } else if ["md", "mdown", "markdown"].contains(ext) || ["text/markdown", "text/x-markdown"].contains(type) {
            self = .markdown
        } else if ["application/zip", "application/x-zip-compressed"].contains(type) {
            self = .zip
        } else if ["application/vnd.sqlite3", "application/x-sqlite3", "application/x-sqlite"].contains(type) {
            self = .sqlite
        } else if ["gif", "webp"].contains(ext) || ["image/gif", "image/webp"].contains(type) {
            self = .animated
        } else if Self.textNames.contains(file) || Self.textExtensions.contains(ext) ||
                    type.hasPrefix("text/") || type.hasSuffix("+json") || type.hasSuffix("+xml") ||
                    ["application/xml", "application/json", "application/javascript", "application/x-ndjson"].contains(type) {
            self = .text
        } else if type.hasPrefix("image/") || ["jpeg", "jpg", "png", "heic", "heif", "avif", "bmp", "tiff"].contains(ext) {
            self = .image
        } else if type.hasPrefix("video/") || ["mp4", "mov", "m4v", "webm", "mkv"].contains(ext) {
            self = .video
        } else if type.hasPrefix("audio/") || ["mp3", "aac", "m4a", "flac", "wav", "ogg", "opus"].contains(ext) {
            self = .audio
        } else {
            self = kind == 1 ? .image : kind == 2 ? .video : kind == 3 ? .audio : .system
        }
    }
}

enum InlineMedia: Sendable {
    case image, video, markdown, text, pdf, html, svg, file

    init(name: String, mime: String, kind: Int) {
        switch DocumentFormat(name: name, mime: mime, kind: kind) {
        case .image, .animated: self = .image
        case .video: self = .video
        case .markdown: self = .markdown
        case .text: self = .text
        case .pdf: self = .pdf
        case .html: self = .html
        case .svg: self = .svg
        case .zip, .sqlite, .audio, .system: self = .file
        }
    }

    func automaticLimit(size: Int) -> Int? {
        guard size > 0 else { return nil }
        let limit: Int
        switch self {
        case .image: limit = 6 * 1024 * 1024
        case .video: limit = 1024 * 1024
        case .file: return nil
        default: limit = 512 * 1024
        }
        return size <= limit ? limit : nil
    }
}
