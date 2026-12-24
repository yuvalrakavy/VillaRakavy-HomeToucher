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
    /// Assistive technology used an item of the screen's list. Returns the request's number if one was sent.
    var onAction: ((PanelAction, _ item: String) -> Int?)?
    /// VoiceOver moved to an item of the screen's list.
    var onReading: (() -> Void)?
    /// Two fingers were held on the view.
    var onHold: (() -> Void)?

    var panelName = UIDevice.current.name
    var isDimmed = false { didSet { pictureLayer.opacity = isDimmed ? 0.4 : 1 } }

    private let pictureLayer = CALayer()
    private var picture: CGImage?
    private var geometry: PanelGeometry?
    private var screen: PanelScreen?
    private var elements: [ItemElement] = []
    private lazy var menu = MenuElement(in: self)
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

        describePicture()
    }

    required init?(coder: NSCoder) { fatalError("created in code only") }

    /// This device as the servers know it.
    func panel(_ size: PanelSize) -> PanelDescription {
        let device = UIDevice.current
        let formFactor = switch device.userInterfaceIdiom {
        case .pad: "iPad"
        case .phone: "iPhone"
        default: "Unknown"
        }
        var panel = PanelDescription(name: panelName, width: size.width, height: size.height,
                                     formFactor: formFactor, device: device.model)
        panel.safeTop = size.safeTop
        panel.safeBottom = size.safeBottom
        panel.safeLeft = size.safeSide
        panel.safeRight = size.safeSide
        return panel
    }

    /// Tells apart the screens that can show the app, except those of an iPhone Duo: they share a panel.
    var screenName: String? {
        guard let screen = window?.windowScene?.screen else { return nil }
        var name = Self.model
        if UIDevice.current.userInterfaceIdiom == .pad {
            let size = screen.nativeBounds.size
            name += " \(Int(max(size.width, size.height)))x\(Int(min(size.width, size.height)))"
        }
        return name
    }

    /// Such as "iPhone17,3".
    private static let model: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    var area: PanelArea {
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
        // A finger that is down now was meant for the old picture. Lifting it must do nothing in the next house.
        for recognizer in gestureRecognizers ?? [] where recognizer.isEnabled {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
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
        let old = geometry
        geometry = PanelGeometry(picture: CGSize(width: picture.width, height: picture.height),
                                 area: area.frame, scale: traitCollection.displayScale)
        if let geometry { pictureLayer.frame = geometry.frame }
        placeElements()
        // VoiceOver's frame would stay at the old place.
        if geometry != old, screen != nil { notify(.layoutChanged) }
    }

    // MARK: Accessibility

    /// Offers what is on the screen to assistive technology. Without a list the picture is one element.
    func describe(_ new: PanelScreen?) {
        guard new != screen else { return }
        let old = screen
        screen = new
        guard let new else {
            elements = []
            describePicture()
            notify(.screenChanged, self)
            return
        }
        // VoiceOver keeps its place on an element that stays.
        let known = Dictionary(elements.map { ($0.item.id, $0) }) { first, _ in first }
        elements = new.items.map { item in
            let element = known[item.id] ?? ItemElement(item, in: self)
            element.show(item, language: new.language)
            return element
        }
        isAccessibilityElement = false
        accessibilityTraits = .none
        accessibilityAttributedLabel = new.title.map { Self.spoken($0, new.language) }
        accessibilityContainerType = .semanticGroup
        accessibilityElements = elements + [menu]
        placeElements()
        if old?.id != new.id {
            notify(.screenChanged, elements.first ?? menu)
        } else if old?.items.map(\.id) != new.items.map(\.id) {
            // Not for other changes: a clock on the screen would interrupt VoiceOver every second.
            notify(.layoutChanged)
        }
    }

    /// The server refused what an item asked for.
    func actionRefused(_ request: Int) {
        for element in elements { element.refused(request) }
    }

    /// The connection goes on behind the bar and the settings. VoiceOver must not lose its place there.
    private func notify(_ notification: UIAccessibility.Notification, _ element: Any? = nil) {
        let focused = UIAccessibility.focusedElement(using: .notificationVoiceOver)
        let isHere = (focused as? UIAccessibilityElement)?.accessibilityContainer as? UIView === self
        guard focused == nil || focused as? UIView === self || isHere else { return }
        UIAccessibility.post(notification: notification, argument: element)
    }

    /// The list and the app may have different languages, and a voice of the wrong one skips the text.
    private static func spoken(_ text: String, _ language: String?) -> NSAttributedString {
        NSAttributedString(string: text, attributes: language.map { [.accessibilitySpeechLanguage: $0] })
    }

    /// A text of the app itself.
    private static func spoken(own text: String) -> NSAttributedString {
        spoken(text, Bundle.main.preferredLocalizations.first)
    }

    private func describePicture() {
        accessibilityElements = nil
        accessibilityContainerType = .none
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Panel")
        // VoiceOver cannot read the picture, so it hands touches to the panel.
        accessibilityTraits = .allowsDirectInteraction
    }

    private func placeElements() {
        guard let geometry else { return }
        for element in elements {
            element.accessibilityFrameInContainerSpace = geometry.place(element.item.frame)
            element.point = element.item.point.map { geometry.middle(ofPixel: $0) }
        }
        // Along the edge, where it covers no button.
        menu.accessibilityFrameInContainerSpace = CGRect(x: 0, y: 0, width: bounds.width, height: 8)
    }

    /// VoiceOver's double tap with two fingers opens the bar, wherever its place is.
    override func accessibilityPerformMagicTap() -> Bool {
        onHold?()
        return true
    }

    /// Opens the bar. Holding two fingers does not reach the view while VoiceOver reads its elements.
    private final class MenuElement: UIAccessibilityElement {
        init(in view: FrameBufferView) {
            super.init(accessibilityContainer: view)
            accessibilityLabel = String(localized: "Homes and settings")
            accessibilityTraits = .button
        }

        override func accessibilityActivate() -> Bool {
            (accessibilityContainer as? FrameBufferView)?.onHold?()
            return true
        }
    }

    private final class ItemElement: UIAccessibilityElement {
        private(set) var item: PanelScreen.Item
        /// Where a finger reaches it in the view, when that is not its middle.
        var point: CGPoint?
        /// The last request, while its result is awaited. VoiceOver read the state before the server changed it.
        private var awaited: (request: Int, until: ContinuousClock.Instant)?

        init(_ item: PanelScreen.Item, in view: FrameBufferView) {
            self.item = item
            super.init(accessibilityContainer: view)
        }

        func show(_ item: PanelScreen.Item, language: String?) {
            self.item = item
            accessibilityLabel = item.label
            let state = item.isOn.map { $0 ? String(localized: "On") : String(localized: "Off") }
            let value = NSMutableAttributedString()
            if let state { value.append(FrameBufferView.spoken(own: state)) }
            if let text = item.value {
                if value.length > 0 { value.append(NSAttributedString(string: ", ")) }
                value.append(FrameBufferView.spoken(text, language))
            }
            if let awaited, value.string != accessibilityValue ?? "" {
                self.awaited = nil
                if awaited.until > .now, accessibilityElementIsFocused() {
                    UIAccessibility.post(notification: .announcement, argument: value)
                }
            }
            accessibilityAttributedValue = value.length > 0 ? value : nil
            accessibilityLanguage = language
            accessibilityIdentifier = item.name ?? item.id
            var traits: UIAccessibilityTraits = switch item.kind {
            case .text: .staticText
            case .image: .image
            case .button: .button
            case .slider:
                if !item.actions.isDisjoint(with: [.raise, .lower]) { .adjustable }
                else if item.actions.contains(.press) { .button }
                else { .staticText }
            }
            if !item.isEnabled { traits.insert(.notEnabled) }
            accessibilityTraits = traits
            // So that Voice Control and Switch Control pass over the texts.
            accessibilityRespondsToUserInteraction = item.isEnabled && !item.actions.isEmpty
            accessibilityCustomActions = !can(.hold) ? nil : [
                UIAccessibilityCustomAction(attributedName: FrameBufferView.spoken(own: String(localized: "Long press"))) { [weak self] _ in
                    self?.act(.hold) ?? false
                },
            ]
        }

        func refused(_ request: Int) {
            if awaited?.request == request { awaited = nil }
        }

        override var accessibilityActivationPoint: CGPoint {
            get {
                guard let point, let view = accessibilityContainer as? UIView else { return super.accessibilityActivationPoint }
                return UIAccessibility.convertToScreenCoordinates(CGRect(origin: point, size: .zero), in: view).origin
            }
            set { super.accessibilityActivationPoint = newValue }
        }

        private func can(_ action: PanelAction) -> Bool { item.isEnabled && item.actions.contains(action) }

        @discardableResult
        private func act(_ action: PanelAction) -> Bool {
            guard can(action),
                  let request = (accessibilityContainer as? FrameBufferView)?.onAction?(action, item.id) else { return false }
            awaited = (request, .now + .seconds(5))
            return true
        }

        override func accessibilityElementDidBecomeFocused() {
            (accessibilityContainer as? FrameBufferView)?.onReading?()
        }

        /// Always handled. Otherwise iOS would tap the picture there, whatever is on it by then.
        override func accessibilityActivate() -> Bool {
            act(.press)
            return true
        }

        override func accessibilityIncrement() { act(.raise) }
        override func accessibilityDecrement() { act(.lower) }
    }

    // MARK: Touch

    /// The panel pixel under a finger, or nil beside the picture. The menu item lies over the picture, so a
    /// touch that VoiceOver passes on for it is not meant for the panel.
    private func pixel(under recognizer: UIGestureRecognizer) -> (x: Int, y: Int)? {
        let focused = UIAccessibility.focusedElement(using: .notificationVoiceOver) as? MenuElement
        return focused === menu ? nil : geometry?.pixel(at: recognizer.location(in: self))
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
