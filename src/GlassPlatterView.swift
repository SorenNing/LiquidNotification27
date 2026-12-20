import Accelerate
import QuartzCore
import UIKit

/// Glass-only platter extracted from the hosted 27TabBar 0.2.50 appearance.
public final class GlassPlatterView: UIView {
    private static let darkEdgeGlow: [CGFloat] = [53, 38, 25, 10, 8, 7, 6, 5, 4, 4, 3, 3, 2, 2, 2, 1, 1]
    private static let lightEdgeGlow: [CGFloat] = [43, 30, 17, 6, 4, 3, 2, 2, 1, 1]
    // Only the material is attenuated. The native foreground and the rim/shadow
    // layers must not participate in the blur interpolation or wash.
    private let platter = UIVisualEffectView(effect: nil)
    private let wash = CAGradientLayer()
    private var blurAnimator: UIViewPropertyAnimator?
    enum Tone: Int32 {
        case standard = 0, quickIdle = 1, quickSelected = 2
    }
    var tone: Tone = .standard {
        didSet {
            guard tone != oldValue else { return }
            updateWash()
            if (oldValue == .standard) != (tone == .standard) { refreshBlur() }
        }
    }
    private let shadowLayer = CALayer()
    private let edgeShadeLayer = CALayer()
    private let edgeGlowLayer = CALayer()
    private var edgeKey: [CGFloat]?
    private var shadowKey: [CGFloat]?
    public var cornerRadius: CGFloat = 0 {
        didSet { if cornerRadius != oldValue { setNeedsLayout() } }
    }
    public var usesContinuousCorners = false {
        didSet { if usesContinuousCorners != oldValue { setNeedsLayout() } }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        shadowLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        layer.addSublayer(shadowLayer)
        platter.isUserInteractionEnabled = false
        platter.clipsToBounds = true
        addSubview(platter)
        // The wash is a sibling below the unmodified rim, never a layer on
        // the host control. Keep it independent of UIKit effect transitions.
        wash.actions = ["bounds": NSNull(), "position": NSNull(), "colors": NSNull(),
                        "cornerRadius": NSNull(), "cornerCurve": NSNull()]
        wash.masksToBounds = true
        layer.addSublayer(wash)
        for edge in [edgeShadeLayer, edgeGlowLayer] {
            edge.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
            layer.addSublayer(edge)
        }
        edgeGlowLayer.compositingFilter = "plusL"
        applyAppearance()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 2, bounds.height > 2 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        platter.frame = bounds
        let radius = min(max(cornerRadius, 0), min(bounds.width, bounds.height) / 2)
        platter.layer.cornerCurve = usesContinuousCorners ? .continuous : .circular
        platter.layer.cornerRadius = radius
        wash.frame = bounds
        wash.cornerCurve = platter.layer.cornerCurve
        wash.cornerRadius = radius
        updateEdges()
        updateShadow()
        CATransaction.commit()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyAppearance()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshBlur()
    }

    private func refreshBlur() {
        // Keep a single paused interpolation while attached. Never animate
        // the rest of the platter, and release it when a cell is recycled.
        if let old = blurAnimator, old.state == .active {
            old.stopAnimation(true)
        }
        blurAnimator = nil
        platter.effect = nil
        guard window != nil else { return }
        let effect = UIBlurEffect(style: .systemUltraThinMaterial)
        let animator = UIViewPropertyAnimator(duration: 1, curve: .linear) { [weak self] in
            self?.platter.effect = effect
        }
        animator.scrubsLinearly = true
        blurAnimator = animator
        animator.pauseAnimation()
        animator.fractionComplete = tone == .standard ? 0.18 : 0.14
    }

    private func updateWash() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let white: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        switch tone {
        case .standard:
            white = dark ? 0.20 : 0.90
            top = dark ? 0.11 : 0.21
            bottom = dark ? 0.14 : 0.17
        case .quickIdle:
            // Option A: Dark mode uses translucent dark glass; Light mode uses
            // light translucent glass paired with dark idle glyphs.
            white = dark ? 0.20 : 0.93
            top = dark ? 0.14 : 0.34
            bottom = dark ? 0.17 : 0.28
        case .quickSelected:
            // A selected flashlight uses the native active glyph.
            white = 1.0
            top = 0.57
            bottom = 0.52
        }
        wash.colors = [UIColor(white: white, alpha: top).cgColor,
                       UIColor(white: white, alpha: bottom).cgColor]
    }

    private func applyAppearance() {
        updateWash()
        edgeKey = nil
        setNeedsLayout()
    }

    private func updateEdges() {
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : UIScreen.main.scale
        let raw = bounds.insetBy(dx: -1, dy: -1)
        var frame = raw
        if let window {
            let inWindow = convert(raw, to: window)
            if abs(inWindow.width - raw.width) < 0.01, abs(inWindow.height - raw.height) < 0.01 {
                let minX = floor(inWindow.minX * scale) / scale
                let minY = floor(inWindow.minY * scale) / scale
                let maxX = ceil(inWindow.maxX * scale) / scale
                let maxY = ceil(inWindow.maxY * scale) / scale
                frame = CGRect(x: raw.minX + minX - inWindow.minX, y: raw.minY + minY - inWindow.minY,
                               width: maxX - minX, height: maxY - minY)
            }
        }
        edgeShadeLayer.frame = frame
        edgeGlowLayer.frame = frame
        let dark = traitCollection.userInterfaceStyle == .dark
        let key: [CGFloat] = [bounds.width, bounds.height, frame.width, frame.height,
                              frame.minX, frame.minY, scale, cornerRadius, dark ? 1 : 0]
        guard key != edgeKey else { return }
        edgeKey = key
        let body = bounds.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let images = Self.edgeImages(size: frame.size, body: body, radius: cornerRadius, scale: scale, isDark: dark, antialias: true)
        edgeShadeLayer.contentsScale = scale
        edgeGlowLayer.contentsScale = scale
        edgeShadeLayer.contents = images.shade
        edgeGlowLayer.contents = images.glow
    }

    private func updateShadow() {
        let size = bounds.size
        let key = [size.width, size.height, cornerRadius]
        guard key != shadowKey else { return }
        shadowKey = key
        let sigma: CGFloat = 2.8
        let offset: CGFloat = 8.03
        let margin = (sigma * 3 + offset).rounded(.up)
        shadowLayer.frame = bounds.insetBy(dx: -margin, dy: -margin)
        shadowLayer.contentsScale = 2
        shadowLayer.contents = Self.shadowImage(bar: size, cornerRadius: cornerRadius, margin: margin, sigma: sigma,
                                                offset: offset, opacity: 0.012, scale: 2)
    }


    static func ngRimCoverage(_ distance: CGFloat, normalX: CGFloat, normalY: CGFloat) -> CGFloat {
        let major = max(abs(normalX), abs(normalY))
        let minor = min(abs(normalX), abs(normalY))
        let outer = (major + minor) / 2
        let offset = abs(distance)
        if offset >= outer { return distance < 0 ? 1 : 0 }
        if offset <= (major - minor) / 2 || minor < 0.0001 {
            return min(max(0.5 - distance / major, 0), 1)
        }
        let tail = outer - offset
        let area = tail * tail / (2 * major * minor)
        return distance < 0 ? 1 - area : area
    }

    private static func edgeImages(size: CGSize, body: CGRect, radius requestedRadius: CGFloat, scale: CGFloat, isDark: Bool, antialias: Bool = false) -> (shade: CGImage?, glow: CGImage?) {
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return (nil, nil) }
        var shade = [UInt8](repeating: 0, count: width * height * 4)
        var glow = [UInt8](repeating: 0, count: width * height * 4)
        let glowProfile = isDark ? darkEdgeGlow : lightEdgeGlow
        let radius = min(max(requestedRadius, 0), min(body.width, body.height) / 2) * scale
        let centerX = body.midX * scale, centerY = body.midY * scale
        let straightX = body.width * scale / 2 - radius
        let straightY = body.height * scale / 2 - radius
        func profile(_ values: [CGFloat], at depth: CGFloat) -> CGFloat {
            let position = depth - 0.5
            guard position < CGFloat(values.count - 1) else { return 0 }
            if position <= 0 { return values[0] }
            let index = Int(position)
            let fraction = position - CGFloat(index)
            return values[index] + (values[index + 1] - values[index]) * fraction
        }
        for y in 0..<height {
            for x in 0..<width {
                let dx = CGFloat(x) + 0.5 - centerX, dy = CGFloat(y) + 0.5 - centerY
                let qx = abs(dx) - straightX, qy = abs(dy) - straightY
                let sy: CGFloat = dy < 0 ? -1 : 1
                let normalX: CGFloat, normalY: CGFloat, distance: CGFloat
                if qx > 0 && qy > 0 {
                    let length = (qx * qx + qy * qy).squareRoot()
                    distance = length - radius
                    normalX = qx / length
                    normalY = sy * qy / length
                } else if qx > qy {
                    distance = qx - radius
                    normalX = 1
                    normalY = 0
                } else {
                    distance = qy - radius
                    normalX = 0
                    normalY = sy
                }
                let side = pow(normalX * normalX, 3)
                let vertical = pow(normalY * normalY, 0.8)
                var shadeAlpha: CGFloat = 0
                var glowLevel: CGFloat = 0
                if antialias {
                    let inside = ngRimCoverage(distance, normalX: normalX, normalY: normalY)
                    let near = ngRimCoverage(distance - 1, normalX: normalX, normalY: normalY)
                    let far = ngRimCoverage(distance - 2, normalX: normalX, normalY: normalY)
                    shadeAlpha = (near - inside) * (isDark ? 0.70 * side : 0.12 + 0.23 * side)
                        + (far - near) * (isDark ? 0.34 * side : 0.06 + 0.11 * side)
                    if inside > 0 {
                        let depth = max(-distance, 0)
                        glowLevel = profile(glowProfile, at: depth) * vertical * inside
                        if normalY < 0 {
                            shadeAlpha += 0.016 * exp(-pow((depth - 33) / 18, 2)) * normalY * normalY * inside
                        }
                        shadeAlpha += 0.021 * exp(-pow(depth / 35, 2)) * normalX * normalX * inside
                    }
                } else if distance >= 0 {
                    if distance < 1 {
                        shadeAlpha = isDark ? 0.70 * side : 0.12 + 0.23 * side
                    } else if distance < 2 {
                        shadeAlpha = isDark ? 0.34 * side : 0.06 + 0.11 * side
                    }
                } else {
                    let depth = -distance
                    glowLevel = profile(glowProfile, at: depth) * vertical
                    if normalY < 0 {
                        shadeAlpha = 0.016 * exp(-pow((depth - 33) / 18, 2)) * normalY * normalY
                    }
                    shadeAlpha += 0.021 * exp(-pow(depth / 35, 2)) * normalX * normalX
                }
                let offset = (y * width + x) * 4
                let shadeByte = UInt8(min(max(shadeAlpha, 0), 1) * 255)
                shade[offset + 3] = shadeByte
                let glowByte = UInt8(min(max(glowLevel, 0), 255))
                glow[offset] = glowByte
                glow[offset + 1] = glowByte
                glow[offset + 2] = glowByte
                glow[offset + 3] = glowByte
            }
        }
        func image(_ bytes: inout [UInt8]) -> CGImage? {
            bytes.withUnsafeMutableBytes { buffer -> CGImage? in
                CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                          space: space, bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage()
            }
        }
        return (image(&shade), image(&glow))
    }

    static func shadowImage(bar: CGSize, cornerRadius: CGFloat, margin: CGFloat, sigma: CGFloat, offset: CGFloat, opacity: CGFloat, scale: CGFloat) -> CGImage? {
        let width = Int(((bar.width + 2 * margin) * scale).rounded())
        let height = Int(((bar.height + 2 * margin) * scale).rounded())
        let rows = max(Int((bar.height * scale).rounded()), 1)
        guard width > 0, height > 0 else { return nil }
        let spread = max(sigma * scale, 0.5) * 2.0.squareRoot()
        let radius = min(max(cornerRadius, 0), min(bar.width, bar.height) / 2) * scale
        let left = margin * scale
        var horizontal = [Float](repeating: 0, count: rows * width)
        for row in 0..<rows {
            let y = max(0, abs(CGFloat(row) + 0.5 - bar.height * scale / 2) - (bar.height * scale / 2 - radius))
            let half = max(radius * radius - y * y, 0).squareRoot()
            let start = left + radius - half
            let end = left + bar.width * scale - radius + half
            for column in 0..<width {
                let x = CGFloat(column) + 0.5
                horizontal[row * width + column] = Float(0.5 * (erfc((x - end) / spread) - erfc((x - start) / spread)))
            }
        }
        let top = (margin + offset) * scale
        let norm = 1 / (max(sigma * scale, 0.5) * (2 * CGFloat.pi).squareRoot())
        var vertical = [Float](repeating: 0, count: height * rows)
        for pixel in 0..<height {
            for row in 0..<rows {
                let distance = (CGFloat(pixel) - CGFloat(row) - top) / max(sigma * scale, 0.5)
                vertical[pixel * rows + row] = Float(norm * exp(-0.5 * distance * distance))
            }
        }
        var coverage = [Float](repeating: 0, count: height * width)
        vDSP_mmul(vertical, 1, horizontal, 1, &coverage, 1, vDSP_Length(height), vDSP_Length(width), vDSP_Length(rows))
        var bytes = [UInt8](repeating: 0, count: height * width * 4)
        for index in 0..<(height * width) {
            bytes[index * 4 + 3] = UInt8(min(max(CGFloat(coverage[index]) * opacity, 0), 1) * 255 + 0.5)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return bytes.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}
