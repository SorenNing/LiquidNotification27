import UIKit

@_cdecl("LNCreateGlassPlatter")
@MainActor
public func LNCreateGlassPlatter() -> UnsafeMutableRawPointer {
    let view = GlassPlatterView(frame: .zero)
    view.accessibilityElementsHidden = true
    return Unmanaged.passRetained(view).toOpaque()
}

@_cdecl("LNSetGlassPlatterRadius")
@MainActor
public func LNSetGlassPlatterRadius(_ pointer: UnsafeMutableRawPointer, _ radius: Double, _ continuous: Int32) {
    let view = Unmanaged<GlassPlatterView>.fromOpaque(pointer).takeUnretainedValue()
    view.cornerRadius = CGFloat(radius)
    view.usesContinuousCorners = continuous != 0
}

@_cdecl("LNSetGlassPlatterTone")
@MainActor
public func LNSetGlassPlatterTone(_ pointer: UnsafeMutableRawPointer, _ tone: Int32) {
    let view = Unmanaged<GlassPlatterView>.fromOpaque(pointer).takeUnretainedValue()
    view.tone = GlassPlatterView.Tone(rawValue: tone) ?? .standard
}
