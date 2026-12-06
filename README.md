# LiquidClock27 2.0.0（全新独立架构液态时钟）

作者：Ning  
包名：`com.ning.liquidclock`  
依赖：独立低功耗公共玻璃引擎 `com.ning.liquidglass.engine`（`SorenNing/LiquidGlassEngine`）

## 2.0.0 彻底重构要点（零沿用原 Clock 代码）

1. **双插件彻底解耦**：
   - 本插件**不注入 `backboardd`、不自带 Metal 着色器、不重复 hook 合成器**；
   - 玻璃折射、色散、通透提亮、GPU 亮暗边全部通过动态加载 `libLiquidGlassEngine.dylib` 交由第 1 套独立引擎 `LiquidGlassEngine` 执行。
2. **极低功耗与零卡顿设计**：
   - **紧致数字包围盒**：玻璃视图只包住实际数字外框 + 16pt 安全边（面积较全屏缩小 **80% 以上**），配合引擎 `0.5x` 紧凑 SDF 纹理（典型仅 **15–45 KB**），彻底告别 3.6MB 全屏 3x 蒙版与 108-tap 全屏采样；
   - **零前端 CPU 三层大图光栅**：亮边与厚度暗边由 `LiquidGlassEngine` 在 GPU 同一 Pass 完成；
   - **零 120Hz `CADisplayLink` 空转**：通知避让改为事件驱动 + 节流响应，静止时 CPU 占用 **0%**；
   - **精准进程白名单**：`LiquidClock27.plist` 仅注入 `SpringBoard` 与锁屏自定相关进程，对第三方 App 零侵入。
3. **原生 iOS 27.3 字体与交互**：
   - 内置提取自 iOS 27.3 固件的 `ADTNumeric.ttc`（支持 `.SFAdaptiveNumeric` / `.SFAdaptiveSoftNumeric` / `.NewYorkNumeric`，`HGHT 100..500`）；
   - 自定页右下角轻量化原生材质拖角把手，支持自由拖动调节高度/尺寸/宽度，通过 Darwin 64-bit 状态槽跨沙盒同步保存；
   - 引擎未安装或未重启用户空间时自动 fail-closed 降级为柔和磨砂数字，绝不白屏或崩溃。
