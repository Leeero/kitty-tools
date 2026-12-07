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
    /// 整段内容的高度（点）：由滚动条滑块占轨道的比例推出（视口 ÷ 内容 = 滑块 ÷ 轨道）。读不到（滑块不暴露 / 轨道读不到）时 nil，
    /// 调用方拿它把比例差换算成精确像素偏移
    let contentHeight: Double?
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

  /// 读一根滚动条的位置、它所属滚动区的可见框，和整段内容高度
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
    let parent = Self.element(list[3])
    let viewport = parent.map(Self.frame(of:)) ?? .null
    let scrollbarFrame = Self.frame(of: bar)
    let thumb = Self.thumbHeight(of: bar)
    // 内容高度优先由「滑块占轨道比例」推：视口 / 内容 = 滑块高 / 轨道高；读不到滑块、或有些 App 的 max−min 是
    // 「内容高 − 视口高」（按点算，不是归一化）时，退回 max−min
    let contentHeight: Double?
    if let thumb, thumb > 0, viewport.height > 0, scrollbarFrame.height > 0 {
      contentHeight = Double(viewport.height) * Double(scrollbarFrame.height) / Double(thumb)
    } else if let minValue, let maxValue, maxValue > minValue, viewport.height > 0 {
      contentHeight = Double(viewport.height) + (maxValue - minValue)
    } else {
      contentHeight = nil
    }
    guard !viewport.isNull else { return nil }
    return Offset(fraction: fraction, frame: viewport, contentHeight: contentHeight)
  }

  /// 滚动条里那个滑块（角色 AXValueIndicator）的高度；读不到 nil
  private static func thumbHeight(of bar: AXUIElement) -> CGFloat? {
    var children: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &children) == .success,
      let kids = children as? [AXUIElement]
    else { return nil }
    for kid in kids {
      AXUIElementSetMessagingTimeout(kid, timeout)
      var role: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(kid, kAXRoleAttribute as CFString, &role) == .success,
        role as? String == kAXValueIndicatorRole
      else { continue }
      let frame = Self.frame(of: kid)
      if !frame.isNull { return frame.height }
    }
    return nil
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
