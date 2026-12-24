//
//  HomeTouchZoneSelectionControllerViewController.swift
//  HomeToucher2
//
//  Created by Yuval Rakavy on 12.10.2015.
//  Copyright © 2015 Yuval Rakavy. All rights reserved.
//

import PanelEngine
import UIKit

class HomeTouchZoneSelectionViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    weak var controller: HomeTouchViewController?

    /// The saved zones and those on this network.
    private var list: [String] = []
    private var browsing: Task<Void, Never>?

    @IBOutlet weak var homeTouchManagerServiceTable: UITableView?
    @IBOutlet weak var theTitle: UINavigationItem?
    @IBOutlet weak var editButton: UIBarButtonItem?
    @IBOutlet weak var navigationBar: UINavigationBar!
    @IBOutlet weak var backButton: UIBarButtonItem!

    private func found(_ names: [String]) {
        let new = Set(names).subtracting(list).sorted()
        guard !new.isEmpty else { return }
        list += new
        homeTouchManagerServiceTable?.reloadData()
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        return 4
    }
    
    func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 {
            return list.count
        }
        else {
            return 1
        }
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            guard indexPath.row < list.count else { return UITableViewCell() }
            let cell = tableView.dequeueReusableCell(withIdentifier: "ZoneEntry") as? ZoneEntry
            let model = controller?.model
            let isCurrent = model?.useSpecificServer == false && list[indexPath.row] == model?.homeTouchManagerServiceName
            cell?.selectedCheckmark.text = isCurrent ? "✓" : ""
            cell?.name.text = list[indexPath.row]
            return cell ?? UITableViewCell()
        }
        else if indexPath.section == 1 {
            let aCell = tableView.dequeueReusableCell(withIdentifier: "cacheControl") as? CacheControlCell

            if let cell = aCell, let controller {
                let model = controller.model
                cell.cacheInfoLabel.text = "(\(controller.cache.size.formatted(.byteCount(style: .file))))"
                cell.cacheLabel.isEnabled = !model.DisableCaching
                cell.cacheInfoLabel.isEnabled = !model.DisableCaching
                cell.cacheEnableSwitch.isOn = !model.DisableCaching
            }

            return aCell ?? UITableViewCell()
        }
        else if indexPath.section == 2 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "geoEnable") as? GeoSelectCell

            cell?.controller = controller
            cell?.update()
            return cell ?? UITableViewCell()
        }
        else if indexPath.section == 3 {
            let aCell = tableView.dequeueReusableCell(withIdentifier: "specificServer") as? SpecificServerCell

            if let cell = aCell {
                cell.setup(controller)
            }

            return aCell ?? UITableViewCell()
        }
        else if indexPath.section == 4 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "iBeacon") as? iBeaconCell

            #if BL_BEACON
            if let controller, let beacon = controller.beacon {
                cell?.setup(delegate: beacon, model: controller.model)
            }
            #endif

            return cell ?? UITableViewCell()
        }
        else {
            return UITableViewCell()
        }
    }
    
    func tableView(_: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == UITableViewCell.EditingStyle.delete && indexPath.section == 0 && indexPath.row < list.count {
            controller?.model.remove(zone: list[indexPath.row])
            list.remove(at: indexPath.row)
            homeTouchManagerServiceTable?.deleteRows(at: [indexPath], with: UITableView.RowAnimation.automatic)
            backButton.isEnabled = controller?.model.target != nil
        }
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 0 {
            guard indexPath.row < list.count else { return }
            // Choosing a zone ends the direct connection to an address entered by hand.
            controller?.model.useSpecificServer = false
            controller?.select(zone: list[indexPath.row])
            dismiss(animated: true)
        }
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        return indexPath.section == 0
    }
    
    @IBAction func cancelPressed(_ sender: Any) {
        dismiss(animated: true)
    }
    
    @IBAction func editPressed(_ sender: Any) {
        if let tableView = homeTouchManagerServiceTable {
            tableView.isEditing = !tableView.isEditing
            
            if tableView.isEditing {
                navigationBar.topItem?.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(editPressed(_:)))
            }
            else {
                navigationBar.topItem?.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .edit, target: self, action: #selector(editPressed(_:)))
            }
        }
    }
    
    /// The permission to use the location changed.
    func redisplay() {
        homeTouchManagerServiceTable?.reloadRows(at: [IndexPath(row: 0, section: 2)], with: .none)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        theTitle?.title = NSLocalizedString("SelectHomeTouchManagerTitle", comment: "")
        homeTouchManagerServiceTable?.dataSource = self
        homeTouchManagerServiceTable?.delegate = self
        list = controller?.model.zones.names ?? []
        backButton.isEnabled = controller?.model.target != nil

        browsing = Task { [weak self] in
            for await zones in BonjourZones().zones() { self?.found(zones.map(\.name)) }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        browsing?.cancel()
        controller?.zoneSelectorClosed()
    }

    @IBAction func onClearCache(_ sender: Any) {
        controller?.cache.clear()
        homeTouchManagerServiceTable?.reloadData()
    }

    @IBAction func onSwitchEnableCaching(_ sender: Any) {
        guard let sw = sender as? UISwitch else { return }
        controller?.model.DisableCaching = !sw.isOn
        homeTouchManagerServiceTable?.reloadData()
    }
}

class ZoneEntry : UITableViewCell {
    
    @IBOutlet weak var selectedCheckmark: UILabel!
    @IBOutlet weak var name: UILabel!
}

class GeoZoneEntry: ZoneEntry {
    @IBOutlet weak var geoDescription: UILabel!
}

class GeoSelectCell: UITableViewCell {
    weak var controller: HomeTouchViewController?

    @IBOutlet weak var label: UILabel!
    @IBOutlet weak var geoSelectSwitch: UISwitch!

    @IBAction func geoSelectEnabled(_ sender: Any) {
        controller?.setGeoSelect(geoSelectSwitch.isOn)
        update()
    }

    func update() {
        guard let controller else { return }
        geoSelectSwitch.isEnabled = controller.isLocationAllowed
        label.isEnabled = controller.isLocationAllowed
        geoSelectSwitch.isOn = controller.isGeoSelectEnabled
    }
}

class CacheControlCell : UITableViewCell {
    
    @IBOutlet weak var cacheLabel: UILabel!
    @IBOutlet weak var cacheInfoLabel: UILabel!
    @IBOutlet weak var cacheEnableSwitch: UISwitch!
}

class SpecificServerCell: UITableViewCell {
    private weak var controller: HomeTouchViewController?

    @IBOutlet weak var specificServerSwitch: UISwitch!
    @IBOutlet weak var connectToLabel: UILabel!
    @IBOutlet weak var specificServerAddress: UITextField!

    func setup(_ controller: HomeTouchViewController?) {
        self.controller = controller
        guard let model = controller?.model else { return }
        specificServerSwitch.isOn = model.useSpecificServer
        specificServerAddress.text = model.specificServerAddress
        specificServerAddress.isEnabled = model.useSpecificServer
        connectToLabel.isEnabled = model.useSpecificServer
    }

    @IBAction func specificServerSwitchChanged(_ sender: Any) {
        connectToLabel.isEnabled = specificServerSwitch.isOn
        specificServerAddress.isEnabled = specificServerSwitch.isOn
        controller?.model.useSpecificServer = specificServerSwitch.isOn
        closeIfComplete()
    }

    @IBAction func specificServerEditingDone(_ sender: Any) {
        controller?.model.specificServerAddress = specificServerAddress.text
        closeIfComplete()
    }

    /// Without a usable address the selector stays open, so that one can be typed.
    private func closeIfComplete() {
        guard let controller, controller.model.useSpecificServer, controller.model.target != nil else { return }
        controller.dismiss(animated: true)
    }
}

class iBeaconCell : UITableViewCell {
    var model: HomeTouchModel?
    
    var delegate: BeaconDelegate?
    
    func setup(delegate: BeaconDelegate, model: HomeTouchModel) {
        self.delegate = delegate
        self.model = model
        
        let info = model.beaconInfo
        
        self.majorTextField.text = String(info.major)
        self.minorTextField.text = String(info.minor)
        
        if model.beaconState && delegate.canBeActivated {
            iBeaconSwitch.isOn = true
        }
        else {
            iBeaconSwitch.isOn = false
        }
    }
    
    @IBOutlet weak var iBeaconSwitch: UISwitch!
    
    @IBOutlet weak var majorLabel: UILabel!
    @IBOutlet weak var majorTextField: UITextField!
    @IBOutlet weak var minorLabel: UILabel!
    @IBOutlet weak var minorTextField: UITextField!
    
    @IBAction func beaconStateChanged(_ sender: Any) {
        if self.iBeaconSwitch.isOn {
            guard let major = UInt16(self.majorTextField.text ?? "") else {
                showAlert("InvalidBeaconMajor")
                self.iBeaconSwitch.setOn(false, animated: true)
                return
            }
            
            guard let minor = UInt16(self.minorTextField.text ?? "") else {
                showAlert("InvalidBeaconMinor")
                self.iBeaconSwitch.setOn(false, animated: true)
                return
            }
            
            guard self.delegate?.canBeActivated ?? false else {
                showAlert("BluetoothNotActive")
                self.iBeaconSwitch.setOn(false, animated: true)
                return
            }
            
            NSLog("Enabling iBeacon with: major: \(major) minor: \(minor)")
            
            self.majorLabel.isEnabled = false
            self.majorTextField.isEnabled = false
            self.minorLabel.isEnabled = false
            self.minorTextField.isEnabled = false
            
            self.model?.beaconState = true
            self.delegate?.activate(info: iBeaconInfo(major, minor))
        }
        else {
            self.majorLabel.isEnabled = true
            self.majorTextField.isEnabled = true
            self.minorLabel.isEnabled = true
            self.minorTextField.isEnabled = true

            self.model?.beaconState = false
            self.delegate?.deactivate()
        }
    }
    
    func showAlert(_ messageId: String) {
        func getViewController() -> UIViewController? {
            var responder: UIResponder? = self
            
            while responder != nil {
                if responder is UIViewController {
                    return responder as? UIViewController
                }
                
                responder = responder?.next
            }
            
            return nil
        }
        
        let title = NSLocalizedString(messageId + "Title", comment: "")
        let message = NSLocalizedString(messageId + "Message", comment: "")
        
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: nil))
        
        getViewController()?.present(alert, animated: true, completion: nil)
    }
}

