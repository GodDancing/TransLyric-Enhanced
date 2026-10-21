import Foundation

private class NativeController: NSObject {
    private var currentAnimators: [NSObject]
    private var isAnimating = true
    init(_ animators: [NSObject]) { currentAnimators = animators }
}

private final class DerivedController: NativeController {}
private final class WrongFieldType: NSObject {
    private let currentAnimators = 42
}
private final class WrongLayout: NSObject {
    private var isAnimating = true
    private var currentAnimators: [NSObject]
    init(_ animators: [NSObject]) { currentAnimators = animators }
}

@main
private enum InspectorTests {
    static func main() {
        let animation = NSObject()
        let observed = TLNativeAnimationInspector.currentAnimators(for: DerivedController([animation]))
        precondition(observed?.count == 1 && observed?.first === animation)
        precondition(TLNativeAnimationInspector.currentAnimators(for: NativeController([]))?.isEmpty == true)
        precondition(TLNativeAnimationInspector.currentAnimators(for: NSObject()) == nil)
        precondition(TLNativeAnimationInspector.currentAnimators(for: WrongFieldType()) == nil)
        let second = NSObject()
        let controller = DerivedController([animation, second])
        func remove(_ target: NSObject, _ expected: [NSObject],
                    _ inactive: (NSObject) -> Bool = { _ in true }) -> Bool {
            TLNativeAnimationInspector.removeInactiveAnimators(
                for: target, expected: expected, isInactive: inactive)
        }
        // The full list matters, including entries beyond the four log samples.
        let nine = (0..<9).map { _ in NSObject() }
        let retained = NativeController(nine)
        precondition(!remove(retained, nine, { $0 !== nine[8] }))
        precondition(TLNativeAnimationInspector.currentAnimators(for: retained)?.count == 9)
        // An old/different snapshot cannot clear the current native field.
        precondition(!remove(controller, [second, animation]))
        precondition(!remove(controller, [animation]))
        precondition(!remove(WrongLayout([animation]), [animation]))
        precondition(!remove(WrongFieldType(), [animation]))
        precondition(!remove(controller, []))
        precondition(remove(controller, [animation, second]))
        precondition(TLNativeAnimationInspector.currentAnimators(for: controller)?.isEmpty == true)
        // Clearing the owner's field must not mutate an existing Swift snapshot.
        precondition(remove(retained, nine))
        precondition(nine.count == 9)
        print("PASS: native reflection, guarded typed-array cleanup, complete-list checks and snapshot isolation")
    }
}
