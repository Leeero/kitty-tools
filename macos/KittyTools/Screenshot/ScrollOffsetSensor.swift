// 长截图自动滚动的 AX 滚动位置传感器（纯状态，配单测）：读回滚动条的 0..1 位置，判断滚没滚、到没到头，
// 从成功匹配的像素位移学出「1 个滚动比例 = 多少像素」，给下一帧一个位移先验。读不到 AX 时不用它，纯像素匹配兜底。

struct ScrollOffsetSensor {
  /// 上一次读回的位置（0..1）
  private(set) var lastFraction: Double?
  /// 学出来的比例 → 像素换算（1.0 的滚动比例对应多少像素位移）
  private(set) var pixelsPerFraction: Double?
  /// 连续几次发了滚轮、位置却没动
  private(set) var stalls = 0

  /// 连续这么多次位置没动就认为到头了
  static let stallLimit = 3
  /// 变化小于这个当成没动（滚动条位置有量化噪声）
  static let epsilon = 0.0005

  /// 读回一个新位置：滚了（比例变了）返回变化量（正 = 往下滚），没动返回 nil 并累计 stalls
  mutating func update(fraction: Double) -> Double? {
    guard let last = lastFraction else {
      lastFraction = fraction
      return nil
    }
    lastFraction = fraction
    let delta = fraction - last
    guard abs(delta) >= Self.epsilon else {
      stalls += 1
      return nil
    }
    stalls = 0
    return delta
  }

  /// 从一次成功匹配学：匹配出的像素位移 dy 对应滚动比例变化 fractionDelta。新旧各半抗噪声
  mutating func learn(dy: Int, fractionDelta: Double) {
    guard abs(fractionDelta) >= Self.epsilon, dy != 0 else { return }
    let ppm = Double(abs(dy)) / abs(fractionDelta)
    pixelsPerFraction = pixelsPerFraction.map { ($0 + ppm) / 2 } ?? ppm
  }

  /// 给下一帧的位移先验（像素，正 = 往下滚）：比例变这么多，估计滚了这么多像素。还没学出来 nil
  func priorDy(fractionDelta: Double) -> Int? {
    guard let ppm = pixelsPerFraction else { return nil }
    return Int((fractionDelta * ppm).rounded())
  }

  /// 发了滚轮却一直没动：到头了
  var reachedEdge: Bool { stalls >= Self.stallLimit }
}
