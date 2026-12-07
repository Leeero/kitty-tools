// 长截图自动滚动：用辅助功能读指针下可滚动区域的纵向滚动位置（0..1）和它的可见框。把「滚了多远」从
// 像素反推变成直接读数——吸顶栏、斑马纹、亚像素这些让像素匹配有歧义的东西，滚动条位置不受影响。
// 读不到（没授权、元素不暴露滚动条、自绘滚动区）返回 nil，调用方照旧走像素匹配，不改变现有行为。
// 整个类型 nonisolated：AX 是进程外调用，只在调用方给的线程上调，只交回 Sendable 的值（mac-native §3）。
// 辅助功能坐标的原点在主屏左上、y 向下；进出都换算成 AppKit 全局坐标（原点主屏左下、点）。

import AppKit
import ApplicationServices

enum ScrollOffsetReader {
  /// 一次读回的结果
  struct Offset: Sendable, Equatable {
    /// 滚动条当前位置 0..1（0 = 顶 / 左，1 = 底 / 右）
    let fraction: Double
    /// 可滚动区域在屏幕上的可见框（AppKit 全局坐标、原点主屏左下、点）
    let frame: CGRect
  }

  /// 每次跨进程调用最多等这么久（秒）
  private static let timeout: Float = 0.1

  /// 指针下（AppKit 全局坐标、点）最里的可滚动区域：命中测试 → 一路往上找第一个纵向滚动条 / 带纵向滚动条的可滚动区域。
  /// pid 给定时只在该 App 内找（自动滚动时光标在选区里，多半还在被截的 App；不给就系统级查）。读不到 nil
  static func read(at point: CGPoint, pid: pid_t? = nil) -> Offset? {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, timeout)
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    var hit: AXUIElement?
    let found = AXUIElementCopyElementAtPosition(
      system, Float(point.x), Float(primaryHeight - point.y), &hit)
    guard found == .success, let hit else { return nil }
    var element: AXUIElement? = hit
    for _ in 0..<48 {
      guard let current = element else { return nil }
      if let pid {
        var actual: pid_t = 0
        if AXUIElementGetPid(current, &actual) == .success, actual != pid { return nil }
      }
      AXUIElementSetMessagingTimeout(current, timeout)
      if let offset = scrollOffset(of: current) { return offset }
      var parent: CFTypeRef?
      if AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) != .success
      {
        return nil
      }
      element = Self.element(parent)
    }
    return nil
  }

  /// 一个元素自己是不是可滚动区域 / 纵向滚动条，是的话读回位置和框
  private static func scrollOffset(of element: AXUIElement) -> Offset? {
    // 可滚动区域：读它挂的纵向滚动条（kAXVerticalScrollBarAttribute）
    var barRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXVerticalScrollBarAttribute as CFString, &barRef)
      == .success, let bar = Self.element(barRef)
    {
      return read(bar: bar)
    }
    // 自己就是纵向滚动条
    if isVerticalScrollBar(element) { return read(bar: element) }
    return nil
  }

  /// 元素是不是纵向滚动条（角色 AXScrollBar 且方向垂直）
  private static func isVerticalScrollBar(_ element: AXUIElement) -> Bool {
    var role: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
      role as? String == kAXScrollBarRole
    else { return false }
    var orientation: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(element, kAXOrientationAttribute as CFString, &orientation)
        == .success,
      orientation as? String == kAXVerticalOrientationValue
    else { return false }
    return true
  }

  /// 读一根滚动条的位置和它所属滚动区的可见框
  private static func read(bar: AXUIElement) -> Offset? {
    let names =
      [
        kAXValueAttribute, kAXMinValueAttribute, kAXMaxValueAttribute, kAXParentAttribute,
      ] as CFArray
    var values: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(bar, names, [], &values) == .success,
      let list = values as? [AnyObject], list.count == 4, let value = Self.number(list[0])
    else { return nil }
    let minValue = Self.number(list[1])
    let maxValue = Self.number(list[2])
    let fraction: Double
    if let minValue, let maxValue, maxValue > minValue {
      fraction = Swift.min(Swift.max((value - minValue) / (maxValue - minValue), 0), 1)
    } else {
      fraction = Swift.min(Swift.max(value, 0), 1)
    }
    var frame = Self.frame(of: bar)
    if frame.isNull, let parent = Self.element(list[3]) { frame = Self.frame(of: parent) }
    guard !frame.isNull else { return nil }
    return Offset(fraction: fraction, frame: frame)
  }

  /// CFTypeRef → AXUIElement（没认过类型不瞎转）
  private static func element(_ object: CFTypeRef?) -> AXUIElement? {
    guard let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
    return (object as! AXUIElement)
  }

  /// CFTypeRef → Double（CFNumber）
  private static func number(_ object: CFTypeRef) -> Double? {
    guard CFGetTypeID(object) == CFNumberGetTypeID() else { return nil }
    var value: Double = 0
    return CFNumberGetValue((object as! CFNumber), .doubleType, &value) ? value : nil
  }

  /// 元素的位置 + 大小 → AppKit 全局框（原点主屏左下）；读不到给 .null
  private static func frame(of element: AXUIElement) -> CGRect {
    var values: CFArray?
    let names = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
    guard AXUIElementCopyMultipleAttributeValues(element, names, [], &values) == .success,
      let list = values as? [AnyObject], list.count == 2
    else { return .null }
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard
      CFGetTypeID(list[0]) == AXValueGetTypeID(),
      AXValueGetValue((list[0] as! AXValue), .cgPoint, &origin),
      CFGetTypeID(list[1]) == AXValueGetTypeID(),
      AXValueGetValue((list[1] as! AXValue), .cgSize, &size)
    else { return .null }
    return CGRect(
      x: origin.x, y: primaryHeight - origin.y - size.height, width: size.width, height: size.height
    )
  }
}
