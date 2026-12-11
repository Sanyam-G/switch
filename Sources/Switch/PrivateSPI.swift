import ApplicationServices
import CoreGraphics

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

typealias CGSConnectionID = Int32
typealias CGSSpaceID = UInt64

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> CGSConnectionID

@_silgen_name("CGSGetActiveSpace")
func CGSGetActiveSpace(_ cid: CGSConnectionID) -> CGSSpaceID

@_silgen_name("CGSMoveWindowsToManagedSpace")
func CGSMoveWindowsToManagedSpace(_ cid: CGSConnectionID, _ windowIDs: CFArray, _ toSpace: CGSSpaceID)

@_silgen_name("CGSCopySpacesForWindows")
func CGSCopySpacesForWindows(_ cid: CGSConnectionID, _ mask: Int32, _ windowIDs: CFArray) -> Unmanaged<CFArray>?

@_silgen_name("CGSCopyManagedDisplaySpaces")
func CGSCopyManagedDisplaySpaces(_ cid: CGSConnectionID) -> Unmanaged<CFArray>?

@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ token: CFData) -> Unmanaged<AXUIElement>?

/// SkyLight's front-process calls, looked up at run time: a macOS that drops one leaves
/// cross-Space focus to its other steps instead of failing to launch.
enum SkyLight {
    typealias SetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    typealias PostEventRecordFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    /// GetProcessForPID, deprecated but still the only way to a PSN; through dlsym so it builds without a warning.
    typealias ProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    static let setFrontProcessWithOptions = symbol("_SLPSSetFrontProcessWithOptions", as: SetFrontProcessFn.self)
    static let postEventRecordTo = symbol("SLPSPostEventRecordTo", as: PostEventRecordFn.self)
    static let processForPID = symbol("GetProcessForPID", as: ProcessForPIDFn.self)

    /// kCPSUserGenerated: WindowServer treats the call as a click on the window and switches to its Space.
    static let userGenerated: UInt32 = 0x200

    static var available: Bool { setFrontProcessWithOptions != nil && postEventRecordTo != nil && processForPID != nil }

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }  // RTLD_DEFAULT
    }
}
