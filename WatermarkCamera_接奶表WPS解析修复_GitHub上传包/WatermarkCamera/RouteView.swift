import SwiftUI
import WebKit
import UniformTypeIdentifiers

/// 路单界面：加载 App 内置的 V4 本地 HTML（离线可用）。
/// JS 桥接总览：
///  - deliveryBridge：送达/批量/恢复/撤销/拍照/导入等业务动作 → 原生 DeliveryStore
///  - noteBridge：复制水印文案 → 填入相机备注
///  - clipboardBridge：复制文案 → 写入系统剪贴板
///  - torchBridge：手电筒开关 → 原生相机 torch
///  - appBridge：返回相机 / 页面 ready（原生收到 ready 后注入配送状态）
///  - importBridge：导入 Excel/CSV 路单
struct RouteView: UIViewRepresentable {
    let onNoteCopied: (String) -> Void
    let onBackToCamera: () -> Void
    let onToggleTorch: () -> Void
    let torchOn: Bool
    let torchSupported: Bool

    /// DeliveryStore 提供的结构化状态 JSON（页面 ready / 状态变化时注入）
    let deliveryStateJSON: String
    /// 业务动作回调（送达/恢复/拍照/导入），由 CameraView 连接到 DeliveryStore
    let onDeliveryAction: (String, [String: Any]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onNoteCopied: onNoteCopied,
                    onBackToCamera: onBackToCamera,
                    onToggleTorch: onToggleTorch,
                    torchOn: torchOn,
                    torchSupported: torchSupported,
                    deliveryStateJSON: deliveryStateJSON,
                    onDeliveryAction: onDeliveryAction)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        for name in ["noteBridge", "appBridge", "clipboardBridge", "torchBridge", "deliveryBridge", "importBridge"] {
            contentController.add(context.coordinator, name: name)
        }
        config.userContentController = contentController
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.backgroundColor = UIColor.systemBackground

        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "RouteWeb") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let c = context.coordinator
        c.onNoteCopied = onNoteCopied
        c.onBackToCamera = onBackToCamera
        c.onToggleTorch = onToggleTorch
        c.onDeliveryAction = onDeliveryAction

        // torch 状态真正变化时才同步
        let torchChanged = (c.torchOn != torchOn) || (c.torchSupported != torchSupported)
        c.torchOn = torchOn
        c.torchSupported = torchSupported
        if torchChanged { c.syncTorchState(to: webView) }

        // 配送状态变化时注入（用 JSON 字符串比对，避免重复注入影响滚动位置）
        if c.deliveryStateJSON != deliveryStateJSON {
            c.deliveryStateJSON = deliveryStateJSON
            c.injectDeliveryState(to: webView)
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, UIDocumentPickerDelegate {
        var onNoteCopied: (String) -> Void
        var onBackToCamera: () -> Void
        var onToggleTorch: () -> Void
        var onDeliveryAction: (String, [String: Any]) -> Void
        var torchOn: Bool
        var torchSupported: Bool
        var deliveryStateJSON: String
        var pickerCompletion: (([URL]) -> Void)?

        init(onNoteCopied: @escaping (String) -> Void,
             onBackToCamera: @escaping () -> Void,
             onToggleTorch: @escaping () -> Void,
             torchOn: Bool,
             torchSupported: Bool,
             deliveryStateJSON: String,
             onDeliveryAction: @escaping (String, [String: Any]) -> Void) {
            self.onNoteCopied = onNoteCopied
            self.onBackToCamera = onBackToCamera
            self.onToggleTorch = onToggleTorch
            self.torchOn = torchOn
            self.torchSupported = torchSupported
            self.deliveryStateJSON = deliveryStateJSON
            self.onDeliveryAction = onDeliveryAction
        }

        // MARK: - 注入函数

        func syncTorchState(to webView: WKWebView) {
            let js = "if (typeof window.setTorchState === 'function') { window.setTorchState(\(torchOn), \(torchSupported)); }"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func injectDeliveryState(to webView: WKWebView) {
            guard !deliveryStateJSON.isEmpty else { return }
            // 用 JSON 字符串作为参数传入，避免拼接注入风险
            let escaped = escapeForJS(deliveryStateJSON)
            let js = "if (typeof window.setDeliveryState === 'function') { window.setDeliveryState(JSON.parse('\(escaped)')); }"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        /// 将 JSON 字符串转义为可安全放入 JS 单引号的形式
        private func escapeForJS(_ s: String) -> String {
            var out = ""
            for ch in s {
                switch ch {
                case "\\": out += "\\\\"
                case "'": out += "\\'"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\u{2028}": out += "\\u2028"
                case "\u{2029}": out += "\\u2029"
                default: out.append(ch)
                }
            }
            return out
        }

        // MARK: - 页面加载完成

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            var top = webView.safeAreaInsets.top
            if top <= 0 {
                if #available(iOS 15.0, *) {
                    top = UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .flatMap { $0.windows }
                        .first { $0.isKeyWindow }?.safeAreaInsets.top ?? 0
                }
            }
            if top > 0 {
                let js = "document.documentElement.style.setProperty('--ios-safe-top', '\(top)px');"
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
            syncTorchState(to: webView)
            injectDeliveryState(to: webView)
        }

        // MARK: - JS 消息

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            let body = message.body as? [String: Any] ?? [:]
            switch message.name {
            case "noteBridge":
                if let text = body["text"] as? String, !text.isEmpty {
                    DispatchQueue.main.async { self.onNoteCopied(text) }
                }
            case "appBridge":
                if let action = body["action"] as? String {
                    if action == "backToCamera" {
                        DispatchQueue.main.async { self.onBackToCamera() }
                    } else if action == "ready" {
                        // 页面就绪：重新注入一次状态与手电筒
                        if let webView = message.webView {
                            syncTorchState(to: webView)
                            injectDeliveryState(to: webView)
                        }
                    }
                }
            case "clipboardBridge":
                if let text = body["text"] as? String, !text.isEmpty {
                    DispatchQueue.main.async { UIPasteboard.general.string = text }
                }
            case "torchBridge":
                if let action = body["action"] as? String, action == "toggle" {
                    DispatchQueue.main.async { self.onToggleTorch() }
                }
            case "deliveryBridge":
                if let action = body["action"] as? String {
                    // HTML 样例订单 id 是数字，导入订单 id 是字符串；统一规范为 String，
                    // 否则 CameraView 里 `as? String` 拿到 NSNumber 会失败，导致点路单无反应。
                    var normalized = body
                    if let raw = body["id"] {
                        if let s = raw as? String {
                            normalized["id"] = s
                        } else if let n = raw as? NSNumber {
                            normalized["id"] = n.stringValue
                        }
                    }
                    DispatchQueue.main.async { self.onDeliveryAction(action, normalized) }
                }
            case "importBridge":
                // 接奶和路单各自使用独立的文件选择器与原生处理入口。
                if let action = body["action"] as? String {
                    if action == "importReceipt" {
                        DispatchQueue.main.async {
                            guard #available(iOS 14.0, *), let webView = message.webView else { return }
                            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.spreadsheet, .commaSeparatedText, .plainText], asCopy: true)
                            picker.delegate = self
                            self.pickerCompletion = { urls in
                                guard let url = urls.first else { return }
                                self.onDeliveryAction("importReceiptFile", ["url": url])
                            }
                            if let vc = webView.findViewController() { vc.present(picker, animated: true) }
                        }
                    } else {
                        DispatchQueue.main.async { self.onDeliveryAction(action, body) }
                    }
                }
            default:
                break
            }
        }

        // MARK: - 确认框（整栋送达 / 批量恢复的二次确认）

        func webView(_ webView: WKWebView,
                     runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            guard let vc = webView.findViewController() else { completionHandler(false); return }
            let alert = UIAlertController(title: "请确认", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确认", style: .default) { _ in completionHandler(true) })
            vc.present(alert, animated: true)
        }

        // MARK: - 文件导入

        @available(iOS 14.0, *)
        func webView(_ webView: WKWebView,
                     runUIDocumentPicker picker: UIDocumentPickerViewController,
                     with completion: @escaping ([URL]) -> Void) {
            picker.delegate = self
            pickerCompletion = completion
            if let vc = webView.findViewController() {
                vc.present(picker, animated: true)
            }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            pickerCompletion?(urls)
            pickerCompletion = nil
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            pickerCompletion?([])
            pickerCompletion = nil
        }
    }
}

// MARK: - UIView 辅助：找到所在的 ViewController

extension UIView {
    func findViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let r = responder {
            if let found = r as? UIViewController { return found }
            responder = r.next
        }
        return nil
    }
}
