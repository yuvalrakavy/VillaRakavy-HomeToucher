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
class FrameBufferView: UIView {
    private let pictureLayer = CALayer()
    private var picture: CGImage?
    private var geometry: PanelGeometry?

    /// Called when the size or the safe area may have changed.
    var onLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        pictureLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer.insertSublayer(pictureLayer, at: 0)
    }

    /// This view as the servers know it, in pixels.
    var panel: PanelDescription {
        let scale = traitCollection.displayScale
        let device = UIDevice.current
        let formFactor = switch device.userInterfaceIdiom {
        case .pad: "iPad"
        case .phone: "iPhone"
        default: "Unknown"
        }
        var panel = PanelDescription(name: device.name, width: Int(bounds.width * scale), height: Int(bounds.height * scale),
                                     formFactor: formFactor, device: device.model)
        panel.safeTop = Int(safeAreaInsets.top * scale)
        panel.safeBottom = Int(safeAreaInsets.bottom * scale)
        panel.safeLeft = Int(safeAreaInsets.left * scale)
        panel.safeRight = Int(safeAreaInsets.right * scale)
        return panel
    }

    func show(_ image: CGImage) {
        picture = image
        placePicture()
        pictureLayer.contents = image
    }

    /// The panel pixel under a finger, or nil beside the picture.
    func pixel(under recognizer: UIGestureRecognizer) -> (x: Int, y: Int)? {
        geometry?.pixel(at: recognizer.location(in: self))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placePicture()
        onLayout?()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onLayout?()
    }

    private func placePicture() {
        guard let picture else { return }
        geometry = PanelGeometry(picture: CGSize(width: picture.width, height: picture.height),
                                 view: bounds.size, scale: traitCollection.displayScale)
        if let geometry { pictureLayer.frame = geometry.frame }
    }
}
