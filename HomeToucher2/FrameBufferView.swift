//
//  FrameBufferView.swift
//  HomeToucher2
//
//  Created by Yuval Rakavy on 02/11/2016.
//  Copyright © 2016 Yuval Rakavy. All rights reserved.
//

import PanelEngine
import UIKit

/// Shows the panel's picture and tells where on it a finger is.
final class FrameBufferView: UIView {
    /// Called when the size or the safe area may have changed.
    var onLayout: (() -> Void)?
    /// A finger went down on a panel pixel, or up again.
    var onTouch: ((_ down: Bool, _ x: Int, _ y: Int) -> Void)?
    /// Two fingers were held on the view.
    var onHold: (() -> Void)?

    var panelName = UIDevice.current.name
    var isDimmed = false { didSet { pictureLayer.opacity = isDimmed ? 0.4 : 1 } }

    private let pictureLayer = CALayer()
    private var picture: CGImage?
    private var geometry: PanelGeometry?
    private var lastPressed: (x: Int, y: Int)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        pictureLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer.addSublayer(pictureLayer)

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressed)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.numberOfTouchesRequired = 2
        hold.minimumPressDuration = 1
        addGestureRecognizer(hold)

        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Panel")
        // VoiceOver cannot read the picture, so it hands touches to the panel.
        accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder: NSCoder) { fatalError("created in code only") }

    /// This view as the servers know it, in pixels.
    var panel: PanelDescription {
        let device = UIDevice.current
        let formFactor = switch device.userInterfaceIdiom {
        case .pad: "iPad"
        case .phone: "iPhone"
        default: "Unknown"
        }
        let area = area
        var panel = PanelDescription(name: panelName, width: area.width, height: area.height,
                                     formFactor: formFactor, device: device.model)
        panel.safeTop = area.safeTop
        panel.safeBottom = area.safeBottom
        panel.safeLeft = area.safeSide
        panel.safeRight = area.safeSide
        return panel
    }

    private var area: PanelArea {
        PanelArea(view: bounds.size, safeTop: safeAreaInsets.top, safeBottom: safeAreaInsets.bottom,
                  safeLeft: safeAreaInsets.left, safeRight: safeAreaInsets.right,
                  fold: fold, scale: traitCollection.displayScale)
    }

    /// The top of the fold, while an iPhone Duo is half open with the fold running from side to side.
    private var fold: CGFloat? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).first { $0.isActive && $0.frame.width > $0.frame.height }?.frame.minY
    }

    func show(_ image: CGImage) {
        picture = image
        placePicture()
        pictureLayer.contents = image
    }

    func clear() {
        picture = nil
        geometry = nil
        pictureLayer.contents = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placePicture()
        onLayout?()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        placePicture()
        onLayout?()
    }

    private func placePicture() {
        guard let picture else { return }
        geometry = PanelGeometry(picture: CGSize(width: picture.width, height: picture.height),
                                 area: area.frame, scale: traitCollection.displayScale)
        if let geometry { pictureLayer.frame = geometry.frame }
    }

    // MARK: Touch

    /// The panel pixel under a finger, or nil beside the picture.
    private func pixel(under recognizer: UIGestureRecognizer) -> (x: Int, y: Int)? {
        geometry?.pixel(at: recognizer.location(in: self))
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let (x, y) = pixel(under: recognizer) else { return }
        onTouch?(true, x, y)
        onTouch?(false, x, y)
    }

    @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
        let pixel = pixel(under: recognizer)
        switch recognizer.state {
        case .began:
            guard let pixel else { return }
            lastPressed = pixel
            onTouch?(true, pixel.x, pixel.y)
        case .changed:
            // Movement is not sent, as in every earlier version. The finger may slide off the picture.
            if let pixel, lastPressed != nil { lastPressed = pixel }
        case .ended, .cancelled, .failed:
            guard let last = lastPressed else { return }
            lastPressed = nil
            let (x, y) = pixel ?? last
            onTouch?(false, x, y)
        default:
            break
        }
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began { onHold?() }
    }
}
