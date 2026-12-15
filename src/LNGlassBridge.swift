import UIKit

@_cdecl("LNCreateGlassPlatter")
@MainActor
public func LNCreateGlassPlatter() -> UnsafeMutableRawPointer {
    let view = GlassPlatterView(frame: .zero)
    view.accessibilityElementsHidden = true
    return Unmanaged.passRetained(view).toOpaque()
}
