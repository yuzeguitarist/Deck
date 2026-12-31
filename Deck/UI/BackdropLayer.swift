// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import QuartzCore

/// The system's layer that shows what lies behind it through a filter. The system has it for its own
/// materials only. Without it nothing is blurred.
enum BackdropLayer {
    enum Filter: String {
        /// The same radius everywhere.
        case gaussianBlur
        /// The radius times the alpha of a mask, stretched over the layer.
        case variableBlur
    }

    static func make(_ kind: Filter, radius: CGFloat, mask: CGImage? = nil) -> CALayer? {
        let make = NSSelectorFromString("filterWithType:")
        guard let layerType = NSClassFromString("CABackdropLayer") as? CALayer.Type,
              let filterType = NSClassFromString("CAFilter") as? NSObject.Type, filterType.responds(to: make),
              let filter = filterType.perform(make, with: kind.rawValue)?.takeUnretainedValue() as? NSObject else { return nil }
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        if let mask { filter.setValue(mask, forKey: "inputMaskImage") }
        let layer = layerType.init()
        layer.filters = [filter]
        return layer
    }
}
