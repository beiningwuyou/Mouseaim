import ApplicationServices
import Foundation

/// Transient metadata for a single, explicitly requested web hit. An image's
/// resource URL, the card's navigation target and its document are distinct.
struct WebImageLinks: Equatable, Sendable {
    var image: URL? = nil
    var link: URL? = nil
    var document: URL? = nil
    var overlaid = false
}

/// The pointer can land on a link or transparent control drawn over an image.
/// Look only within the nearest containers on the original hit path.
enum WebImageHitTest {
    struct Node {
        let role: String
        let frame: CGRect?
        let protected: Bool
    }

    enum Result: Equatable {
        case image(CGRect), protected, missing
    }

    static func container(_ role: String) -> Bool {
        [kAXGroupRole, "AXLink", kAXButtonRole, "AXCell", "AXListItem", "AXFigure"].contains(role)
    }

    /// A full-card link can be either an ancestor or a sibling of the image.
    /// Exclude badges, small overlay controls, neighbouring cards and links
    /// spanning an entire grid. Compare visible areas after clipping.
    static func matchesCard(_ frame: CGRect, image: CGRect?, at point: CGPoint, viewport: CGRect) -> Bool {
        let card = frame.intersection(viewport)
        guard card.contains(point), card.width >= 48, card.height >= 48 else { return false }
        guard let image else { return true }
        let visible = image.intersection(viewport)
        let overlap = visible.intersection(card)
        guard overlap.contains(point) else { return false }
        let area = overlap.width * overlap.height
        return area >= 0.8 * visible.width * visible.height && area >= 0.65 * card.width * card.height
    }

    static func siblingLink<Element>(
        in parent: Element, at point: CGPoint, image: CGRect, viewport: CGRect,
        children: (Element) throws -> [Element], describe: (Element) throws -> Node
    ) rethrows -> Element? {
        var match: Element?
        for child in try children(parent).prefix(12) {
            let node = try describe(child)
            guard node.role == "AXLink", let frame = node.frame,
                  matchesCard(frame, image: image, at: point, viewport: viewport) else { continue }
            guard !node.protected, match == nil else { return nil }
            match = child
        }
        return match
    }

    static func search<Element>(
        at point: CGPoint, roots: [Element], viewport: CGRect,
        equal: (Element, Element) -> Bool,
        children: (Element) throws -> [Element],
        describe: (Element) throws -> Node,
        matchingHit: CGRect? = nil,
        onSurfaceLink: (Element) -> Void = { _ in },
        onImage: (Element, Element, Element?, Bool) -> Void = { _, _, _, _ in }
    ) rethrows -> Result {
        guard viewport.contains(point) else { return .missing }
        var visited: [Element] = []
        var surfaceLinks: [Element] = []
        var behindHit = false
        func visit(_ parent: Element, clip: CGRect, depth: Int, link: (Element, CGRect)? = nil,
                   insideControl: Bool = false) throws -> Result {
            guard depth < 5, visited.count < 36 else { return .missing }
            for child in try children(parent).prefix(12) {
                if visited.count >= 36 { break }
                guard !visited.contains(where: { equal($0, child) }) else { continue }
                visited.append(child)
                let node = try describe(child)
                if let frame = node.frame, !frame.contains(point) { continue }
                if node.protected { return .protected }
                if node.role == kAXImageRole, let frame = node.frame {
                    let area = frame.intersection(clip)
                    if area.contains(point), area.width >= 16, area.height >= 16 {
                        let card: Element? = link.flatMap {
                            matchesCard($0.1, image: area, at: point, viewport: clip) ? $0.0 : nil
                        }
                        onImage(child, parent, card, behindHit)
                        return .image(area)
                    }
                } else if container(node.role) || node.role == kAXScrollAreaRole || node.role == "AXClipView" {
                    var visible = clip
                    if node.role == kAXScrollAreaRole || node.role == "AXClipView" {
                        guard let frame = node.frame else { continue }
                        visible = clip.intersection(frame)
                    }
                    // CSS backgrounds may expose a full-tile link but no AXImage.
                    // Check the raw rectangles too, so clipping a grid-wide link
                    // to one small scroll area cannot turn it into a tile.
                    if !insideControl, node.role == "AXLink", let frame = node.frame, let hit = matchingHit,
                       !frame.contains(viewport), !hit.contains(viewport),
                       matchesCard(frame, image: hit, at: point, viewport: frame.union(hit)),
                       matchesCard(frame, image: hit, at: point, viewport: visible) {
                        surfaceLinks.append(child)
                    }
                    let card = node.role == "AXLink" ? node.frame.map { (child, $0) } : link
                    let result = try visit(child, clip: visible, depth: depth + 1, link: card,
                                           insideControl: insideControl || node.role == kAXButtonRole)
                    if result != .missing { return result }
                }
            }
            return .missing
        }
        for root in roots.prefix(5) {
            if !visited.contains(where: { equal($0, root) }) { visited.append(root) }
            let result = try visit(root, clip: viewport, depth: 0)
            if result != .missing { return result }
            // Only a higher ancestor contained the picture: the original
            // hit and image are siblings rather than wrapper and child.
            behindHit = true
        }
        // A later image or protected node takes precedence. Never guess when
        // multiple links overlap or the traversal exhausted its node budget.
        if surfaceLinks.count == 1, visited.count < 36 { onSurfaceLink(surfaceLinks[0]) }
        return .missing
    }
}

/// Geometry and link identity help reject a scrolled or replaced card.
struct WebPageSurface: Equatable, Sendable {
    let viewport: CGRect
    let hit: CGRect?
    var links = WebImageLinks()

    func sample(at point: CGPoint, in window: CGRect) -> CGRect? {
        let local = CGRect(x: point.x - 640, y: point.y - 640, width: 1280, height: 1280)
        let visible = viewport.intersection(window).intersection(local)
        guard !visible.isNull, visible.contains(point), visible.width >= 48, visible.height >= 48 else { return nil }
        let x = ceil(visible.minX), y = ceil(visible.minY)
        return CGRect(x: x, y: y, width: floor(visible.maxX) - x, height: floor(visible.maxY) - y)
    }
}
