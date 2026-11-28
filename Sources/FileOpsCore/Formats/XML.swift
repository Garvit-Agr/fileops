import Foundation

public extension String {
    /// Escapes text for XML element content and attribute values.
    var xml: String {
        var s = ""
        s.reserveCapacity(count)
        for ch in unicodeScalars {
            switch ch {
            case "&": s += "&amp;"
            case "<": s += "&lt;"
            case ">": s += "&gt;"
            case "\"": s += "&quot;"
            case "'": s += "&apos;"
            default:
                // Drop control characters XML 1.0 forbids.
                if ch.value < 0x20 && ch != "\t" && ch != "\n" && ch != "\r" { continue }
                s.unicodeScalars.append(ch)
            }
        }
        return s
    }
}

/// Tiny DOM built with XMLParser, enough for reading Office/ODF/EPUB parts.
public final class XNode {
    public let name: String           // local name (prefix stripped)
    public let qname: String          // qualified name as written
    public var attrs: [String: String]
    public var children: [XNode] = []
    public var text = ""              // direct text content
    weak var parent: XNode?

    init(qname: String, attrs: [String: String]) {
        self.qname = qname
        self.name = qname.split(separator: ":").last.map(String.init) ?? qname
        self.attrs = attrs
    }

    /// Attribute by local name, ignoring prefixes ("r:id" matches "id").
    public func attr(_ local: String) -> String? {
        if let v = attrs[local] { return v }
        return attrs.first { $0.key.split(separator: ":").last.map(String.init) == local }?.value
    }
    public func child(_ local: String) -> XNode? { children.first { $0.name == local } }
    public func all(_ local: String) -> [XNode] { children.filter { $0.name == local } }

    /// Depth-first search for descendants with this local name.
    public func descendants(_ local: String) -> [XNode] {
        var out: [XNode] = []
        func walk(_ n: XNode) { for c in n.children { if c.name == local { out.append(c) }; walk(c) } }
        walk(self)
        return out
    }
    public func first(_ local: String) -> XNode? {
        for c in children { if c.name == local { return c }; if let d = c.first(local) { return d } }
        return nil
    }
    /// All text inside, in document order.
    public var allText: String { text + children.map(\.allText).joined() }

    public static func parse(_ data: Data) -> XNode? {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.delegate = d
        p.shouldProcessNamespaces = false
        p.shouldResolveExternalEntities = false   // never fetch anything referenced by a document
        _ = p.parse()
        return d.root
    }
    public static func parse(_ s: String) -> XNode? { parse(Data(s.utf8)) }

    private final class Delegate: NSObject, XMLParserDelegate {
        var root: XNode?
        var stack: [XNode] = []
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let n = XNode(qname: name, attrs: attributes)
            if let top = stack.last { n.parent = top; top.children.append(n) } else { root = n }
            stack.append(n)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            // Text belongs to the innermost element; mixed content keeps order through children.
            guard let top = stack.last else { return }
            if top.children.isEmpty { top.text += string }
            else { let t = XNode(qname: "#text", attrs: [:]); t.text = string; t.parent = top; top.children.append(t) }
        }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
        }
    }
}
