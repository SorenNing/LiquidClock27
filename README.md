# 液态时钟 (LiquidClock)

作者：Ning

面向 iOS 16–17 越狱环境（Rootless `arm64` / RootHide `arm64e`）的全新独立锁屏大时钟插件：

- **包名与偏好域**：`com.ning.liquidclock`（可独立安装与配置，零文件/符号冲突）
- **27.3 原生字体资产**：内置从 iOS 27.3 提取的 `ADTNumeric.ttc`（13 合 1 集合），开放 `.SFAdaptiveNumeric`（直角微倒角大数字）、`.SFAdaptiveSoftNumeric`（柔和圆角大数字）与 `.NewYorkNumeric`（衬线大数字）三套 `HGHT 100..500` 自适应字体
- **27.3 自适应参数联动**：对照 `CoverSheetKit.AdaptiveFontProvider` 联动 `pointSize`、`HGHT`、`wdth`、`wght` 与字距 `tracking`，无通知时大字自适应撑满屏幕宽度与高度，通知靠近时流体压缩避让
- **27.3 液态玻璃着色器增强**：`backboardd` Metal 管线融入 `QuartzCore` 亮度自适应提亮（Rec.709 Luma Boost）、可控边缘色散（Chromatic Aberration）、凸透镜剖面与非零填充三层 SDF 立体亮暗边/投影
- **锁屏自定页拖角把手**：对照 `PREditorRootViewController` + `SBHIconResizeHandle` 在锁屏自定主页面右下角挂载四段弧缩放把手，并通过 `notifyd` 64-bit 状态槽与 `SpringBoard` 双向同步保存，绕开沙盒扩展 `cfprefsd` 限制

## 检查与构建

```sh
python3 tools/check.py
python3 tools/build.py --arch both
```
