# 极速配送 · iOS 水印相机（V4 原生版）

一款为夜间送奶送货设计的极简 iOS 原生相机：打开即取景、后置主摄常亮手电筒、左下角可编辑时间/备注水印、一次快门自动保存到相册。V4 起**拍照不再是送达的必要条件**——支持单户手动确认、整栋批量确认、已送达三级恢复，全程防止拿错奶、送错地址、漏送与重复配送。

> **只会自签、想要 IPA 文件？** 先看 [如何拿到 IPA 并自签安装.md](./如何拿到IPA并自签安装.md)。用 GitHub 云端编译产出未签名 IPA，全程不用装 Xcode、不用 Mac。

- 技术栈：Swift 5 + SwiftUI + AVFoundation + PhotoKit + CoreGraphics + WKWebView
- 最低系统：iOS 16.0
- 依赖：**无第三方库**（XLSX 用系统 Compression 解析）
- Bundle ID：默认 `com.example.watermarkcamera`（可在 Xcode 中修改）

## 一、文件清单

```
WatermarkCamera/
├── WatermarkCamera.xcodeproj/        # Xcode 工程（含共享 Scheme）
└── WatermarkCamera/
    ├── AppEntry.swift                # @main 入口，直接进 CameraView
    ├── CameraView.swift              # 相机/路单双视图，接入 DeliveryStore，拍照送达解耦
    ├── CameraManager.swift           # AVCaptureSession / torch 常亮 / 对焦 / 拍照 / 生命周期
    ├── CameraPreview.swift           # 取景预览 + 点击对焦
    ├── WatermarkView.swift           # 时间/备注实时预览与编辑
    ├── WatermarkRenderer.swift       # 按原始分辨率合成水印
    ├── PhotoSaveManager.swift        # PhotoKit addOnly 写相册
    ├── SettingsStore.swift           # UserDefaults 持久化备注/时间/手电筒亮度
    ├── DeliveryModels.swift          # ★V4 数据模型 + 34 节点固定路线 + 地址解析
    ├── DeliveryStore.swift           # ★V4 唯一状态源：状态机/历史/批次隔离/持久化
    ├── RouteFileParser.swift         # ★V4 路单导入：CSV + XLSX（系统能力）
    ├── RouteView.swift               # WKWebView 加载 V4 HTML + 全桥接
    ├── RouteWeb/
    │   ├── index.html                # V4 路单页（深色视觉，模拟逻辑已替换为原生桥接）
    │   └── xlsx.full.min.js          # 内置 SheetJS（备用）
    └── Info.plist                    # 相机/相册权限、屏幕方向、启动配置
```

## 二、V4 核心用法

1. **导入路单**：路单页右上「⭳ 导入」→ 选 Excel / CSV。按表头自动识别地址、商品、数量、组团、楼栋、备注、停送；停送与零数量自动排除；括号提示（冰袋/门口有奶箱）单独提取进水印。
2. **选组团**：顶部当前组团一行，点击展开三号线（上/下）与待归类，三列网格按固定 34 节点顺序展示，带待送数量。洋房节点优先匹配，不混入高层组团。
3. **选楼栋**：三列网格自由切换，仅一栋时自动隐藏选择栏。
4. **送达**：每户右侧独立「送达 ✓」按钮手动确认（无需拍照）；或「本栋全部送达」二次确认批量完成。
5. **拍照**：点订单进入相机页，水印自动带入完整地址（含提示）与商品；只有照片**保存到相册成功**才标记为送达，失败保留照片与重试入口，不误标完成。
6. **补拍与撤销**：已完成客户仍可补拍（不重复计数）或撤销（照片保留）。
7. **历史恢复**：「已送达记录」按组团→楼栋→客户折叠，支持恢复单户 / 整栋 / 整组团，批量恢复二次确认，节点按原顺序回归。
8. **手电筒**：路单页与相机页右上常驻，真实 LED，手动关闭不被切页重置；三档亮度长按可选。
9. **滚动位置**：相机与路单视图常驻，返回路单保留滚动位置、筛选与表单状态。

## 三、数据与状态设计

- **唯一状态源**：`DeliveryStore` 持有 `RouteBatch / Order / DeliveryEvent / PhotoRecord / ActiveTask`，通过 JS 桥把结构化状态注入 HTML；HTML 的写操作全部回传原生，避免双份状态不一致。
- **状态机**：待送 → 拍照保存成功 / 单户手动确认 / 整栋批量确认。历史以事件记录，恢复不删除照片。
- **持久化**：状态写入 Documents 目录 `delivery-store.json`，闪退/重启/锁屏返回自动恢复；配送批次日期与拍摄真实时间分开，跨零点不自动清空。
- **快门快照**：按下瞬间冻结订单 ID、批次、时间、水印；异步保存回调只更新该快照订单，连拍/快速切户不串位。
- **重复导入**：按稳定订单 ID 合并，保留未变订单的完成记录；数量/地址变更时提示人工核对。

## 四、Xcode 打开与运行

1. Mac 安装 Xcode 14+，双击 `WatermarkCamera.xcodeproj`。
2. Target `WatermarkCamera` → Signing & Capabilities → 勾选 Automatically manage signing，Team 选自己的 Apple ID。
3. 如需改 Bundle ID，用唯一值（如 `com.yourname.watermarkcamera`）。
4. 选真实 iPhone（相机与手电筒模拟器不可用），点 ▶ Run，首次允许相机与相册添加权限。

## 五、验收测试清单

1. 打开 App 直接进入后置摄像头取景，手电筒常亮；右上角可关/开，切页不重置。
2. 导入真实 Excel：订单条数、商品数量、组团顺序、洋房归类与原表一致；停送/零数量排除；未知地址进待归类。
3. 选组团/楼栋/客户顺序任意，水印不串；组团可收起；单栋隐藏选择栏；无备注不显示空栏。
4. 单户手动送达无需拍照；整栋确认与取消正常；部分完成不隐藏整栋；最后一户完成后逐级隐藏。
5. 恢复单户/整栋/组团数量正确、节点归位；补拍不重复计数；恢复不删照片。
6. 拍照保存成功才标记送达；保存失败保留照片并可重试，不误标完成。
7. 连续拍照、快速切户、异步保存竞态下水印与订单一致；长地址不裁切；横竖屏正确。
8. 重启、重复导入、跨日、断网、相册权限变化后数据不丢失、不串批次。
9. 对照 V4 HTML 逐屏核验深色色值（#101416 / #1b2226 / #252e33 / #174936 / #52bb90 / #8fe1b8 / #ffcf76）、层级、间距、按钮位置与折叠行为。

## 六、已知限制

- **模拟器不支持相机/手电筒**，必须真机验证。
- **XLSX 解析**覆盖常规 `.xlsx`（sheet1 + 共享字符串）；复杂合并单元格或非常规布局建议先在电脑另存为 CSV 再导入。
- **高温/低电量**时系统可能限制手电筒，按钮状态更新但拍照不受影响。
- **静态校验不替代真机编译**：本机 Windows 无法编译 iOS，Xcode 相关错误以云端 Actions 日志为准。
- **照片原图查询**：addOnly 权限不保证能读取已存原图；当前不依赖读取，补拍生成新照片。

## 七、隐私

无网络请求，不上传照片，不收集个人信息。相机、相册添加权限仅在本地使用；配送状态与备注保存在本机。
