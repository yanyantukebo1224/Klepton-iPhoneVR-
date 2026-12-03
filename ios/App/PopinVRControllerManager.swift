import Foundation
import GameController
import CoreMotion
import simd

/// Physical controllers are deliberately independent from Vision hand joints.
/// A Joy-Con supplies orientation and buttons; Vision supplies the wrist
/// position when it can see the hand. Neither stream overwrites the other.
final class PopinVRControllerManager {
    private struct Binding {
        let controller: GCController
        let sides: [Int] // 0 = left, 1 = right
    }
    private struct HandAnchor {
        let position: SIMD3<Float>
        let orientation: simd_quatf
    }
    private struct Calibration {
        let motionAtCalibration: simd_quatf
        let handAtCalibration: simd_quatf
    }

    private var bindings: [ObjectIdentifier: Binding] = [:]
    private var anchors: [Int: HandAnchor] = [:]
    private var calibrations: [Int: Calibration] = [:]
    private var started = false
    var onControllerCountChanged: ((Int) -> Void)?

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(controllerConnected(_:)),
            name: .GCControllerDidConnect, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(controllerDisconnected(_:)),
            name: .GCControllerDidDisconnect, object: nil
        )
        GCController.controllers().forEach(add)
    }

    func stop() {
        guard started else { return }
        started = false
        NotificationCenter.default.removeObserver(self)
        for side in 0..<2 {
            klClearControllerPose(Int32(side))
            klSetControllerInput(Int32(side), 0, 0, 0, 0, 0, 0)
        }
        bindings.removeAll()
        anchors.removeAll()
        calibrations.removeAll()
        onControllerCountChanged?(0)
    }

    func updateHands(_ hands: [PopinVROpenXRHandSkeleton]) {
        var seen = Set<Int>()
        for hand in hands where hand.joints.count == 26 {
            let side = hand.side == .left ? 0 : 1
            seen.insert(side)
            let wrist = hand.joints[1]
            anchors[side] = HandAnchor(position: wrist.position, orientation: wrist.orientation)
            if calibrations[side] == nil,
               let motion = motionQuaternion(for: side),
               let anchor = anchors[side] {
                calibrations[side] = Calibration(
                    motionAtCalibration: motion,
                    handAtCalibration: anchor.orientation
                )
            }
            publishPose(side)
        }

        for side in 0..<2 where !seen.contains(side) {
            anchors.removeValue(forKey: side)
            calibrations.removeValue(forKey: side)
            klClearControllerPose(Int32(side))
        }
    }

    @objc private func controllerConnected(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        add(controller)
    }

    @objc private func controllerDisconnected(_ notification: Notification) {
        guard let controller = notification.object as? GCController else { return }
        let key = ObjectIdentifier(controller)
        guard let binding = bindings.removeValue(forKey: key) else { return }
        for side in binding.sides {
            let stillDriven = bindings.values.contains { $0.sides.contains(side) }
            if !stillDriven {
                calibrations.removeValue(forKey: side)
                klClearControllerPose(Int32(side))
                klSetControllerInput(Int32(side), 0, 0, 0, 0, 0, 0)
            }
        }
        onControllerCountChanged?(bindings.count)
    }

    private func add(_ controller: GCController) {
        let key = ObjectIdentifier(controller)
        guard bindings[key] == nil else { return }
        let name = (controller.vendorName ?? "").lowercased()
        let sides: [Int]
        if name.contains("joy-con") && (name.contains("(l)") || name.contains("left")) {
            sides = [0]
        } else if name.contains("joy-con") && (name.contains("(r)") || name.contains("right")) {
            sides = [1]
        } else {
            // A paired Joy-Con or a conventional dual-stick pad drives both
            // logical hands. Separate Joy-Con names are assigned individually.
            sides = [0, 1]
        }
        bindings[key] = Binding(controller: controller, sides: sides)

        controller.extendedGamepad?.valueChangedHandler = { [weak self, weak controller] _, _ in
            guard let self, let controller else { return }
            DispatchQueue.main.async { self.publishInput(for: controller) }
        }
        controller.microGamepad?.valueChangedHandler = { [weak self, weak controller] _, _ in
            guard let self, let controller else { return }
            DispatchQueue.main.async { self.publishInput(for: controller) }
        }
        controller.motion?.valueChangedHandler = { [weak self, weak controller] _ in
            guard let self, let controller else { return }
            DispatchQueue.main.async {
                guard let binding = self.bindings[ObjectIdentifier(controller)] else { return }
                for side in binding.sides { self.publishPose(side) }
            }
        }
        publishInput(for: controller)
        onControllerCountChanged?(bindings.count)
    }

    private func motionQuaternion(for side: Int) -> simd_quatf? {
        for binding in bindings.values where binding.sides.contains(side) {
            guard let q = binding.controller.motion?.attitude.quaternion else { continue }
            return simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
        }
        return nil
    }

    private func publishPose(_ side: Int) {
        guard let anchor = anchors[side],
              let currentMotion = motionQuaternion(for: side),
              let calibration = calibrations[side] else { return }
        let reference = calibration.motionAtCalibration
        let inverseReference = simd_quatf(
            ix: -reference.imag.x, iy: -reference.imag.y,
            iz: -reference.imag.z, r: reference.real
        )
        let delta = simd_mul(inverseReference, currentMotion)
        let orientation = simd_normalize(simd_mul(calibration.handAtCalibration, delta))
        let p = anchor.position
        klSetControllerPose(Int32(side), p.x, p.y, p.z,
                            orientation.imag.x, orientation.imag.y,
                            orientation.imag.z, orientation.real)
    }

    private func publishInput(for controller: GCController) {
        guard let binding = bindings[ObjectIdentifier(controller)] else { return }
        let pad = controller.extendedGamepad
        let micro = controller.microGamepad

        for side in binding.sides {
            var buttons: UInt32 = 0
            var indexTrigger: Float = 0
            var handTrigger: Float = 0
            var stickX: Float = 0
            var stickY: Float = 0

            if let pad {
                if side == 0 {
                    if pad.buttonX.isPressed { buttons |= 0x00000100 }
                    if pad.buttonY.isPressed { buttons |= 0x00000200 }
                    if pad.leftThumbstickButton?.isPressed == true { buttons |= 0x00000400 }
                    if pad.leftTrigger.value > 0.05 { buttons |= 0x10000000 }
                    if pad.leftShoulder.isPressed { buttons |= 0x20000000 }
                    indexTrigger = pad.leftTrigger.value
                    handTrigger = pad.leftShoulder.value
                    stickX = pad.leftThumbstick.xAxis.value
                    stickY = pad.leftThumbstick.yAxis.value
                } else {
                    if pad.buttonA.isPressed { buttons |= 0x00000001 }
                    if pad.buttonB.isPressed { buttons |= 0x00000002 }
                    if pad.rightThumbstickButton?.isPressed == true { buttons |= 0x00000004 }
                    if pad.rightTrigger.value > 0.05 { buttons |= 0x04000000 }
                    if pad.rightShoulder.isPressed { buttons |= 0x08000000 }
                    indexTrigger = pad.rightTrigger.value
                    handTrigger = pad.rightShoulder.value
                    stickX = pad.rightThumbstick.xAxis.value
                    stickY = pad.rightThumbstick.yAxis.value
                }
                if pad.buttonMenu.isPressed { buttons |= 0x00100000 }
                if pad.buttonOptions?.isPressed == true { buttons |= 0x00200000 }
            } else if let micro {
                if micro.buttonA.isPressed { buttons |= 0x00000001 }
                if micro.buttonX.isPressed { buttons |= 0x00000100 }
                stickX = micro.dpad.xAxis.value
                stickY = micro.dpad.yAxis.value
            }

            klSetControllerInput(Int32(side), buttons, 0,
                                 indexTrigger, handTrigger, stickX, stickY)
        }
    }
}

@_silgen_name("kl_ovrp_set_hand_pose")
private func klSetControllerPose(
    _ hand: Int32,
    _ px: Float, _ py: Float, _ pz: Float,
    _ qx: Float, _ qy: Float, _ qz: Float, _ qw: Float
)

@_silgen_name("kl_ovrp_clear_hand_pose")
private func klClearControllerPose(_ hand: Int32)

@_silgen_name("kl_ovrp_set_controller_input")
private func klSetControllerInput(
    _ hand: Int32,
    _ buttons: UInt32, _ touches: UInt32,
    _ indexTrigger: Float, _ handTrigger: Float,
    _ stickX: Float, _ stickY: Float
)
