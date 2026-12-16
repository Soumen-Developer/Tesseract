import CoreGraphics
import Foundation

/// A screen as the geometry sees it. Coordinates are AppKit screen coordinates (origin bottom-left, y up).
public struct IslandScreen: Equatable {
    public let id: String
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let leftArea: CGRect?
    public let rightArea: CGRect?
    public let safeTop: CGFloat
    public let isBuiltIn: Bool
    public let isMain: Bool

    public init(id: String, frame: CGRect, visibleFrame: CGRect, leftArea: CGRect?, rightArea: CGRect?,
                safeTop: CGFloat, isBuiltIn: Bool, isMain: Bool) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.leftArea = leftArea
        self.rightArea = rightArea
        self.safeTop = safeTop
        self.isBuiltIn = isBuiltIn
        self.isMain = isMain
    }
}

public enum IslandPlacement: Equatable {
    /// The notch itself, in screen coordinates.
    case notch(screenID: String, rect: CGRect)
    /// The top-centre anchor point of the pill.
    case pill(screenID: String, topCenter: CGPoint)
}

public enum IslandGeometry {
    public static let pillGap: CGFloat = 6

    public static func notchRect(_ s: IslandScreen) -> CGRect? {
        guard let left = s.leftArea, let right = s.rightArea, s.safeTop > 0 else { return nil }
        return CGRect(x: s.frame.minX + left.width,
                      y: s.frame.maxY - s.safeTop,
                      width: s.frame.width - left.width - right.width,
                      height: s.safeTop)
    }

    private static func placement(for s: IslandScreen) -> IslandPlacement {
        if let rect = notchRect(s) { return .notch(screenID: s.id, rect: rect) }
        let top = s.visibleFrame.maxY < s.frame.maxY ? s.visibleFrame.maxY : s.frame.maxY
        return .pill(screenID: s.id, topCenter: CGPoint(x: s.frame.midX, y: top - pillGap))
    }

    public static func placements(_ screens: [IslandScreen], choice: IslandScreenChoice) -> [IslandPlacement] {
        switch choice {
        case .all:
            return screens.map(placement(for:))
        case .main:
            return screens.first(where: \.isMain).map { [placement(for: $0)] } ?? []
        case .automatic:
            if let notched = screens.first(where: { $0.isBuiltIn && notchRect($0) != nil }) {
                return [placement(for: notched)]
            }
            return screens.first(where: \.isMain).map { [placement(for: $0)] } ?? []
        }
    }
}
