import Combine
import Foundation
import GameController
import simd

/// Controller input is a separate channel from optical hand/finger tracking.
/// A controller without motion sensors still contributes buttons, triggers and sticks.
final class KLiOSControllerHub: ObservableObject {
    @Published private(set) var states = [KLiOSControllerState(), KLiOSControllerState()]
    @Published var simulationEnabled = false
    @Published var simulatedButtons = [UInt32](repeating: 0, count: 2)
    @Published var simulatedStick = [SIMD2<Float>](repeating: .zero, count: 2)

    private var controllers: [ObjectIdentifier: GCController] = [:]
    private var assignment: [ObjectIdentifier: [Int]] = [:]
    private var observers: [NSObjectProtocol] = []
    private var nextFallbackHand = 0

    // Values intentionally match KL_OVRP_RAW_* in runtime/xr/kl_ovrp.h.
    private enum Raw: UInt32 {
        case a = 0x00000001, b = 0x00000002, rightStick = 0x00000004
        case x = 0x00000100, y = 0x00000200, leftStick = 0x00000400
        case start = 0x00100000, back = 0x00200000
        case rightIndex = 0x04000000, rightGrip = 0x08000000
        case leftIndex = 0x10000000, leftGrip = 0x20000000
    }

    init() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main
        ) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            self?.attach(controller)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect, object: nil, queue: .main
        ) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            self?.detach(controller)
        })
        GCController.controllers().forEach(attach)
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func attach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        guard controllers[id] == nil else { return }
        controllers[id] = controller
        assignment[id] = assignHands(for: controller)
        controller.extendedGamepad?.valueChangedHandler = { [weak self, weak controller] _, _ in
            guard let self, let controller else { return }
            self.refresh(controller)
        }
        controller.microGamepad?.valueChangedHandler = { [weak self, weak controller] _, _ in
            guard let self, let controller else { return }
            self.refresh(controller)
        }
        if let motion = controller.motion {
            motion.valueChangedHandler = { [weak self, weak controller] _ in
                guard let self, let controller else { return }
                self.refresh(controller)
            }
        }
        refresh(controller)
    }

    private func detach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        let hands = assignment[id] ?? [0, 1]
        controllers.removeValue(forKey: id)
        assignment.removeValue(forKey: id)
        for hand in hands { states[hand] = KLiOSControllerState() }
        publish()
    }

    private func assignHands(for controller: GCController) -> [Int] {
        let name = controller.vendorName?.lowercased() ?? ""
        if name.contains("left") || name.contains("(l)") { return [0] }
        if name.contains("right") || name.contains("(r)") { return [1] }
        // A combined Joy-Con pair or a conventional full gamepad carries both
        // hand channels in one extended profile.
        return [0, 1]
    }

    private func refresh(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        let hands = assignment[id] ?? [0, 1]
        for hand in hands {
        var state = KLiOSControllerState()
        state.isConnected = true
        state.vendorName = controller.vendorName ?? "Game Controller"

        if let pad = controller.extendedGamepad {
            var bits: UInt32 = 0
            if hand == 1 {
                if pad.buttonA.isPressed { bits |= Raw.a.rawValue }
                if pad.buttonB.isPressed { bits |= Raw.b.rawValue }
                if pad.rightThumbstickButton?.isPressed == true { bits |= Raw.rightStick.rawValue }
            } else {
                if pad.buttonX.isPressed { bits |= Raw.x.rawValue }
                if pad.buttonY.isPressed { bits |= Raw.y.rawValue }
                if pad.leftThumbstickButton?.isPressed == true { bits |= Raw.leftStick.rawValue }
            }
            if pad.buttonMenu.isPressed { bits |= Raw.start.rawValue }
            if pad.buttonOptions?.isPressed == true { bits |= Raw.back.rawValue }
            let index = hand == 0 ? pad.leftTrigger : pad.rightTrigger
            let grip = hand == 0 ? pad.leftShoulder : pad.rightShoulder
            state.indexTrigger = index.value
            state.handTrigger = grip.value
            state.stick = hand == 0
                ? SIMD2<Float>(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
                : SIMD2<Float>(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value)
            if state.indexTrigger > 0.05 { bits |= (hand == 0 ? Raw.leftIndex : Raw.rightIndex).rawValue }
            if state.handTrigger > 0.05 { bits |= (hand == 0 ? Raw.leftGrip : Raw.rightGrip).rawValue }
            state.buttons = bits
        } else if let pad = controller.microGamepad {
            var bits: UInt32 = 0
            if pad.buttonA.isPressed { bits |= hand == 0 ? Raw.x.rawValue : Raw.a.rawValue }
            if pad.buttonX.isPressed { bits |= hand == 0 ? Raw.y.rawValue : Raw.b.rawValue }
            state.buttons = bits
            state.stick = SIMD2<Float>(pad.dpad.xAxis.value, pad.dpad.yAxis.value)
        }

        // GCMotion is optional. Never synthesize an IMU orientation from button
        // state or a zero-filled quaternion when a controller has no sensor.
        if let motion = controller.motion {
            if motion.sensorsRequireManualActivation { motion.sensorsActive = true }
            if motion.hasAttitude {
                let q = motion.attitude.quaternion
                state.orientation = simd_quatf(ix: Float(q.x), iy: Float(q.y),
                                                iz: Float(q.z), r: Float(q.w))
                state.hasIMU = true
                state.poseSource = "controller IMU orientation + optical position"
            } else {
                state.orientation = nil
                state.hasIMU = false
                state.poseSource = "motion profile has no attitude — optical fallback"
            }
            if motion.hasRotationRate {
                state.angularVelocity = SIMD3<Float>(Float(motion.rotationRate.x),
                                                     Float(motion.rotationRate.y),
                                                     Float(motion.rotationRate.z))
            }
            state.linearAcceleration = SIMD3<Float>(Float(motion.userAcceleration.x),
                                                    Float(motion.userAcceleration.y),
                                                    Float(motion.userAcceleration.z))
        } else {
            state.orientation = nil
            state.hasIMU = false
            state.poseSource = "no IMU — buttons/sticks only"
        }
        states[hand] = state
        }
        publish()
    }

    func setSimulationButton(hand: Int, bit: UInt32, pressed: Bool) {
        guard (0...1).contains(hand) else { return }
        if pressed { simulatedButtons[hand] |= bit }
        else { simulatedButtons[hand] &= ~bit }
        publish()
    }

    func setSimulationStick(hand: Int, value: SIMD2<Float>) {
        guard (0...1).contains(hand) else { return }
        simulatedStick[hand] = SIMD2<Float>(max(-1, min(1, value.x)),
                                             max(-1, min(1, value.y)))
        publish()
    }

    private func publish() {
        if simulationEnabled {
            for hand in 0..<2 {
                states[hand] = KLiOSControllerState(
                    isConnected: true,
                    vendorName: "Simulator controller",
                    buttons: simulatedButtons[hand],
                    stick: simulatedStick[hand],
                    orientation: nil,
                    hasIMU: false,
                    poseSource: "simulated — no IMU"
                )
            }
        }
        objectWillChange.send()
    }

    func setSimulation(_ enabled: Bool) {
        simulationEnabled = enabled
        if enabled {
            publish()
        } else {
            states = [KLiOSControllerState(), KLiOSControllerState()]
            controllers.values.forEach(refresh)
        }
    }
}
