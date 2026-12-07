// 长截图自动滚动的 AX 滚动位置传感器（纯状态）：滚没滚、到没到头、比例 → 像素的换算和位移先验。
// 只测纯状态，不碰真实 AX（会弹授权、读到用户真界面）。

import Testing

@testable import KittyTools

struct ScrollOffsetSensorTests {
  @Test func firstReadOnlySeedsBaseline() {
    var sensor = ScrollOffsetSensor()
    #expect(sensor.update(fraction: 0.0) == nil)
    #expect(sensor.lastFraction == 0.0)
    #expect(sensor.reachedEdge == false)
  }

  @Test func reportsMovementAndStall() {
    var sensor = ScrollOffsetSensor()
    _ = sensor.update(fraction: 0.0)
    #expect(sensor.update(fraction: 0.25) == 0.25)
    #expect(sensor.stalls == 0)
    #expect(sensor.update(fraction: 0.25) == nil)
    #expect(sensor.stalls == 1)
    _ = sensor.update(fraction: 0.25)
    _ = sensor.update(fraction: 0.25)
    #expect(sensor.reachedEdge == true)
  }

  @Test func learnsPixelsPerFractionAndGivesPrior() {
    var sensor = ScrollOffsetSensor()
    sensor.learn(dy: 40, fractionDelta: 0.2)
    #expect(sensor.pixelsPerFraction == 200)
    #expect(sensor.priorDy(fractionDelta: 0.1) == 20)
    // 新旧各半抗噪声
    sensor.learn(dy: 60, fractionDelta: 0.2)
    #expect(sensor.pixelsPerFraction == 250)
  }

  @Test func ignoresNoise() {
    var sensor = ScrollOffsetSensor()
    sensor.learn(dy: 0, fractionDelta: 0.2)
    #expect(sensor.pixelsPerFraction == nil)
    sensor.learn(dy: 40, fractionDelta: 0.0)
    #expect(sensor.pixelsPerFraction == nil)
  }
}
