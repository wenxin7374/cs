import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 主界面：相机 + V4 配送路单两个视图，常驻 ZStack，仅切换显隐。
/// DeliveryStore 是配送状态唯一数据源，路单与相机共享。
struct CameraView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var settings = SettingsStore()
    @StateObject private var delivery = DeliveryStore()

    @State private var now = Date()
    @State private var toast: String?
    @State private var failedImage: UIImage?
    @State private var pendingOrderID: String?
    @State private var showRoute = true   // 启动即路单页，点路单才进相机
    @State private var activeOrderID: String?      // 当前相机页对应订单（真实拍照用）
    @State private var isImporting = false

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var displayTime: String {
        WatermarkRenderer.format(settings.timeMode == .current ? now : settings.customDate)
    }

    /// 序列化配送状态注入 HTML
    private var deliveryStateJSON: String {
        guard let data = try? JSONSerialization.data(withJSONObject: delivery.webState(), options: []),
              let json = String(data: data, encoding: .utf8) else { return "" }
        return json
    }

    var body: some View {
        ZStack {
            cameraScreen
                .opacity(showRoute ? 0 : 1)
                .allowsHitTesting(!showRoute)

            RouteView(
                onNoteCopied: { text in
                    settings.note = text
                    activeOrderID = nil
                    showRoute = false
                    showToast("已带入相机备注")
                },
                onBackToCamera: { showRoute = false },
                onToggleTorch: { camera.toggleTorch() },
                torchOn: camera.isTorchOn,
                torchSupported: camera.torchSupported,
                deliveryStateJSON: deliveryStateJSON,
                onDeliveryAction: { action, body in handleDelivery(action: action, body: body) }
            )
            .ignoresSafeArea()
            .opacity(showRoute ? 1 : 0)
            .allowsHitTesting(showRoute)

            if let toast { toastView(text: toast) }
        }
        .onReceive(timer) { now = $0 }
        .sheet(isPresented: $isImporting) {
            RouteFileImporter { urls in
                guard let url = urls.first else { return }
                importRouteFile(url)
            }
        }
    }

    // MARK: - 相机界面

    private var cameraScreen: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.access == .authorized {
                CameraPreview(session: camera.session) { point in
                    camera.focus(at: point)
                }
                .ignoresSafeArea()
            }

            if camera.access == .denied {
                permissionView
            } else if camera.access == .authorized {
                controls
            } else {
                ProgressView().tint(.white)
            }
        }
        .onAppear {
            camera.updateTorchLevel(settings.torchLevel)
            camera.start()
        }
        .onChange(of: settings.torchLevel) { newValue in
            camera.updateTorchLevel(newValue)
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack {
                routeButton
                Spacer()
                torchButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)

            Spacer(minLength: 0)

            HStack(alignment: .bottom) {
                WatermarkOverlay(settings: settings, timeText: displayTime)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)
            }
            .padding(.horizontal, 18)

            HStack {
                Spacer()
                shutterButton
                Spacer()
            }
            .padding(.top, 14)
            .padding(.bottom, 34)
        }
    }

    private var routeButton: some View {
        Button { showRoute = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "list.number")
                Text("路单")
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(Capsule().fill(Color.black.opacity(0.4)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var torchButton: some View {
        if camera.torchSupported {
            Button { camera.toggleTorch() } label: {
                Image(systemName: camera.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(camera.isTorchOn ? .yellow : .white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.black.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .contextMenu {
                ForEach(SettingsStore.torchPresets) { preset in
                    Button {
                        settings.torchLevel = preset.level
                    } label: {
                        Label(preset.name,
                              systemImage: settings.torchLevel == preset.level ? "checkmark" : "sun.max")
                    }
                }
            }
        }
    }

    private var shutterButton: some View {
        Button { takePhoto() } label: {
            ZStack {
                Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 3).frame(width: 92, height: 92)
                Circle().fill(Color.white).frame(width: 78, height: 78)
            }
            .shadow(radius: 4)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 拍照与送达解耦
    // 只有照片保存到相册成功才标记送达；失败保留照片与重试入口，不误标送达。

    private func takePhoto() {
        let orderID = activeOrderID
        let order = orderID.flatMap { delivery.order(id: $0) }
        let noteText = order?.watermarkNote ?? settings.note
        let snapshot = WatermarkSnapshot(
            timeText: displayTime,
            note: noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        // 快门瞬间冻结订单 ID / 批次 / 时间 / 水印
        _ = orderID.flatMap { delivery.freezeTask(orderID: $0, timeText: displayTime) }

        camera.capture(snapshot: snapshot) { result in
            switch result {
            case .success(let image):
                PhotoSaveManager.shared.save(image) { saveResult in
                    switch saveResult {
                    case .success:
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        failedImage = nil
                        if let oid = orderID {
                            delivery.completeByPhoto(orderID: oid, assetIdentifier: nil)
                            showToast("已保存到相册 · 送达完成")
                        } else {
                            showToast("已保存到相册")
                        }
                    case .failure(let error):
                        UINotificationFeedbackGenerator().notificationOccurred(.error)
                        failedImage = image
                        pendingOrderID = orderID
                        showToast("保存失败：\(error.localizedDescription)")
                    }
                }
            case .failure(let error):
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                showToast("拍照失败：\(error.localizedDescription)")
            }
        }
    }

    private func retrySave(_ image: UIImage) {
        PhotoSaveManager.shared.save(image) { result in
            switch result {
            case .success:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                failedImage = nil
                if let oid = pendingOrderID {
                    delivery.completeByPhoto(orderID: oid, assetIdentifier: nil)
                    pendingOrderID = nil
                }
                showToast("已保存到相册")
            case .failure(let error):
                showToast("仍然失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 路单业务动作（deliveryBridge）

    private func handleDelivery(action: String, body: [String: Any]) {
        switch action {
        case "complete":
            guard let id = body["id"] as? String else { return }
            if (body["method"] as? String ?? "manual") == "manual" {
                delivery.completeManually(orderID: id)
                showToast("已手动确认送达（无照片）")
            }

        case "completeBuilding":
            guard let group = body["group"] as? String,
                  let building = body["building"] as? String else { return }
            let n = delivery.completeBuilding(group: group, building: building)
            showToast("本栋 \(n) 条已确认送达")

        case "restore":
            guard let id = body["id"] as? String else { return }
            delivery.undo(orderID: id)
            showToast("已恢复为待送（照片保留）")

        case "restoreScope":
            guard let group = body["group"] as? String else { return }
            let building = body["building"] as? String
            delivery.restore(group: group, building: building?.isEmpty == true ? nil : building)
            showToast("已批量恢复为待送")

        case "undo":
            guard let id = body["id"] as? String else { return }
            delivery.undo(orderID: id)
            showToast("已撤销完成状态（照片保留）")

        case "shoot", "setActiveOrder":
            guard let id = body["id"] as? String else { return }
            activeOrderID = id
            showRoute = false
            settings.note = delivery.order(id: id)?.watermarkNote ?? ""
            showToast("已带入该户水印，按快门拍照")

        case "import":
            isImporting = true

        case "importOrders":
            // HTML 端用内联 SheetJS 解析后回传订单（含第6行表头等复杂格式）
            let orders = body["orders"] as? [[String: Any]] ?? []
            let parsed = orders.compactMap { Self.order(fromJS: $0) }
            guard !parsed.isEmpty else {
                showToast("未解析出订单，请检查表格格式")
                return
            }
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd"
            delivery.importOrders(parsed, batchID: fmt.string(from: Date()))
            showToast("已导入 \(parsed.count) 条路单")
            // delivery 是 @Published，状态变化会自动重算 deliveryStateJSON 并注入路单页

        default:
            break
        }
    }

    /// 把 HTML SheetJS 解析出的订单字典转为 Order
    private static func order(fromJS d: [String: Any]) -> Order? {
        let address = (d["address"] as? String) ?? (d["a"] as? String) ?? ""
        let product = (d["product"] as? String) ?? (d["p"] as? String) ?? ""
        guard !address.isEmpty || !product.isEmpty else { return nil }
        let id = d["id"] as? String ?? "imp-\(abs((address + product).hash))"
        let rawItems = d["items"] as? [[String: Any]] ?? []
        let items = rawItems.compactMap { it -> LineItem? in
            let name = it["name"] as? String ?? ""
            let qty = (it["qty"] as? Int) ?? (it["q"] as? Int) ?? 1
            return name.isEmpty ? nil : LineItem(name: name, qty: qty)
        }
        let inferred = AddressParser.inferGroupAndBuilding(address, knownGroups: FixedRoute.all)
        return Order(
            id: id,
            group: (d["group"] as? String) ?? (d["g"] as? String) ?? inferred.group,
            building: (d["building"] as? String) ?? (d["b"] as? String) ?? inferred.building,
            address: address,
            shortAddress: (d["shortAddress"] as? String) ?? (d["t"] as? String) ?? AddressParser.splitHints(address).clean,
            product: product,
            note: (d["note"] as? String) ?? (d["n"] as? String) ?? "",
            items: items.isEmpty && !product.isEmpty ? [LineItem(name: product, qty: 1)] : items,
            hint: (d["hint"] as? String) ?? (d["h"] as? String) ?? ""
        )
    }

    // MARK: - 路单导入

    private func importRouteFile(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            showToast("无法读取该文件")
            return
        }

        let parser = RouteFileParser()
        let orders: [Order]
        if url.pathExtension.lowercased() == "csv" {
            orders = parser.parseCSV(data)
        } else {
            orders = parser.parseXLSX(data)
        }

        guard !orders.isEmpty else {
            showToast("未解析出订单，请检查表格格式")
            return
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        delivery.importOrders(orders, batchID: fmt.string(from: Date()))
        showToast("已导入 \(orders.count) 条路单")
    }

    // MARK: - 反馈与权限

    private func showToast(_ text: String) {
        toast = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == text { toast = nil }
        }
    }

    private func toastView(text: String) -> some View {
        VStack(spacing: 8) {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color.black.opacity(0.75)))

            if failedImage != nil {
                Button("重试保存") { retrySave(failedImage!) }
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.yellow)
            }
        }
        .padding(.bottom, 130)
        .transition(.opacity)
        .animation(.easeOut(duration: 0.15), value: text)
    }

    private var permissionView: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill").font(.system(size: 44)).foregroundColor(.white)
            Text("需要相机权限").font(.headline).foregroundColor(.white)
            Text("请在 设置 → 隐私与安全性 → 相机 中为本应用开启权限。")
                .font(.subheadline).foregroundColor(.white.opacity(0.8)).multilineTextAlignment(.center)
            Button("打开系统设置") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(30)
    }
}

// MARK: - 文件选择器

struct RouteFileImporter: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        var types: [UTType] = [.commaSeparatedText, .plainText]
        if let xlsx = UTType("org.openxmlformats.spreadsheetml.sheet") { types.append(xlsx) }
        if let xls = UTType("com.microsoft.excel.xls") { types.append(xls) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}
