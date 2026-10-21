import Foundation
import ObjectiveC.runtime
#if canImport(UIKit)
import UIKit
private typealias TLStoredAnimator = UIViewPropertyAnimator
#else
// Host tests exercise the same typed Swift-array assignment with mock objects.
private typealias TLStoredAnimator = NSObject
#endif

/// Reflect the native Swift array without interpreting its storage as NSArray.
@objc(TLNativeAnimationInspector)
final class TLNativeAnimationInspector: NSObject {
    private static func field(_ name: String, in controller: NSObject) -> Any? {
        var mirror: Mirror? = Mirror(reflecting: controller)
        while let current = mirror {
            for child in current.children where child.label == name {
                return child.value
            }
            mirror = current.superclassMirror
        }
        return nil
    }

    @objc(currentAnimatorsForController:)
    static func currentAnimators(for controller: NSObject) -> [NSObject]? {
        guard Thread.isMainThread else { return nil }
        // Unknown is distinct from a positively observed empty array.
        return field("currentAnimators", in: controller) as? [NSObject]
    }

    #if canImport(UIKit)
    @objc(removeInactiveAnimatorsForController:expectedAnimators:)
    static func removeInactiveAnimators(for controller: NSObject,
                                        expectedAnimators: [NSObject]) -> Bool {
        return removeInactiveAnimators(for: controller, expected: expectedAnimators) {
            guard let animator = $0 as? UIViewPropertyAnimator else { return false }
            return animator.state == .inactive && !animator.isRunning
        }
    }
    #endif

    // Called only after the seek watchdog has observed a stable, live renderer.
    // UIKit inactive is the only eligible state: paused active and stopped
    // animators may still require their native completion and must stay intact.
    static func removeInactiveAnimators(for controller: NSObject,
                                        expected: [NSObject],
                                        isInactive: (NSObject) -> Bool) -> Bool {
        guard Thread.isMainThread, !expected.isEmpty,
              let value = field("currentAnimators", in: controller),
              Swift.type(of: value) == [TLStoredAnimator].self,
              let reflected = value as? [TLStoredAnimator],
              reflected.count == expected.count,
              zip(reflected, expected).allSatisfy({ $0 === $1 }),
              reflected.allSatisfy({ isInactive($0) }),
              field("isAnimating", in: controller) as? Bool == true,
              let cls = object_getClass(controller),
              let arrayIvar = class_getInstanceVariable(cls, "currentAnimators"),
              let gateIvar = class_getInstanceVariable(cls, "isAnimating") else {
            return false
        }
        let offset = ivar_getOffset(arrayIvar)
        let gateOffset = ivar_getOffset(gateIvar)
        // Fail closed if the runtime layout differs from the verified pair of
        // native fields. Offsets are resolved by name, never hardcoded.
        guard offset > 0,
              offset % MemoryLayout<[TLStoredAnimator]>.alignment == 0,
              gateOffset == offset + MemoryLayout<[TLStoredAnimator]>.size,
              gateOffset + MemoryLayout<Bool>.size <= class_getInstanceSize(cls) else {
            return false
        }
        let slot = Unmanaged.passUnretained(controller).toOpaque()
            .advanced(by: offset).assumingMemoryBound(to: [TLStoredAnimator].self)
        guard slot.pointee.count == expected.count,
              zip(slot.pointee, expected).allSatisfy({ $0 === $1 }),
              slot.pointee.allSatisfy({ isInactive($0) }) else { return false }
        // Assign the actual Swift field type, so Swift performs ARC/COW
        // correctly. No storage-pointer decoding, object_setIvar or KVC.
        slot.pointee = []
        return currentAnimators(for: controller)?.isEmpty == true
    }
}
