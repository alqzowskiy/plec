import AppKit
import PDFKit

struct ReaderHighlight: Identifiable {
    let annotation: PDFAnnotation
    let pageIndex: Int
    let text: String

    var id: ObjectIdentifier { ObjectIdentifier(annotation) }
    var color: NSColor { annotation.color }
}

struct PlacedAnnotation {
    let annotation: PDFAnnotation
    let page: PDFPage
}

enum PDFHighlights {
    static func isHighlight(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Highlight"
    }

    static func make(from selection: PDFSelection, color: HighlightColor, in document: PDFDocument) -> [PlacedAnnotation] {
        var order: [Int] = []
        var linesByPage: [Int: [CGRect]] = [:]
        for line in selection.selectionsByLine() {
            guard let page = line.pages.first,
                let text = line.string,
                text.contains(where: { !$0.isWhitespace })
            else {
                continue
            }
            let rect = line.bounds(for: page)
            guard rect.width > 0.5, rect.height > 0.5 else {
                continue
            }
            let index = document.index(for: page)
            if linesByPage[index] == nil {
                order.append(index)
            }
            linesByPage[index, default: []].append(rect)
        }
        return order.compactMap { index in
            guard let page = document.page(at: index), let rects = linesByPage[index] else {
                return nil
            }
            return PlacedAnnotation(annotation: annotation(covering: rects, color: color), page: page)
        }
    }

    static func annotation(covering rects: [CGRect], color: HighlightColor) -> PDFAnnotation {
        let bounds = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
        annotation.color = color.nsColor
        annotation.modificationDate = Date()
        annotation.quadrilateralPoints = rects.flatMap { rect in
            [
                CGPoint(x: rect.minX - bounds.minX, y: rect.maxY - bounds.minY),
                CGPoint(x: rect.maxX - bounds.minX, y: rect.maxY - bounds.minY),
                CGPoint(x: rect.minX - bounds.minX, y: rect.minY - bounds.minY),
                CGPoint(x: rect.maxX - bounds.minX, y: rect.minY - bounds.minY),
            ].map { NSValue(point: $0) }
        }
        return annotation
    }

    static func quadRects(of annotation: PDFAnnotation) -> [CGRect] {
        let bounds = annotation.bounds
        let points = (annotation.quadrilateralPoints ?? []).map(\.pointValue)
        guard points.count >= 4 else {
            return [bounds]
        }
        let groups = stride(from: 0, through: points.count - 4, by: 4).map { Array(points[$0..<$0 + 4]) }
        func rects(offsetBy origin: CGPoint) -> [CGRect] {
            groups.map { group in
                let xs = group.map { $0.x + origin.x }
                let ys = group.map { $0.y + origin.y }
                return CGRect(
                    x: xs.min() ?? 0,
                    y: ys.min() ?? 0,
                    width: (xs.max() ?? 0) - (xs.min() ?? 0),
                    height: (ys.max() ?? 0) - (ys.min() ?? 0)
                )
            }
        }
        let tolerance = bounds.insetBy(dx: -2, dy: -2)
        let relative = rects(offsetBy: bounds.origin)
        if relative.allSatisfy({ tolerance.contains($0) }) {
            return relative
        }
        let absolute = rects(offsetBy: .zero)
        if absolute.allSatisfy({ tolerance.contains($0) }) {
            return absolute
        }
        return [bounds]
    }

    static func text(of annotation: PDFAnnotation, on page: PDFPage) -> String {
        let parts = quadRects(of: annotation).compactMap { rect -> String? in
            guard rect.width > 1 else {
                return nil
            }
            let start = CGPoint(x: rect.minX + 0.5, y: rect.midY)
            let end = CGPoint(x: rect.maxX - 0.5, y: rect.midY)
            return page.selection(from: start, to: end)?.string
        }
        return QuoteFormatter.normalized(parts.joined(separator: " "))
    }

    static func all(in document: PDFDocument) -> [ReaderHighlight] {
        var found: [ReaderHighlight] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else {
                continue
            }
            let highlights = page.annotations.filter(isHighlight).sorted { first, second in
                if abs(first.bounds.maxY - second.bounds.maxY) > 1 {
                    return first.bounds.maxY > second.bounds.maxY
                }
                return first.bounds.minX < second.bounds.minX
            }
            for annotation in highlights {
                found.append(
                    ReaderHighlight(annotation: annotation, pageIndex: index, text: text(of: annotation, on: page))
                )
            }
        }
        return found
    }

    static func highlight(at point: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        page.annotations.reversed().first { annotation in
            isHighlight(annotation)
                && quadRects(of: annotation).contains { $0.insetBy(dx: -1, dy: -1).contains(point) }
        }
    }

    static func selection(of annotation: PDFAnnotation, on page: PDFPage) -> PDFSelection? {
        let selections = quadRects(of: annotation).compactMap { rect in
            page.selection(
                from: CGPoint(x: rect.minX + 0.5, y: rect.midY),
                to: CGPoint(x: rect.maxX - 0.5, y: rect.midY)
            )
        }
        guard let first = selections.first else {
            return nil
        }
        for other in selections.dropFirst() {
            first.add(other)
        }
        return first
    }
}
