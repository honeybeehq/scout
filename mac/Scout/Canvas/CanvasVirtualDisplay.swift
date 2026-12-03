import AppKit
import ObjectiveC

@MainActor
final class CanvasVirtualDisplay {
    private var display: NSObject?
    private(set) var displayID: CGDirectDisplayID = 0

    init?(width: Int = 1920, height: Int = 1080) {
        guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let displayClass = NSClassFromString("CGVirtualDisplay") as? NSObject.Type,
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeClass = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type
        else { return nil }
        let descriptor = descriptorClass.init()
        descriptor.setValue(DispatchQueue.main, forKey: "queue")
        descriptor.setValue("Scout Canvas Check", forKey: "name")
        descriptor.setValue(width * 2, forKey: "maxPixelsWide")
        descriptor.setValue(height * 2, forKey: "maxPixelsHigh")
        descriptor.setValue(NSValue(size: NSSize(width: 600, height: 340)), forKey: "sizeInMillimeters")
        descriptor.setValue(0x5C07, forKey: "productID")
        descriptor.setValue(0xC0DE, forKey: "vendorID")
        descriptor.setValue(1, forKey: "serialNum")

        typealias InitWithDescriptor = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<NSObject>?
        typealias InitMode = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> Unmanaged<NSObject>?
        typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool

        let initDescriptor = NSSelectorFromString("initWithDescriptor:")
        let initMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
        let apply = NSSelectorFromString("applySettings:")
        guard let allocated = displayClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let initImp = class_getMethodImplementation(displayClass, initDescriptor),
              let display = unsafeBitCast(initImp, to: InitWithDescriptor.self)(allocated, initDescriptor, descriptor)?.takeRetainedValue(),
              let modeAllocated = modeClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let modeImp = class_getMethodImplementation(modeClass, initMode),
              let mode = unsafeBitCast(modeImp, to: InitMode.self)(modeAllocated, initMode, UInt32(width), UInt32(height), 60)?.takeRetainedValue(),
              let applyImp = class_getMethodImplementation(displayClass, apply)
        else { return nil }
        let settings = settingsClass.init()
        settings.setValue(1, forKey: "hiDPI")
        settings.setValue([mode], forKey: "modes")
        guard unsafeBitCast(applyImp, to: Apply.self)(display, apply, settings) else { return nil }
        self.display = display
        displayID = (display.value(forKey: "displayID") as? NSNumber)?.uint32Value ?? 0
    }

    func remove() {
        display = nil
    }
}
