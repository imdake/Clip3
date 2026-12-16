import CryptoKit
import Foundation

// MARK: - 剪贴板原件

/// 同一剪贴板项目的一种格式及其原始字节。
///
/// 例如浏览器复制一段文字时，纯文本、HTML 和 RTF 可以各有一份表示。
/// `type` 使用系统剪贴板的类型标识，回放时按该标识写回 `data`，避免重建样式。
public struct PayloadRepresentation: Codable, Equatable, Sendable {
    public let type: String
    public let data: Data
    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

/// 列表使用的主类型。采集时依次优先选择图片、富文本、文本，其他格式仍随原件保存。
public enum ContentKind: String, Codable, Sendable { case text, richText, image }

/// 当前面板的类型筛选条件。搜索结果同时满足类型和关键词，历史本身保持不变。
public enum HistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case all, text, image, richText
    public var id: Self { self }
    public var title: String {
        switch self {
        case .all: return L("全部")
        case .text: return L("文本")
        case .image: return L("图片")
        case .richText: return L("富文本")
        }
    }
    public var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .richText: return "doc.richtext"
        }
    }
    public func matches(_ kind: ContentKind) -> Bool {
        switch self {
        case .all: return true
        case .text: return kind == .text
        case .image: return kind == .image
        case .richText: return kind == .richText
        }
    }
}

/// 一次复制所保留的全部受支持格式，供回放、预览和识别使用。
///
/// 列表和搜索使用轻量的 ``HistoryEntry``，避免把全部图片常驻内存。
public struct ClipboardContent: Codable, Equatable, Sendable {
    public let kind: ContentKind
    /// 可搜索的纯文本，可能从富文本提取。图片的 OCR 结果单独保存在历史条目上。
    public let text: String
    public let representations: [PayloadRepresentation]

    public init(kind: ContentKind, text: String, representations: [PayloadRepresentation]) {
        self.kind = kind
        self.text = text
        self.representations = representations
    }

    /// 只创建一份 UTF-8 表示，适用于明确选择纯文本插入、OCR 结果和模型输出。
    public static func plainText(_ text: String) -> Self {
        .init(kind: .text, text: text, representations: [.init(type: "public.utf8-plain-text", data: Data(text.utf8))])
    }

    /// 所有格式的原始字节总和，用于执行容量限制。JSON 和数据库的额外开销不计入。
    public var byteCount: Int64 { representations.reduce(0) { $0 + Int64($1.data.count) } }

    /// 用于去重及原件文件名的 SHA-256 摘要。
    ///
    /// 每种格式仅采集一次。按类型排序后，系统枚举格式的顺序不再影响结果。
    /// 类型名和内容均带长度前缀，防止拼接边界歧义。样式字节不同的富文本仍有不同指纹。
    /// 此编码也决定已有文件的查找路径，变更时需要一并考虑磁盘数据的迁移。
    public var contentID: String {
        var hasher = SHA256()
        for representation in representations.sorted(by: { $0.type < $1.type }) {
            for data in [Data(representation.type.utf8), representation.data] {
                var length = UInt64(data.count).bigEndian
                withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
                hasher.update(data: data)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 历史条目与容量

/// 供界面和搜索使用的元数据，原件按 `contentID` 存在独立文件中。
///
/// `id` 标识条目本身。重复复制会保留它，删除后再复制则会得到新的 `id`。
/// 异步操作按条目回填，可避免把已删除图片的旧识别结果写入新记录。
public struct HistoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let contentID: String
    public let kind: ContentKind
    public let text: String
    public let byteCount: Int64
    public let createdAt: Date
    public var copiedAt: Date
    public var isPinned: Bool
    /// 最近复制的递增顺序号，独立于系统时间。固定不会改变此值。
    public var order: Int64
    public var ocr: OCRRecord?

    public init(id: UUID = UUID(), text: String, copiedAt: Date = Date()) {
        self.init(id: id, content: .plainText(text), copiedAt: copiedAt)
    }

    public init(id: UUID = UUID(), content: ClipboardContent, copiedAt: Date = Date()) {
        self.id = id
        self.contentID = content.contentID
        self.kind = content.kind
        self.text = content.text
        self.byteCount = content.byteCount
        self.createdAt = copiedAt
        self.copiedAt = copiedAt
        self.isPinned = false
        self.order = 0
    }
}

/// 管理历史条目的顺序、固定、去重和容量，持久化由 ``HistoryRepository`` 负责。
public struct HistoryBuffer: Equatable, Sendable {
    /// 最近复制的条目排在最前，固定项与普通项共用这一顺序。
    public private(set) var entries: [HistoryEntry]
    /// 普通条数上限，固定项不占用名额。
    public private(set) var capacity: Int
    /// 包含固定项的原件总字节预算，默认 1 GiB。
    public let byteLimit: Int64
    public var ordinaryCount: Int { entries.filter { !$0.isPinned }.count }
    public var pinnedCount: Int { entries.count - ordinaryCount }
    public var totalBytes: Int64 { entries.reduce(0) { $0 + $1.byteCount } }

    /// 用已有快照创建历史，并立即按当前预算裁剪。
    ///
    /// - Precondition: `capacity` 大于零，`entries` 已按最近复制在前排列。裁剪从数组末尾开始。
    public init(capacity: Int = 100, entries: [HistoryEntry] = [], byteLimit: Int64 = 1_024 * 1_024 * 1_024) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.entries = entries
        self.byteLimit = byteLimit
        trim()
    }

    /// 完全相同的文本只更新一条记录，按“最近复制”移到最前，再淘汰超量旧项。
    /// 去重不做 trim 或大小写归一化，因为这些差异可能具有实际语义。
    public mutating func record(_ text: String, at date: Date = Date()) {
        guard !text.isEmpty else { return }
        record(.plainText(text), at: date)
    }

    /// 将原件加到列表首位。命中相同摘要时，保留已有条目的标识、固定状态和 OCR 结果。
    ///
    /// 若扣除固定项后的全部空间仍不足以容纳新原件，整个列表保持原样。
    public mutating func record(_ content: ClipboardContent, at date: Date = Date()) {
        let contentID = content.contentID
        // 顺序与系统时钟独立。两次复制时间相同或系统时间被调回，也应保持“最后复制在前”。
        let nextOrder = (entries.map(\.order).max() ?? 0) + 1
        if let index = entries.firstIndex(where: { $0.contentID == contentID }) {
            var entry = entries.remove(at: index)
            entry.copiedAt = date
            entry.order = nextOrder
            entries.insert(entry, at: 0)
        } else {
            // 新内容即使清空全部普通记录也放不下时，直接拒绝；不能为了失败的新复制
            // 先删掉用户原本还能保留的普通历史。
            let pinnedBytes = entries.filter(\.isPinned).reduce(Int64(0)) { $0 + $1.byteCount }
            guard content.byteCount <= byteLimit - pinnedBytes else { return }
            var entry = HistoryEntry(content: content, copiedAt: date)
            entry.order = nextOrder
            entries.insert(entry, at: 0)
        }
        trim()
    }

    /// 调整普通记录上限，最少保留一个名额。缩小容量会立即淘汰最旧的普通记录。
    public mutating func setCapacity(_ value: Int) {
        capacity = max(1, value)
        trim()
    }

    /// 切换固定状态。取消固定的旧条目可能随即因超出普通记录上限而被淘汰。
    public mutating func togglePin(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].isPinned.toggle()
        trim()
    }

    /// 从最旧的普通项开始裁剪，直到两个限制均满足或只剩固定项。
    /// 倒序删除不会改变尚未检查的索引，也不会移动固定项的相对顺序。
    private mutating func trim() {
        var remainingOrdinary = ordinaryCount
        var bytes = totalBytes
        for index in entries.indices.reversed() {
            guard remainingOrdinary > capacity || bytes > byteLimit else { break }
            guard !entries[index].isPinned else { continue }
            bytes -= entries[index].byteCount
            remainingOrdinary -= 1
            entries.remove(at: index)
        }
    }

    public mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    /// 删除全部条目，包括已固定的内容。面板的常规清除操作应调用 ``clearUnpinned()``。
    public mutating func clear() { entries.removeAll() }
    /// 清除全库的普通条目，范围与当前关键词和类型筛选无关。
    public mutating func clearUnpinned() { entries.removeAll { !$0.isPinned } }

    /// 只更新仍存在的条目，保持原有排序和原件摘要。
    public mutating func updateOCR(_ id: UUID, result: OCRRecord) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].ocr = result
    }

    /// 依历史顺序返回匹配条目。每个空白分隔的词都需在正文或 OCR 结果中出现。
    ///
    /// 不同词可以分别命中两个字段。Unicode 子串匹配忽略大小写和变音符号，
    /// 不依赖英文分词。空查询仅应用类型筛选。
    public func search(_ query: String, filter: HistoryFilter = .all) -> [HistoryEntry] {
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // 无筛选时直接复用原数组。切换类型先排除不匹配的项，避免在无关的长文本
        // 和图片 OCR 结果上重复执行耗时的 Unicode 子串比较。
        if terms.isEmpty && filter == .all { return entries }
        return entries.filter { entry in
            filter.matches(entry.kind)
                && terms.allSatisfy {
                    entry.text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                        || (entry.ocr?.text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
                }
        }
    }
}

// MARK: - 采集游标

/// 用系统 `changeCount` 识别新快照，只跳过本应用写入的那个具体版本。
/// 不能用“接下来 1 秒都忽略”这样的时间窗，否则会漏记用户刚好在这一秒里的外部复制。
public struct PasteboardCursor: Sendable {
    public private(set) var lastSeen: Int
    private var ownWrite: Int?

    /// 从给定版本之后开始观察，启用记录时不追溯已有剪贴板内容。
    public init(changeCount: Int) { lastSeen = changeCount }

    /// 记录回放或恢复原件时写入的版本。外部复制即使文字相同，也会产生新版本。
    public mutating func markOwnWrite(_ changeCount: Int) {
        ownWrite = changeCount
    }

    /// 返回 true 表示需要采集。若内部写入后外部又立即复制，版本会继续增加，仍需采集。
    public mutating func consume(_ changeCount: Int) -> Bool {
        guard changeCount != lastSeen else { return false }
        lastSeen = changeCount
        if ownWrite == changeCount {
            ownWrite = nil
            return false
        }
        ownWrite = nil
        return true
    }
}
