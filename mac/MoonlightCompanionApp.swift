import AppKit
import CoreGraphics
import CoreFoundation
import Darwin
import Foundation
import Security

// Replacing an unchanged LaunchAgent makes macOS re-evaluate its background
// registration. Compare property-list values, independent of XML key order.
@discardableResult
private func writeLoginAgentIfChanged(_ plist: [String: Any], to url: URL) throws -> Bool {
    if let existingData = try? Data(contentsOf: url),
       let existing = try? PropertyListSerialization.propertyList(from: existingData, options: [], format: nil),
       let dictionary = existing as? [String: Any],
       NSDictionary(dictionary: dictionary).isEqual(to: plist) {
        return false
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: url, options: .atomic)
    return true
}

private var activeUILanguage = "en"

// A flipped document keeps the first setting at the top as wrapping changes
// the form's height. Width is supplied by the scroll view's clip view.
private final class CompanionFormStackView: NSStackView {
    override var isFlipped: Bool { true }
}

// Keep every action reachable without squeezing button titles. Groups wrap
// only when the translated titles no longer fit the available row width.
private final class CompanionActionRows: NSView {
    private let buttons: [NSButton]
    private let spacing: CGFloat = 8
    override var isFlipped: Bool { true }

    init(_ buttons: [NSButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for button in buttons {
            button.font = NSFont.systemFont(ofSize: 12)
            button.translatesAutoresizingMaskIntoConstraints = true
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func frames(for width: CGFloat) -> [NSRect] {
        var result: [NSRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for button in buttons {
            let size = button.intrinsicContentSize
            let buttonSize = NSSize(width: ceil(size.width), height: max(26, ceil(size.height)))
            if x > 0 && x + buttonSize.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            result.append(NSRect(origin: NSPoint(x: x, y: y), size: buttonSize))
            x += buttonSize.width + spacing
            rowHeight = max(rowHeight, buttonSize.height)
        }
        return result
    }

    override var intrinsicContentSize: NSSize {
        let height = frames(for: bounds.width > 0 ? bounds.width : 600).map(\.maxY).max() ?? 0
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize(); needsLayout = true }
    }

    override func layout() {
        super.layout()
        for (button, frame) in zip(buttons, frames(for: bounds.width)) { button.frame = frame }
    }
}

private func systemUILanguage() -> String {
    let language = Locale.preferredLanguages.first?.lowercased() ?? "en"
    if language.hasPrefix("zh") {
        if language.contains("hant") { return "zh-Hant" }
        if language.contains("hans") { return "zh-Hans" }
        return language.contains("tw") || language.contains("hk") || language.contains("mo")
            ? "zh-Hant" : "zh-Hans"
    }
    if language.hasPrefix("ja") { return "ja" }
    if language.hasPrefix("ko") { return "ko" }
    return "en"
}

private func resolvedUILanguage(_ preference: String) -> String {
    switch preference.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "zh-Hans", "zh-Hant", "ja", "ko", "en": return preference
    default: return systemUILanguage()
    }
}

private func traditionalChinese(_ value: String) -> String {
    let mutable = NSMutableString(string: value)
    CFStringTransform(mutable, nil, "Simplified-Traditional" as CFString, false)
    return mutable as String
}

private func uiText(_ value: String) -> String {
    let translations = [
        "Moonlight connection failed. See Live Logs for details.": "Moonlight 连接失败，请打开实时日志控制台查看详情。",
        "Ready": "就绪", "Starting": "正在启动", "Running": "运行中", "Failed": "失败", "Stopped": "已停止",
        "Language": "语言", "System language": "跟随系统", "Simplified Chinese": "简体中文",
        "Traditional Chinese": "繁體中文", "Japanese": "日本語", "Korean": "한국어", "English": "English",
        "Live Logs": "实时日志控制台",
        "Open Log Directory": "打开日志目录",
        "Search logs": "搜索日志",
        "All": "全部",
        "Errors": "错误",
        "Transfers": "文件传输",
        "Clipboard": "剪贴板",
        "Services": "服务",
        "Run": "执行", "Enter command, e.g. status or start HOST": "输入命令，例如 status 或 start HOST",
        "Moonlight Running": "Moonlight 串流运行中", "Moonlight Closed": "Moonlight 已关闭",
        "Moonlight Streaming": "Moonlight 正在串流",
        "Moonlight Not Streaming": "Moonlight 未串流",
        "Moonlight is not streaming.": "Moonlight 当前未串流。",
        "Moonlight is open but not streaming.": "Moonlight 已打开，但当前未串流。",
        "Moonlight Other Host": "Moonlight 连接了其他主机", "Moonlight Host Unknown": "Moonlight 主机未知",
        "Moonlight is running.": "Moonlight 串流正在运行。",
        "Moonlight is closed; background services stopped.": "Moonlight 已关闭，后台服务已停止。",
        "Moonlight is running; starting background services.": "Moonlight 串流正在运行，正在启动后台服务。",
        "Connection": "连接", "Windows SSH": "Windows SSH 主机", "Moonlight Host": "串流主机",
        "Internet": "外网", "Manage Hosts": "管理主机", "Internet Hosts": "外网主机", "Host Management": "主机管理",
        "Wake on LAN": "网络唤醒", "MAC Address": "MAC 地址", "Broadcast Address": "广播地址",
        "Wake Host": "唤醒主机", "Set MAC address in Manage Hosts to enable.": "在“管理主机”中设置 MAC 地址后即可唤醒离线主机。",
        "Wake Port": "唤醒 UDP 端口", "Wake Sent": "已发送唤醒包",
        "Host Name": "显示名称", "Stream Address": "串流地址", "SSH Address": "SSH 地址",
        "SSH User": "SSH 用户名", "SSH Port": "SSH 端口", "SSH Authentication": "SSH 认证方式",
        "SSH Configuration / Agent": "SSH 配置 / ssh-agent", "SSH Identity File": "SSH 私钥文件",
        "SSH Password": "SSH 密码", "Choose SSH Identity": "选择私钥文件", "Clear Saved Password": "清除已保存密码",
        "Managed by system SSH": "由系统 SSH 配置提供",
        "Not used by this authentication method": "当前认证方式不使用此项",
        "Choose a private key": "请选择 SSH 私钥文件",
        "Enter password, then save": "输入密码后点击保存",
        "Companion available": "Companion 可用",
        "SSH config/agent authentication does not use a private key file.": "SSH 配置 / ssh-agent 不使用此项",
        "Select a private key file for SSH key authentication.": "请选择 SSH 私钥文件",
        "SSH configuration / agent authentication does not use a password field.": "SSH 配置 / ssh-agent 不使用此项",
        "SSH configuration / agent authentication is unavailable for this host.": "当前主机没有匹配的系统 SSH 配置",
        "System SSH configuration provides this field.": "由系统 SSH 配置提供",
        "Checking system SSH configuration...": "正在检查系统 SSH 配置……",
        "A matching system SSH configuration was found.": "已找到匹配的系统 SSH 配置。",
        "SSH key authentication does not use a password field.": "SSH 密钥认证不使用此项",
        "Enter the SSH password, then save it to Keychain.": "请输入 SSH 密码并保存到钥匙串",
        "SSH password authentication does not use a private key file.": "SSH 密码认证不使用此项",
        "Password is stored in the macOS Keychain.": "密码保存在 macOS 钥匙串中。",
        "No SSH password saved.": "尚未保存 SSH 密码。", "SSH password saved in Keychain.": "SSH 密码已保存到钥匙串。",
        "Select an SSH private key": "选择 SSH 私钥文件", "Private key file does not exist.": "私钥文件不存在。",
        "Password authentication requires a saved password.": "密码认证需要先保存密码。",
        "Moonlight Ports": "Moonlight / Sunshine 端口", "Caps Lock Port": "Caps Lock 服务端口",
        "Clipboard Mac to Windows Port": "剪贴板 Mac 到 Windows 端口",
        "Clipboard Windows to Mac Port": "剪贴板 Windows 到 Mac 端口",
        "Moonlight protocol ports are fixed and shown for forwarding reference only.": "Moonlight / Sunshine 协议端口固定，此处仅作为端口转发参考。",
        "Internet host": "外网主机", "Add": "添加", "Edit": "编辑", "Delete": "删除",
        "New Host": "新建主机", "Save Host": "保存主机", "Close": "关闭",
        "Connect to last host": "连接上次主机", "Last": "上次", "LAN": "局域网", "Companion unavailable": "Companion 服务不可用", "Start Moonlight on": "启动 Moonlight：",
        "Moonlight ports must also be forwarded on the router to Sunshine. The Moonlight client uses its own protocol ports; Companion stores this list as a per-host forwarding reference.": "Moonlight 端口也必须在路由器上转发到 Sunshine。Moonlight 客户端会使用自己的协议端口，Companion 将此列表作为每台主机的转发参考保存。",
        "Refresh Hosts": "刷新主机",
        "Discovering Moonlight hosts...": "正在探测 Moonlight 主机……",
        "Moonlight is starting; waiting for target host.": "Moonlight 正在启动，等待目标主机……",
        "Current target": "当前目标",
        "Waiting for Moonlight target": "等待 Moonlight 目标主机",
        "Host selected": "已选择主机",
        "No Moonlight hosts found": "没有找到可用的 Moonlight 主机",
        "Moonlight apps unavailable": "Moonlight 应用列表不可用",
        "Offline": "离线",
        "Host status pending": "正在探测主机状态",
        "Host status unknown; refresh hosts first.": "主机状态未知，请先刷新主机列表。",
        "Host is online; Wake-on-LAN is disabled.": "主机在线，已禁止网络唤醒。",
        "Wake-on-LAN is only available for offline hosts.": "网络唤醒只对离线主机可用。",
        "Select a host to enable Wake-on-LAN.": "请选择主机后才能使用网络唤醒。",
        "Host is offline; Wake-on-LAN is available.": "主机离线，可以使用网络唤醒。",
        "Configure a host MAC address before sending Wake-on-LAN.": "请先为主机设置 MAC 地址，才能发送网络唤醒。",
        "No offline hosts available for Wake-on-LAN": "没有可唤醒的离线主机",
        "Available for Companion services": "可启动 Companion 服务",
        "Unavailable for Companion services": "不可启动 Companion 服务",
        "Service check pending": "正在检查服务条件",
        "Application list probe succeeded": "应用列表探测成功",
        "Application list probe failed": "应用列表探测失败",
        "Host list refreshed": "主机列表已刷新",
        "Host list refresh failed": "主机列表刷新失败",
        "Stream App": "串流桌面", "Moonlight App": "Moonlight 应用路径", "Stream": "串流设置",
        "Resolution": "分辨率", "FPS": "帧率", "Bitrate (Mbps)": "码率（Mbps）", "Display Mode": "窗口模式",
        "Launch Display": "显示器", "Video Codec": "视频编码", "HDR": "HDR", "Play audio on host": "在目标主机本地播放声音", "System Keys": "系统按键",
        "windowed": "窗口", "fullscreen": "全屏", "borderless": "无边框", "always": "始终捕获",
        "never": "从不捕获", "Default Display": "默认显示器",
        "Controls": "控制与快捷键", "Absolute mouse": "使用绝对鼠标定位",
        "Automatically use game mouse mode in fullscreen": "全屏时自动使用游戏模式鼠标并隐藏客户端指针",
        "Quit existing Moonlight before launch": "启动前关闭已有的 Moonlight 串流",
        "Show Companion window on launch": "启动时显示 Companion 窗口",
        "Start Companion at login": "登录时自动启动 Companion",
        "Start Companion hidden": "自启动时隐藏窗口",
        "Show Dock icon": "显示程序坞图标",
        "Show menu bar icon": "显示状态栏图标",
        "Bring Companion window forward on launch": "启动时将 Companion 窗口置前",
        "Bring Moonlight forward after launch": "启动后将 Moonlight 窗口置前",
        "Caps Lock toggles Windows Han/Eng": "用 Caps Lock 切换 Windows 中英文",
        "Map Command shortcuts to Windows Control shortcuts": "将 Command 快捷键映射为 Windows Control 快捷键",
        "Use TCP clipboard channels": "使用 TCP 剪贴板通道", "Helper Timeout": "剪贴板操作超时（秒）",
        "TCP I/O Timeout": "TCP 读写超时（毫秒）", "Transfer": "文件传输",
        "Mac Receive Dir": "Mac 接收目录", "Windows Receive Dir": "Windows 接收目录",
        "Use Moonlight window as file drop target": "可将文件拖到 Moonlight 窗口发送",
        "Send oversized drops directly to Windows receive folder": "大文件直接传入 Windows 接收目录",
        "Paste after Moonlight window or strip drops": "拖入 Moonlight 窗口后自动粘贴",
        "Bring Moonlight forward before auto-paste": "自动粘贴前将 Moonlight 窗口置前",
        "Paste after Companion fallback drops": "拖入 Companion 后自动粘贴",
        "Notify on file transfers": "文件传输完成时通知", "Reveal received Mac files in Finder": "在 Finder 中显示收到的文件",
        "Reveal sent Windows files in Explorer": "在资源管理器中显示发送到 Windows 的文件",
        "Companion Drop": "拖放到此处", "Drop files or folders": "拖放文件或文件夹",
        "Sends to Windows clipboard and receive folder": "发送到 Windows 剪贴板和接收目录",
        "Drop Actions": "传输操作", "Mac Folders": "Mac 文件", "Windows Folders": "Windows 文件",
        "Show Moonlight Drop Overlay": "显示串流拖放覆盖层", "Hide Moonlight Drop Overlay": "隐藏串流拖放覆盖层",
        "Show Moonlight Drop Strip": "显示串流拖放栏", "Hide Moonlight Drop Strip": "隐藏串流拖放栏",
        "Test File Transfer": "测试文件传输", "Open Mac Folder": "打开 Mac 接收目录",
        "Reveal Last Mac Receive": "在 Finder 中显示最近收到的文件", "Copy Last Mac Receive": "复制最近收到的文件",
        "Open Windows Folder": "打开 Windows 接收目录", "Reveal Last Windows Receive": "在 Windows 中显示最近收到的文件",
        "Copy Last Windows Receive": "复制最近收到的文件", "Cancel": "取消", "Start Moonlight": "启动 Moonlight",
        "Stop Moonlight": "停止 Moonlight", "Save": "保存设置", "Stop Services": "停止后台服务",
        "Status": "服务状态", "Logs": "日志", "Permissions": "辅助功能权限", "Quit": "退出",
        "Show Companion": "显示 Companion", "Check Services": "检查辅助服务",
        "Moonlight Drop Overlay": "串流拖放覆盖层", "Moonlight Drop Strip": "串流拖放栏",
        "Drop to Windows": "拖放到 Windows", "Release files anywhere on the Moonlight screen": "将文件释放到串流画面即可发送",
        "Moonlight Companion failed": "Moonlight Companion 遇到问题", "OK": "好",
        "Checking Services": "正在检查服务", "Services Checked": "服务检查完成", "Status Failed": "状态检查失败",
        "Testing Transfer": "正在测试传输", "Sending Files": "正在发送文件", "Preparing Drop": "正在准备文件",
        "Opening Windows Folder": "正在打开 Windows 接收目录", "Revealing Windows Files": "正在显示 Windows 文件",
        "Copying Windows Files": "正在复制 Windows 文件", "Mac Folder Opened": "已打开 Mac 目录",
        "Mac Files Revealed": "已在 Finder 中显示文件", "Mac Files Copied": "已复制 Mac 文件",
        "Windows Files Received": "已收到 Windows 文件", "Files Received": "已收到文件",
        "Windows Files Missing": "Windows 文件不存在", "Mac Files Missing": "Mac 文件不存在",
        "Copy Failed": "复制失败", "No Windows Receive": "没有已接收的 Windows 文件",
        "Cancelling": "正在取消", "Stop Failed": "停止失败",
        "Moonlight Stopped": "Moonlight 已停止", "Moonlight Companion Services": "Moonlight Companion 服务状态",
        "Service Status Failed": "服务状态检查失败", "No service status output.": "没有可用的服务状态信息。",
        "Saved": "已保存", "Transfer OK": "传输成功", "Transfer Failed": "传输失败",
        "Cancelled": "已取消", "Open Failed": "打开失败", "Reveal Failed": "显示失败",
        "Windows Receive Missing": "Windows 接收文件不存在", "Windows Files Copied": "Windows 文件已复制",
        "Files Sent": "文件已发送", "Send Failed": "发送失败", "Drop Ready": "拖放已准备好",
        "Drop Failed": "拖放失败", "Mac Clipboard File Missing": "Mac 剪贴板文件缺失",
        "Windows Clipboard File Missing": "Windows 剪贴板文件缺失", "No service status output": "没有可用的服务状态信息。",
        "Windows Folder Opened": "已打开 Windows 接收目录", "Windows Files Revealed": "已显示 Windows 文件",
        "The latest received file was no longer found; opened the receive folder.": "找不到最近收到的文件，已打开接收目录。",
        "No latest received Mac file state was found yet.": "暂时没有最近收到的 Mac 文件记录。",
        "No received Mac files are available to copy.": "没有可复制的 Mac 接收文件。",
        "The latest received Mac files are no longer available.": "最近收到的 Mac 文件已不可用。",
        "The latest received files are no longer in the Mac receive folder.": "最近收到的文件已不在 Mac 接收目录中。",
        "Mac file clipboard issue cleared.": "Mac 文件剪贴板问题已解决。",
        "Windows file clipboard issue cleared.": "Windows 文件剪贴板问题已解决。",
        "Moonlight Companion services stopped.": "Moonlight Companion 后台服务已停止。",
        "Moonlight was asked to quit.": "已请求退出 Moonlight。",
        "Reading Moonlight Companion service status.": "正在读取 Moonlight Companion 服务状态。",
        "No confirmed latest Windows receive state is available yet.": "暂时没有已确认的最新 Windows 接收记录。",
        "Asking Windows to open the receive folder.": "正在请求 Windows 打开接收目录。",
        "Windows receive folder open was cancelled.": "已取消打开 Windows 接收目录。",
        "Windows receive reveal was cancelled.": "已取消显示 Windows 接收文件。",
        "No confirmed Windows receive paths are available for clipboard restore.": "没有可用于恢复剪贴板的已确认 Windows 接收路径。",
        "Windows receive clipboard restore was cancelled.": "已取消恢复 Windows 接收文件到剪贴板。",
        "File transfer test was cancelled.": "已取消文件传输测试。",
        "Checking Mac -> Windows and Windows -> Mac file transfer.": "正在检查 Mac 到 Windows 及 Windows 到 Mac 的文件传输。",
        "Release files here": "将文件释放到此处",
        "The source app did not provide any promised files.": "来源应用没有提供可接收的文件。",
        "Could not request keyboard helper permission": "无法请求键盘辅助程序权限",
        "Auxiliary services were not started.": "未启动辅助服务。",
        "Moonlight target host is not available yet.": "暂时无法读取 Moonlight 的目标主机。",
        "Could not save receive state": "无法保存接收状态",
        "Could not put the latest received files on the Mac clipboard.": "无法将最近收到的文件放入 Mac 剪贴板。",
        "Could not prepare the latest received files for clipboard restore.": "无法准备最近收到的文件以恢复剪贴板。"
    ]
    if activeUILanguage.hasPrefix("zh"), let translation = translations[value] {
        return activeUILanguage == "zh-Hant" ? traditionalChinese(translation) : translation
    }

    if activeUILanguage == "ja" || activeUILanguage == "ko" {
        let localized: [String: String] = activeUILanguage == "ja" ? [
            "Moonlight connection failed. See Live Logs for details.": "Moonlight に接続できません。リアルタイムログを確認してください。",
            "Ready": "準備完了", "Starting": "起動中", "Running": "実行中", "Failed": "失敗", "Stopped": "停止",
            "Connection": "接続", "Windows SSH": "Windows SSH ホスト", "Moonlight Host": "ストリーミングホスト",
            "Internet Hosts": "インターネットホスト", "Host Management": "ホスト管理", "Host Name": "ホスト名", "Stream Address": "ストリームアドレス",
            "SSH Address": "SSH アドレス", "SSH User": "SSH ユーザー名", "SSH Port": "SSH ポート",
            "SSH Authentication": "SSH 認証方式", "SSH Configuration / Agent": "SSH 設定 / ssh-agent",
            "SSH Identity File": "SSH 秘密鍵ファイル", "SSH Password": "SSH パスワード",
            "Managed by system SSH": "システム SSH 設定を使用", "Not used by this authentication method": "この認証方式では使用しません",
            "Choose a private key": "SSH 秘密鍵を選択", "Enter password, then save": "パスワードを入力して保存", "Companion available": "Companion 利用可",
            "SSH config/agent authentication does not use a private key file.": "SSH 設定 / ssh-agent では使用しません", "Select a private key file for SSH key authentication.": "SSH 秘密鍵を選択", "SSH key authentication does not use a password field.": "SSH 鍵認証では使用しません", "Enter the SSH password, then save it to Keychain.": "SSH パスワードを入力して保存", "SSH password authentication does not use a private key file.": "SSH パスワード認証では使用しません",
            "SSH configuration / agent authentication does not use a password field.": "SSH 設定 / ssh-agent では使用しません",
            "SSH configuration / agent authentication is unavailable for this host.": "一致するシステム SSH 設定がありません", "System SSH configuration provides this field.": "システム SSH 設定から提供", "Checking system SSH configuration...": "システム SSH 設定を確認中…", "A matching system SSH configuration was found.": "一致するシステム SSH 設定が見つかりました",
            "Choose SSH Identity": "秘密鍵を選択", "Clear Saved Password": "保存したパスワードを削除",
            "No SSH password saved.": "SSH パスワードは保存されていません。",
            "SSH password saved in Keychain.": "SSH パスワードをキーチェーンに保存しました。",
            "Moonlight Ports": "Moonlight / Sunshine ポート", "Caps Lock Port": "Caps Lock サービスポート",
            "Clipboard Mac to Windows Port": "クリップボード: Mac → Windows",
            "Clipboard Windows to Mac Port": "クリップボード: Windows → Mac",
            "MAC Address": "MAC アドレス", "Broadcast Address": "ブロードキャストアドレス", "Wake Port": "Wake-on-LAN ポート",
            "Internet host": "インターネットホスト", "Add": "追加", "Edit": "編集", "Delete": "削除",
            "Save Host": "ホストを保存", "Close": "閉じる", "Connect to last host": "前回のホストに接続", "Last": "前回", "LAN": "ローカルネットワーク", "Companion unavailable": "Companion 利用不可",
            "Refresh Hosts": "ホストを更新", "Stream": "ストリーム設定", "Resolution": "解像度",
            "FPS": "フレームレート", "Bitrate (Mbps)": "ビットレート（Mbps）", "Display Mode": "表示モード",
            "Launch Display": "ディスプレイ", "Video Codec": "ビデオコーデック", "HDR": "HDR", "Play audio on host": "接続先の PC でも音声を再生",
            "Controls": "操作設定", "Automatically use game mouse mode in fullscreen": "全画面時にゲーム用マウスモードへ自動切替",
            "Transfer": "ファイル転送", "Start Moonlight": "Moonlight を起動",
            "Stop Moonlight": "Moonlight を終了", "Save": "保存", "Stop Services": "サービスを停止",
            "Status": "状態", "Logs": "ログ", "Permissions": "アクセシビリティ権限", "Quit": "終了",
            "Show Companion": "Companion を表示", "Check Services": "サービスを確認",
            "Start Companion at login": "ログイン時に Companion を起動", "Start Companion hidden": "起動時にウィンドウを隠す",
            "Show Dock icon": "Dock アイコンを表示", "Show menu bar icon": "メニューバーアイコンを表示",
            "Manage Hosts": "ホスト管理", "Internet": "インターネット",
            "Moonlight Not Streaming": "Moonlight は配信停止中", "Moonlight Streaming": "Moonlight 配信中",
            "Moonlight is not streaming.": "現在ストリーミングしていません。", "Moonlight is open but not streaming.": "Moonlight は起動中ですが、配信していません。",
            "Current target": "接続先", "Waiting for Moonlight target": "接続先を待機中",
            "Stream App": "配信アプリ", "Moonlight App": "Moonlight アプリ", "System Keys": "システムキー",
            "windowed": "ウィンドウ", "fullscreen": "全画面", "borderless": "ボーダーレス", "always": "常に取得", "never": "取得しない", "Default Display": "既定のディスプレイ",
            "Absolute mouse": "絶対マウス座標を使用", "Quit existing Moonlight before launch": "接続前に既存の Moonlight 配信を終了",
            "Show Companion window on launch": "起動時に Companion ウィンドウを表示",
            "Bring Companion window forward on launch": "起動時に Companion を最前面に表示", "Bring Moonlight forward after launch": "接続後に Moonlight を最前面に表示",
            "Caps Lock toggles Windows Han/Eng": "Caps Lock で Windows の入力言語を切替",
            "Map Command shortcuts to Windows Control shortcuts": "Command ショートカットを Windows の Control に割り当て",
            "Use TCP clipboard channels": "TCP でクリップボードを同期", "Helper Timeout": "ヘルパーのタイムアウト（秒）", "TCP I/O Timeout": "TCP 入出力タイムアウト（ミリ秒）",
            "Mac Receive Dir": "Mac の受信フォルダ", "Windows Receive Dir": "Windows の受信フォルダ",
            "Use Moonlight window as file drop target": "Moonlight にファイルをドロップして送信",
            "Send oversized drops directly to Windows receive folder": "大容量ファイルを Windows の受信フォルダに直接送信",
            "Paste after Moonlight window or strip drops": "Moonlight へのドロップ後に自動貼り付け", "Bring Moonlight forward before auto-paste": "自動貼り付け前に Moonlight を最前面に表示",
            "Paste after Companion fallback drops": "Companion へのドロップ後に自動貼り付け", "Notify on file transfers": "ファイル転送完了時に通知",
            "Reveal received Mac files in Finder": "受信ファイルを Finder で表示", "Reveal sent Windows files in Explorer": "送信ファイルをエクスプローラーで表示",
            "Companion Drop": "ファイルをドロップ", "Drop files or folders": "ファイルやフォルダをドロップ", "Sends to Windows clipboard and receive folder": "Windows のクリップボードと受信フォルダに送信",
            "Drop Actions": "転送操作", "Mac Folders": "Mac のファイル", "Windows Folders": "Windows のファイル",
            "Show Moonlight Drop Overlay": "ドロップ領域を表示", "Hide Moonlight Drop Overlay": "ドロップ領域を隠す", "Show Moonlight Drop Strip": "ドロップバーを表示", "Hide Moonlight Drop Strip": "ドロップバーを隠す",
            "Test File Transfer": "転送をテスト", "Open Mac Folder": "Mac 受信フォルダを開く", "Reveal Last Mac Receive": "前回の受信を Finder で表示", "Copy Last Mac Receive": "前回の Mac 受信をコピー",
            "Open Windows Folder": "Windows 受信フォルダを開く", "Reveal Last Windows Receive": "前回の Windows 受信を表示", "Copy Last Windows Receive": "前回の Windows 受信をコピー",
            "Cancel": "キャンセル", "Saved": "保存済み", "Wake on LAN": "Wake-on-LAN",
            "Available for Companion services": "Companion サービス利用可", "Unavailable for Companion services": "Companion サービス利用不可", "Service check pending": "サービスを確認中", "Moonlight apps unavailable": "配信アプリ一覧を取得できません",
            "Moonlight protocol ports are fixed and shown for forwarding reference only.": "Moonlight のポートは固定です。ルーターの転送設定用に表示しています。",
            "Moonlight ports must also be forwarded on the router to Sunshine. The Moonlight client uses its own protocol ports; Companion stores this list as a per-host forwarding reference.": "インターネット接続では、ルーターから Sunshine へのポート転送も必要です。Moonlight のポートは固定されており、この一覧はホストごとの転送設定の参考として保存されます。",
            "Search logs": "ログを検索", "All": "すべて", "Errors": "エラー", "Transfers": "ファイル転送", "Clipboard": "クリップボード", "Services": "サービス", "Run": "実行", "Enter command, e.g. status or start HOST": "コマンドを入力（例: status / start HOST）",
            "Language": "言語", "System language": "システム設定に従う", "Simplified Chinese": "简体中文",
            "Traditional Chinese": "繁體中文", "Japanese": "日本語", "Korean": "한국어", "English": "English",
            "Live Logs": "リアルタイムログ", "Open Log Directory": "ログフォルダを開く"
            , "Offline": "オフライン", "Host status pending": "ホスト状態を確認中", "Wake Host": "ホストを起動", "Set MAC address in Manage Hosts to enable.": "「ホスト管理」で MAC アドレスを設定すると、オフライン時に起動できます。", "Select a host to enable Wake-on-LAN.": "ホストを選択すると Wake-on-LAN を使用できます。", "Host is offline; Wake-on-LAN is available.": "ホストはオフラインです。Wake-on-LAN を使用できます。", "Configure a host MAC address before sending Wake-on-LAN.": "Wake-on-LAN を送信する前にホストの MAC アドレスを設定してください。", "Host is online; Wake-on-LAN is disabled.": "ホストはオンラインのため、Wake-on-LAN は無効です。", "Host status unknown; refresh hosts first.": "ホスト状態が不明です。先にホストを更新してください。", "No offline hosts available for Wake-on-LAN": "Wake-on-LAN 対応のオフラインホストなし"
        ] : [
            "Moonlight connection failed. See Live Logs for details.": "Moonlight 연결에 실패했습니다. 실시간 로그를 확인하세요.",
            "Ready": "준비됨", "Starting": "시작 중", "Running": "실행 중", "Failed": "실패", "Stopped": "중지됨",
            "Connection": "연결", "Windows SSH": "Windows SSH 호스트", "Moonlight Host": "스트리밍 호스트",
            "Internet Hosts": "인터넷 호스트", "Host Management": "호스트 관리", "Host Name": "호스트 이름", "Stream Address": "스트림 주소",
            "SSH Address": "SSH 주소", "SSH User": "SSH 사용자", "SSH Port": "SSH 포트",
            "SSH Authentication": "SSH 인증 방식", "SSH Configuration / Agent": "SSH 설정 / ssh-agent",
            "SSH Identity File": "SSH 개인 키 파일", "SSH Password": "SSH 비밀번호",
            "Managed by system SSH": "시스템 SSH 설정 사용", "Not used by this authentication method": "이 인증 방식에서는 사용하지 않음",
            "Choose a private key": "SSH 개인 키 선택", "Enter password, then save": "비밀번호 입력 후 저장", "Companion available": "Companion 사용 가능",
            "SSH config/agent authentication does not use a private key file.": "SSH 설정 / ssh-agent에서는 사용하지 않습니다", "Select a private key file for SSH key authentication.": "SSH 개인 키 선택", "SSH key authentication does not use a password field.": "SSH 키 인증에서는 사용하지 않습니다", "Enter the SSH password, then save it to Keychain.": "SSH 비밀번호 입력 후 저장", "SSH password authentication does not use a private key file.": "SSH 비밀번호 인증에서는 사용하지 않습니다",
            "SSH configuration / agent authentication does not use a password field.": "SSH 설정 / ssh-agent에서는 사용하지 않습니다",
            "SSH configuration / agent authentication is unavailable for this host.": "일치하는 시스템 SSH 설정이 없습니다", "System SSH configuration provides this field.": "시스템 SSH 설정에서 제공", "Checking system SSH configuration...": "시스템 SSH 설정 확인 중…", "A matching system SSH configuration was found.": "일치하는 시스템 SSH 설정을 찾았습니다",
            "Choose SSH Identity": "개인 키 선택", "Clear Saved Password": "저장된 비밀번호 지우기",
            "No SSH password saved.": "저장된 SSH 비밀번호가 없습니다.",
            "SSH password saved in Keychain.": "SSH 비밀번호를 키체인에 저장했습니다.",
            "Moonlight Ports": "Moonlight / Sunshine 포트", "Caps Lock Port": "Caps Lock 서비스 포트",
            "Clipboard Mac to Windows Port": "클립보드: Mac → Windows",
            "Clipboard Windows to Mac Port": "클립보드: Windows → Mac",
            "MAC Address": "MAC 주소", "Broadcast Address": "브로드캐스트 주소", "Wake Port": "Wake-on-LAN 포트",
            "Internet host": "인터넷 호스트", "Add": "추가", "Edit": "편집", "Delete": "삭제",
            "Save Host": "호스트 저장", "Close": "닫기", "Connect to last host": "마지막 호스트 연결", "Last": "최근", "LAN": "로컬 네트워크", "Companion unavailable": "Companion 서비스 사용 불가",
            "Refresh Hosts": "호스트 새로 고침", "Stream": "스트리밍 설정", "Resolution": "해상도",
            "FPS": "프레임 속도", "Bitrate (Mbps)": "비트레이트 (Mbps)", "Display Mode": "화면 모드",
            "Launch Display": "디스플레이", "Video Codec": "비디오 코덱", "HDR": "HDR", "Play audio on host": "호스트에서도 오디오 재생",
            "Controls": "조작 설정", "Automatically use game mouse mode in fullscreen": "전체 화면에서 게임 마우스 모드 자동 사용",
            "Transfer": "파일 전송", "Start Moonlight": "Moonlight 시작",
            "Stop Moonlight": "Moonlight 종료", "Save": "저장", "Stop Services": "서비스 중지",
            "Status": "상태", "Logs": "로그", "Permissions": "손쉬운 사용 권한", "Quit": "종료",
            "Show Companion": "Companion 표시", "Check Services": "서비스 확인",
            "Start Companion at login": "로그인 시 Companion 시작", "Start Companion hidden": "시작할 때 창 숨기기",
            "Show Dock icon": "Dock 아이콘 표시", "Show menu bar icon": "메뉴 막대 아이콘 표시",
            "Manage Hosts": "호스트 관리", "Internet": "인터넷",
            "Moonlight Not Streaming": "Moonlight 스트리밍 중 아님", "Moonlight Streaming": "Moonlight 스트리밍 중",
            "Moonlight is not streaming.": "현재 스트리밍하지 않습니다.", "Moonlight is open but not streaming.": "Moonlight가 실행 중이지만 스트리밍하지 않습니다.",
            "Current target": "현재 대상", "Waiting for Moonlight target": "대상 호스트 대기 중",
            "Stream App": "스트리밍 앱", "Moonlight App": "Moonlight 앱", "System Keys": "시스템 키",
            "windowed": "창 모드", "fullscreen": "전체 화면", "borderless": "테두리 없음", "always": "항상 캡처", "never": "캡처 안 함", "Default Display": "기본 디스플레이",
            "Absolute mouse": "절대 마우스 좌표 사용", "Quit existing Moonlight before launch": "연결 전에 기존 Moonlight 스트리밍 종료",
            "Show Companion window on launch": "시작할 때 Companion 창 표시",
            "Bring Companion window forward on launch": "시작할 때 Companion 창을 앞으로 가져오기", "Bring Moonlight forward after launch": "연결 후 Moonlight 창을 앞으로 가져오기",
            "Caps Lock toggles Windows Han/Eng": "Caps Lock으로 Windows 한/영 전환",
            "Map Command shortcuts to Windows Control shortcuts": "Command 단축키를 Windows Control 단축키로 매핑",
            "Use TCP clipboard channels": "TCP 클립보드 동기화 사용", "Helper Timeout": "도우미 제한 시간 (초)", "TCP I/O Timeout": "TCP 입출력 제한 시간 (밀리초)",
            "Mac Receive Dir": "Mac 수신 폴더", "Windows Receive Dir": "Windows 수신 폴더",
            "Use Moonlight window as file drop target": "Moonlight 창에 파일을 끌어다 놓아 전송",
            "Send oversized drops directly to Windows receive folder": "큰 파일을 Windows 수신 폴더로 직접 전송",
            "Paste after Moonlight window or strip drops": "Moonlight에 파일을 놓은 후 자동 붙여넣기", "Bring Moonlight forward before auto-paste": "자동 붙여넣기 전에 Moonlight 창을 앞으로 가져오기",
            "Paste after Companion fallback drops": "Companion에 파일을 놓은 후 자동 붙여넣기", "Notify on file transfers": "파일 전송 완료 시 알림",
            "Reveal received Mac files in Finder": "수신한 파일을 Finder에 표시", "Reveal sent Windows files in Explorer": "전송한 파일을 Windows 탐색기에 표시",
            "Companion Drop": "파일 놓기", "Drop files or folders": "파일이나 폴더를 끌어다 놓으세요", "Sends to Windows clipboard and receive folder": "Windows 클립보드와 수신 폴더로 전송",
            "Drop Actions": "전송 작업", "Mac Folders": "Mac 파일", "Windows Folders": "Windows 파일",
            "Show Moonlight Drop Overlay": "파일 놓기 영역 표시", "Hide Moonlight Drop Overlay": "파일 놓기 영역 숨기기", "Show Moonlight Drop Strip": "파일 놓기 막대 표시", "Hide Moonlight Drop Strip": "파일 놓기 막대 숨기기",
            "Test File Transfer": "파일 전송 테스트", "Open Mac Folder": "Mac 수신 폴더 열기", "Reveal Last Mac Receive": "최근 Mac 수신 파일 표시", "Copy Last Mac Receive": "최근 Mac 수신 파일 복사",
            "Open Windows Folder": "Windows 수신 폴더 열기", "Reveal Last Windows Receive": "최근 Windows 수신 파일 표시", "Copy Last Windows Receive": "최근 Windows 수신 파일 복사",
            "Cancel": "취소", "Saved": "저장됨", "Wake on LAN": "Wake-on-LAN",
            "Available for Companion services": "Companion 서비스 사용 가능", "Unavailable for Companion services": "Companion 서비스 사용 불가", "Service check pending": "서비스 확인 중", "Moonlight apps unavailable": "스트리밍 앱 목록을 가져올 수 없음",
            "Moonlight protocol ports are fixed and shown for forwarding reference only.": "Moonlight 포트는 고정되어 있으며 라우터 포트 전달 설정용으로 표시됩니다.",
            "Moonlight ports must also be forwarded on the router to Sunshine. The Moonlight client uses its own protocol ports; Companion stores this list as a per-host forwarding reference.": "인터넷 연결 시 라우터에서 Sunshine으로 포트를 전달해야 합니다. Moonlight 포트는 고정되어 있으며, 이 목록은 호스트별 포트 전달 설정을 위한 참고용으로 저장됩니다.",
            "Search logs": "로그 검색", "All": "전체", "Errors": "오류", "Transfers": "파일 전송", "Clipboard": "클립보드", "Services": "서비스", "Run": "실행", "Enter command, e.g. status or start HOST": "명령 입력 (예: status 또는 start HOST)",
            "Language": "언어", "System language": "시스템 언어 사용", "Simplified Chinese": "简体中文",
            "Traditional Chinese": "繁體中文", "Japanese": "日本語", "Korean": "한국어", "English": "English",
            "Live Logs": "실시간 로그", "Open Log Directory": "로그 폴더 열기"
            , "Offline": "오프라인", "Host status pending": "호스트 상태 확인 중", "Wake Host": "호스트 깨우기", "Set MAC address in Manage Hosts to enable.": "호스트 관리에서 MAC 주소를 설정하면 오프라인 호스트를 깨울 수 있습니다.", "Select a host to enable Wake-on-LAN.": "호스트를 선택해야 Wake-on-LAN을 사용할 수 있습니다.", "Host is offline; Wake-on-LAN is available.": "호스트가 오프라인이므로 Wake-on-LAN을 사용할 수 있습니다.", "Configure a host MAC address before sending Wake-on-LAN.": "Wake-on-LAN을 보내기 전에 호스트 MAC 주소를 설정하세요.", "Host is online; Wake-on-LAN is disabled.": "호스트가 온라인이므로 Wake-on-LAN이 비활성화되었습니다.", "Host status unknown; refresh hosts first.": "호스트 상태를 알 수 없습니다. 먼저 호스트를 새로 고침하세요.", "No offline hosts available for Wake-on-LAN": "Wake-on-LAN을 사용할 오프라인 호스트 없음"
        ]
        if let translation = localized[value] { return translation }
    }

    if activeUILanguage.hasPrefix("zh") {
        if let translation = translations[value] { return translation }
    }

    let phraseTranslations = [
        "Starting clipboard sync, keyboard helper, and Moonlight.": "正在启动剪贴板同步、键盘辅助程序和 Moonlight。",
        "Moonlight launched with saved settings.": "已按保存的设置启动 Moonlight。",
        "Starting clipboard sync": "正在启动剪贴板同步",
        "Launcher exited with status ": "启动器退出，状态码：",
        "Stop script exited with status ": "停止脚本退出，状态码：",
        "Moonlight stop exited with status ": "Moonlight 停止操作退出，状态码：",
        "Moonlight is streaming to configured host: ": "Moonlight 正在向配置的主机串流：",
        "Moonlight is connected to another host: ": "Moonlight 正在连接其他主机：",
        "Could not stop automatic services: ": "无法停止自动服务：",
        "Could not start automatic services: ": "无法启动自动服务：",
        "Windows receive folder open failed: ": "打开 Windows 接收目录失败：",
        "Could not save receive state: ": "无法保存接收状态：",
        "Could not request keyboard helper permission: ": "无法请求键盘辅助程序权限：",
        "Could not send Mac file clipboard: ": "无法发送 Mac 文件剪贴板内容：",
        "Could not receive Windows file clipboard: ": "无法接收 Windows 文件剪贴板内容：",
        " is ready in the Windows receive folder.": "已在 Windows 接收目录中就绪。",
        " is ready in the Mac receive folder.": "已在 Mac 接收目录中就绪。",
        " items are ready in the Windows receive folder: ": " 个文件已在 Windows 接收目录中就绪：",
        " items are ready in the Mac receive folder: ": " 个文件已在 Mac 接收目录中就绪：",
        "Ready in the Windows receive folder: ": "已在 Windows 接收目录中就绪：",
        "Ready in the Mac receive folder: ": "已在 Mac 接收目录中就绪：",
        "Copied ": "已复制 ",
        " to the Mac clipboard.": " 到 Mac 剪贴板。",
        " files are ready to paste.": " 个文件已就绪，可以粘贴。",
        " file is ready to paste.": " 个文件已就绪，可以粘贴。",
        "Could not prepare ": "无法准备 ",
        "The latest files are ready in the Windows receive folder.": "最新文件已在 Windows 接收目录中就绪。",
        "The latest files are ready in the Mac receive folder.": "最新文件已在 Mac 接收目录中就绪。"
    ]
    if activeUILanguage.hasPrefix("zh") {
        for (english, chinese) in phraseTranslations.sorted(by: { $0.key.count > $1.key.count }) {
            if value.contains(english) {
                let translated = value.replacingOccurrences(of: english, with: chinese)
                return activeUILanguage == "zh-Hant" ? traditionalChinese(translated) : translated
            }
        }
    }
    return value
}

private func moonlightSummarizedNames(_ names: [String], emptySummary: String = "files") -> String {
    guard !names.isEmpty else {
        return emptySummary
    }
    let visibleNames = names.prefix(2).joined(separator: ", ")
    let remaining = names.count - min(names.count, 2)
    if remaining > 0 {
        return "\(visibleNames), +\(remaining) more"
    }
    return visibleNames
}

private func moonlightPathDisplayName(_ path: String) -> String {
    let separators = CharacterSet(charactersIn: "\\/")
    let trimmed = path
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: separators)
    guard !trimmed.isEmpty else {
        return ""
    }
    return trimmed
        .split { character in
            character == "\\" || character == "/"
        }
        .last
        .map(String.init) ?? trimmed
}

private func moonlightWindowsImportSummary(importedNamesB64: String, importedPaths: [String]) -> String {
    let encoded = importedNamesB64.trimmingCharacters(in: .whitespacesAndNewlines)
    if !encoded.isEmpty,
       let data = Data(base64Encoded: encoded),
       let text = String(data: data, encoding: .utf8) {
        let names = text
            .split(separator: "\u{1f}", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !names.isEmpty {
            return moonlightSummarizedNames(names, emptySummary: "")
        }
    }

    let fallbackNames = importedPaths
        .map(moonlightPathDisplayName)
        .filter { !$0.isEmpty }
    return moonlightSummarizedNames(fallbackNames, emptySummary: "")
}

private func moonlightWindowsImportConfirmed(id: String, confirmation: String, importedPaths: [String]) -> Bool {
    !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !confirmation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        confirmation.trimmingCharacters(in: .whitespacesAndNewlines) != "pending" &&
        !importedPaths.isEmpty
}

private func moonlightWindowsReceiveDetailIsPartiallyMissing(_ detail: String) -> Bool {
    detail.contains("some received items were unavailable")
}

private func moonlightWindowsReceiveRevealResultDetail(
    summary: String,
    openerDetail: String,
    remainingPathCount: Int
) -> String {
    let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedSummary.isEmpty else {
        return openerDetail
    }

    let partial = moonlightWindowsReceiveDetailIsPartiallyMissing(openerDetail)
    let itemText = remainingPathCount == 1 ? "item" : "items"
    if openerDetail.contains("select") {
        if partial {
            return "Selected the remaining Windows receive \(itemText) from \(trimmedSummary); some received items were unavailable."
        }
        return "Selected \(trimmedSummary) in Windows."
    }

    if openerDetail.contains("containing folder") {
        if partial {
            return "Opened the containing folder for the remaining Windows receive \(itemText) from \(trimmedSummary); some received items were unavailable."
        }
        return "Opened the containing folder for \(trimmedSummary) in Windows."
    }

    if openerDetail.contains("different folders") {
        if partial {
            return "Opened the Windows receive folder for the remaining Windows receive \(itemText) from \(trimmedSummary) because they are in different folders; some received items were unavailable."
        }
        return "Opened the Windows receive folder for \(trimmedSummary) because the received items are in different folders."
    }

    if partial {
        return "Opened the Windows receive folder for \(trimmedSummary); some received items were unavailable."
    }
    return "Opened the Windows receive folder for \(trimmedSummary)."
}

private func moonlightWindowsReceiveAutoRevealSuffix(
    summary: String,
    openerDetail: String,
    remainingPathCount: Int,
    succeeded: Bool,
    expired: Bool
) -> String {
    guard succeeded else {
        return " Windows receive folder open failed: \(openerDetail)"
    }
    if expired {
        return " \(openerDetail)."
    }
    let detail = moonlightWindowsReceiveRevealResultDetail(
        summary: summary,
        openerDetail: openerDetail,
        remainingPathCount: remainingPathCount
    )
    return " \(detail)"
}

private func moonlightWindowsReceiveAvailabilityDetail(summary: String, pathCount: Int) -> String {
    let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedSummary.isEmpty else {
        if pathCount == 1 {
            return "1 item is ready in the Windows receive folder."
        }
        if pathCount > 1 {
            return "\(pathCount) items are ready in the Windows receive folder."
        }
        return "The latest files are ready in the Windows receive folder."
    }

    if pathCount == 1 {
        return "\(trimmedSummary) is ready in the Windows receive folder."
    }
    if pathCount > 1 {
        return "\(pathCount) items are ready in the Windows receive folder: \(trimmedSummary)."
    }
    return "Ready in the Windows receive folder: \(trimmedSummary)"
}

private func moonlightPrunedWindowsReceiveState(
    _ state: [String: String],
    remainingPaths: [String],
    clipboardReadyOverride: String? = nil
) -> [String: String] {
    let paths = remainingPaths
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    guard !paths.isEmpty else { return state }

    var values = state
    if let clipboardReadyOverride {
        values["clipboard_ready"] = clipboardReadyOverride
    }
    values["imported_names_b64"] = ""
    values["imported_paths"] = "\(paths.count)"
    for key in Array(values.keys) where key.range(of: #"^imported_path_\d+(_b64)?$"#, options: .regularExpression) != nil {
        values.removeValue(forKey: key)
    }
    for (index, path) in paths.enumerated() {
        values["imported_path_\(index + 1)"] = path
        values["imported_path_\(index + 1)_b64"] = Data(path.utf8).base64EncodedString()
    }
    return values
}

private struct MoonlightWindowsReceiveClipboardRestoreOutput {
    let detail: String
    let remainingPaths: [String]
}

private func moonlightParseWindowsReceiveClipboardRestoreOutput(
    _ text: String?,
    fallbackDetail: String
) -> MoonlightWindowsReceiveClipboardRestoreOutput {
    moonlightParseWindowsReceiveMachineOutput(
        text,
        fallbackDetail: fallbackDetail,
        machinePrefix: "MOONLIGHT_COPY"
    )
}

private func moonlightParseWindowsReceiveFolderOpenOutput(
    _ text: String?,
    fallbackDetail: String
) -> MoonlightWindowsReceiveClipboardRestoreOutput {
    moonlightParseWindowsReceiveMachineOutput(
        text,
        fallbackDetail: fallbackDetail,
        machinePrefix: "MOONLIGHT_OPEN"
    )
}

private func moonlightParseWindowsReceiveMachineOutput(
    _ text: String?,
    fallbackDetail: String,
    machinePrefix: String
) -> MoonlightWindowsReceiveClipboardRestoreOutput {
    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmed.isEmpty else {
        return MoonlightWindowsReceiveClipboardRestoreOutput(detail: fallbackDetail, remainingPaths: [])
    }

    let pathPrefix = "\(machinePrefix)_PATH_"
    let pathSuffix = "_B64"
    var detailLines: [String] = []
    var pathsByIndex: [Int: String] = [:]
    for rawLine in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { continue }

        if line.hasPrefix(pathPrefix),
           let equalsIndex = line.firstIndex(of: "=") {
            let key = String(line[..<equalsIndex])
            let value = String(line[line.index(after: equalsIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if key.hasSuffix(pathSuffix) {
                let indexStart = key.index(key.startIndex, offsetBy: pathPrefix.count)
                let indexEnd = key.index(key.endIndex, offsetBy: -pathSuffix.count)
                let indexText = String(key[indexStart..<indexEnd])
                if let index = Int(indexText),
                   let data = Data(base64Encoded: value),
                   let path = String(data: data, encoding: .utf8) {
                    let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedPath.isEmpty {
                        pathsByIndex[index] = trimmedPath
                    }
                }
                continue
            }
        }

        if line.hasPrefix("MOONLIGHT_COPY_") || line.hasPrefix("MOONLIGHT_OPEN_") {
            continue
        }
        detailLines.append(line)
    }

    let detail = detailLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    let remainingPaths = pathsByIndex.keys.sorted().compactMap { pathsByIndex[$0] }
    return MoonlightWindowsReceiveClipboardRestoreOutput(
        detail: detail.isEmpty ? fallbackDetail : detail,
        remainingPaths: remainingPaths
    )
}

private func moonlightMacReceiveAvailabilityDetail(availableCount: Int, totalCount: Int, summary: String) -> String {
    let names = moonlightMacReceiveSummaryNames(summary, count: availableCount)
    if totalCount > availableCount {
        let verb = availableCount == 1 ? "is" : "are"
        return "\(availableCount) of \(totalCount) received items \(verb) still available in the Mac receive folder: \(names)."
    }
    if availableCount == 1 {
        return "\(names) is ready in the Mac receive folder."
    }
    if availableCount > 1 {
        return "\(availableCount) received items are ready in the Mac receive folder: \(names)."
    }
    return "The latest files are ready in the Mac receive folder."
}

private func moonlightMacReceiveCopyDetail(availableCount: Int, totalCount: Int, summary: String) -> String {
    let names = moonlightMacReceiveSummaryNames(summary, count: availableCount)
    if totalCount > availableCount {
        let itemText = availableCount == 1 ? "1 received item is" : "\(availableCount) received items are"
        return "\(itemText) ready to paste: \(names). Some received items were unavailable."
    }
    if availableCount == 1 {
        return "\(names) is ready to paste."
    }
    return "\(availableCount) received items are ready to paste: \(names)."
}

private func moonlightPrunedMacReceiveState(
    _ state: [String: String],
    remainingURLs: [URL]
) -> [String: String] {
    let urls = remainingURLs.filter { !$0.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    guard !urls.isEmpty else { return state }

    var values = state
    for key in Array(values.keys) where key.hasPrefix("file_path_") || key.hasPrefix("file_name_") {
        values.removeValue(forKey: key)
    }
    if (values["kind"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        values["kind"] = "files"
    }
    values["files"] = "\(urls.count)"
    values["file_paths"] = "\(urls.count)"
    for (index, url) in urls.enumerated() {
        let path = url.path
        let name = url.lastPathComponent
        values["file_path_\(index + 1)"] = path
        values["file_path_\(index + 1)_b64"] = Data(path.utf8).base64EncodedString()
        values["file_name_\(index + 1)"] = name
        values["file_name_\(index + 1)_b64"] = Data(name.utf8).base64EncodedString()
    }
    return values
}

private func moonlightMacReceiveSummaryNames(_ summary: String, count: Int) -> String {
    let prefix = count == 1 ? "1 item: " : "\(count) items: "
    guard summary.hasPrefix(prefix) else {
        return summary
    }
    return String(summary.dropFirst(prefix.count))
}

struct CompanionSettings {
    static let orderedKeys = [
        "WINDOWS_SSH",
        "MOONLIGHT_HOST",
        "MOONLIGHT_LAST_HOST",
        "MOONLIGHT_APP",
        "MOONLIGHT_STREAM_APP",
        "MOONLIGHT_RESOLUTION",
        "MOONLIGHT_FPS",
        "MOONLIGHT_BITRATE",
        "MOONLIGHT_DISPLAY_MODE",
        "MOONLIGHT_DISPLAY_INDEX",
        "MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS",
        "MOONLIGHT_VIDEO_CODEC",
        "MOONLIGHT_HDR",
        "MOONLIGHT_AUDIO_ON_HOST",
        "MOONLIGHT_CAPTURE_SYSTEM_KEYS",
        "MOONLIGHT_ABSOLUTE_MOUSE",
        "MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN",
        "MOONLIGHT_QUIT_EXISTING",
        "MOONLIGHT_COMPANION_SHOW_WINDOW_ON_LAUNCH",
        "MOONLIGHT_COMPANION_START_AT_LOGIN",
        "MOONLIGHT_COMPANION_START_HIDDEN",
        "MOONLIGHT_COMPANION_SHOW_DOCK_ICON",
        "MOONLIGHT_COMPANION_SHOW_STATUS_ITEM",
        "MOONLIGHT_COMPANION_LANGUAGE",
        "MOONLIGHT_COMPANION_ACTIVATE_ON_LAUNCH",
        "MOONLIGHT_ACTIVATE_ON_LAUNCH",
        "MOONLIGHT_CAPSLOCK_HANGUL",
        "MOONLIGHT_SHORTCUT_REMAP",
        "MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT",
        "MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT",
        "MOONLIGHT_CLIPBOARD_TCP",
        "MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT",
        "MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_LOCAL_PORT",
        "MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT",
        "MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_LOCAL_PORT",
        "MOONLIGHT_CLIPBOARD_MAX_BYTES",
        "MOONLIGHT_CLIPBOARD_HELPER_TIMEOUT_SECONDS",
        "MOONLIGHT_CLIPBOARD_TCP_IO_TIMEOUT_MS",
        "MOONLIGHT_TRANSFER_MAC_DIR",
        "MOONLIGHT_TRANSFER_WINDOWS_DIR",
        "MOONLIGHT_TRANSFER_DROP_OVERLAY",
        "MOONLIGHT_TRANSFER_OVERSIZE_DIRECT",
        "MOONLIGHT_TRANSFER_SCREEN_DROP_AUTO_PASTE",
        "MOONLIGHT_TRANSFER_ACTIVATE_MOONLIGHT_FOR_PASTE",
        "MOONLIGHT_TRANSFER_AUTO_PASTE",
        "MOONLIGHT_TRANSFER_NOTIFY",
        "MOONLIGHT_TRANSFER_REVEAL_MAC_DIR",
        "MOONLIGHT_TRANSFER_REVEAL_WINDOWS_DIR"
    ]

    var values: [String: String]

    subscript(key: String) -> String {
        get { values[key] ?? "" }
        set { values[key] = newValue }
    }

    func bool(_ key: String) -> Bool {
        switch self[key].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "y", "yes", "true", "on":
            return true
        default:
            return false
        }
    }

    mutating func setBool(_ key: String, _ enabled: Bool) {
        values[key] = enabled ? "yes" : "no"
    }
}

enum SettingsFile {
    static let userURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MoonlightCompanion/moonlight-companion.conf")
    }()

    static let loginAgentURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.lunamana.moonlight-companion.plist")
    }()

    static func bundledURL(resourceURL: URL) -> URL {
        let local = resourceURL.appendingPathComponent("config/moonlight-companion.conf")
        if FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        return resourceURL.appendingPathComponent("config/moonlight-companion.conf.example")
    }

    static func load(resourceURL: URL) -> CompanionSettings {
        let example = resourceURL.appendingPathComponent("config/moonlight-companion.conf.example")
        let local = resourceURL.appendingPathComponent("config/moonlight-companion.conf")
        var values = parse(url: example)
        if FileManager.default.fileExists(atPath: local.path) {
            values.merge(parse(url: local)) { _, new in new }
        }
        if FileManager.default.fileExists(atPath: userURL.path) {
            let userValues = parse(url: userURL)
            values.merge(userValues) { _, new in new }
            applyQuietDefaultMigration(userValues: userValues, values: &values)
            applyWindowVisibilityMigration(userValues: userValues, values: &values)
        }
        if let windowsSSH = values["WINDOWS_SSH"] {
            values["WINDOWS_SSH"] = normalizedWindowsSSH(windowsSSH)
        }
        if values["MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN"] == nil {
            values["MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN"] = "yes"
        }
        return CompanionSettings(values: values)
    }

    private static func normalizedWindowsSSH(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "]moonlight-windows" ? "moonlight-windows" : trimmed
    }

    private static func applyQuietDefaultMigration(userValues: [String: String], values: inout [String: String]) {
        guard userValues["MOONLIGHT_COMPANION_ACTIVATE_ON_LAUNCH"] == nil else {
            return
        }

        let revealMacDir = userValues["MOONLIGHT_TRANSFER_REVEAL_MAC_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if revealMacDir == "yes" {
            values["MOONLIGHT_TRANSFER_REVEAL_MAC_DIR"] = "no"
        }
    }

    private static func applyWindowVisibilityMigration(userValues: [String: String], values: inout [String: String]) {
        if userValues["MOONLIGHT_COMPANION_SHOW_WINDOW_ON_LAUNCH"] == nil {
            values["MOONLIGHT_COMPANION_SHOW_WINDOW_ON_LAUNCH"] = "no"
        }
    }

    static func parse(url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return [:]
        }

        return parse(text: text)
    }

    static func parse(text: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }

            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }

            let key = String(parts[0]).trimmingCharacters(in: .whitespaces)
            var value = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value.removeFirst()
                value.removeLast()
                value = value.replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            values[key] = value
        }
        return values
    }

    static func save(_ settings: CompanionSettings) throws {
        try FileManager.default.createDirectory(
            at: userURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var lines = ["# Moonlight Companion settings", ""]
        for key in CompanionSettings.orderedKeys {
            let value = settings[key]
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            lines.append("\(key)=\"\(value)\"")
        }
        lines.append("")
        try lines.joined(separator: "\n").write(to: userURL, atomically: true, encoding: .utf8)
    }
}

private enum SSHCredentialStore {
    static let service = "com.lunamana.moonlight-companion.ssh-password"

    static func password(for account: String) -> String? {
        guard !account.isEmpty else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(password: String, for account: String) -> OSStatus {
        guard !account.isEmpty else { return errSecParam }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let data = Data(password.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return updateStatus }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    @discardableResult
    static func remove(account: String) -> OSStatus {
        guard !account.isEmpty else { return errSecParam }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        return SecItemDelete(query as CFDictionary)
    }
}

private struct CompanionHostRecord: Codable, Equatable {
    var name: String
    var uuid: String
    var address: String
    var isInternetHost: Bool
    var sshAddress: String
    var sshUser: String
    var sshPort: String
    var sshAuthMethod: String
    var sshIdentityFile: String
    var sshKeychainAccount: String
    var moonlightPorts: String
    var capslockPort: String
    var clipboardMacToWindowsPort: String
    var clipboardWindowsToMacPort: String
    var applications: [String]
    var appProbeSucceeded: Bool
    var isOnline: Bool?
    var wakeMACAddress: String
    var wakeBroadcastAddress: String
    var wakePort: Int
    var serviceProbeSucceeded: Bool?
    var serviceProbeDetail: String
    var updatedAt: Date

    init(
        name: String,
        uuid: String,
        address: String,
        isInternetHost: Bool = false,
        sshAddress: String = "",
        sshUser: String = "",
        sshPort: String = "",
        sshAuthMethod: String = "config",
        sshIdentityFile: String = "",
        sshKeychainAccount: String = "",
        moonlightPorts: String = "TCP 47984,47989,48010; UDP 47998,47999,48000,48002,48010",
        capslockPort: String = "47321",
        clipboardMacToWindowsPort: String = "47331",
        clipboardWindowsToMacPort: String = "47332",
        applications: [String] = [],
        appProbeSucceeded: Bool = false,
        isOnline: Bool? = nil,
        wakeMACAddress: String = "",
        wakeBroadcastAddress: String = "255.255.255.255",
        wakePort: Int = 9,
        serviceProbeSucceeded: Bool? = nil,
        serviceProbeDetail: String = "",
        updatedAt: Date = Date()
    ) {
        self.name = name
        self.uuid = uuid
        self.address = address
        self.isInternetHost = isInternetHost
        self.sshAddress = sshAddress
        self.sshUser = sshUser
        self.sshPort = sshPort
        self.sshAuthMethod = sshAuthMethod
        self.sshIdentityFile = sshIdentityFile
        self.sshKeychainAccount = sshKeychainAccount.isEmpty
            ? Self.keychainAccount(address: address, uuid: uuid)
            : sshKeychainAccount
        self.moonlightPorts = moonlightPorts
        self.capslockPort = capslockPort
        self.clipboardMacToWindowsPort = clipboardMacToWindowsPort
        self.clipboardWindowsToMacPort = clipboardWindowsToMacPort
        self.applications = applications
        self.appProbeSucceeded = appProbeSucceeded
        self.isOnline = isOnline
        self.wakeMACAddress = wakeMACAddress
        self.wakeBroadcastAddress = wakeBroadcastAddress
        self.wakePort = wakePort
        self.serviceProbeSucceeded = serviceProbeSucceeded
        self.serviceProbeDetail = serviceProbeDetail
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case name, uuid, address, isInternetHost, sshAddress, sshUser, sshPort, sshAuthMethod, sshIdentityFile, sshKeychainAccount
        case moonlightPorts, capslockPort, clipboardMacToWindowsPort, clipboardWindowsToMacPort
        case applications, appProbeSucceeded, isOnline, wakeMACAddress, wakeBroadcastAddress, wakePort
        case serviceProbeSucceeded, serviceProbeDetail, updatedAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        uuid = try values.decodeIfPresent(String.self, forKey: .uuid) ?? ""
        address = try values.decodeIfPresent(String.self, forKey: .address) ?? ""
        isInternetHost = try values.decodeIfPresent(Bool.self, forKey: .isInternetHost) ?? false
        sshAddress = try values.decodeIfPresent(String.self, forKey: .sshAddress) ?? ""
        sshUser = try values.decodeIfPresent(String.self, forKey: .sshUser) ?? ""
        sshPort = try values.decodeIfPresent(String.self, forKey: .sshPort) ?? ""
        sshAuthMethod = try values.decodeIfPresent(String.self, forKey: .sshAuthMethod) ?? "config"
        sshIdentityFile = try values.decodeIfPresent(String.self, forKey: .sshIdentityFile) ?? ""
        sshKeychainAccount = try values.decodeIfPresent(String.self, forKey: .sshKeychainAccount)
            ?? Self.keychainAccount(address: address, uuid: uuid)
        moonlightPorts = try values.decodeIfPresent(String.self, forKey: .moonlightPorts) ?? "TCP 47984,47989,48010; UDP 47998,47999,48000,48002,48010"
        capslockPort = try values.decodeIfPresent(String.self, forKey: .capslockPort) ?? "47321"
        clipboardMacToWindowsPort = try values.decodeIfPresent(String.self, forKey: .clipboardMacToWindowsPort) ?? "47331"
        clipboardWindowsToMacPort = try values.decodeIfPresent(String.self, forKey: .clipboardWindowsToMacPort) ?? "47332"
        applications = try values.decodeIfPresent([String].self, forKey: .applications) ?? []
        appProbeSucceeded = try values.decodeIfPresent(Bool.self, forKey: .appProbeSucceeded) ?? false
        isOnline = try values.decodeIfPresent(Bool.self, forKey: .isOnline)
        wakeMACAddress = try values.decodeIfPresent(String.self, forKey: .wakeMACAddress) ?? ""
        wakeBroadcastAddress = try values.decodeIfPresent(String.self, forKey: .wakeBroadcastAddress) ?? "255.255.255.255"
        wakePort = try values.decodeIfPresent(Int.self, forKey: .wakePort) ?? 9
        serviceProbeSucceeded = try values.decodeIfPresent(Bool.self, forKey: .serviceProbeSucceeded)
        serviceProbeDetail = try values.decodeIfPresent(String.self, forKey: .serviceProbeDetail) ?? ""
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    var identityKey: String {
        let normalizedUUID = uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalizedUUID.isEmpty {
            return "uuid:\(normalizedUUID)"
        }
        return "address:\(Self.normalizedAddress(address))"
    }

    func matches(_ other: CompanionHostRecord) -> Bool {
        let leftAddress = Self.normalizedAddress(address)
        let rightAddress = Self.normalizedAddress(other.address)
        if !leftAddress.isEmpty && leftAddress == rightAddress {
            return true
        }
        let leftUUID = uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rightUUID = other.uuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !leftUUID.isEmpty && leftUUID == rightUUID
    }

    var displayTitle: String {
        let hostName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let addressText = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = hostName.isEmpty ? addressText : hostName
        let suffix = addressText.isEmpty || addressText == title ? "" : " (\(addressText))"
        let serviceText: String
        if isOnline == false {
            serviceText = " · \(uiText("Offline"))"
        } else if isOnline == nil {
            serviceText = " · \(uiText("Host status pending"))"
        } else if appProbeSucceeded {
            switch serviceProbeSucceeded {
            case true:
                serviceText = " · \(uiText("Available for Companion services"))"
            case false:
                serviceText = " · \(uiText("Unavailable for Companion services"))"
            case nil:
                serviceText = " · \(uiText("Service check pending"))"
            }
        } else {
            serviceText = " · \(uiText("Moonlight apps unavailable"))"
        }
        let internetText = isInternetHost ? " · \(uiText("Internet"))" : ""
        return title + suffix + internetText + serviceText
    }

    var sshTarget: String {
        let configuredAddress = sshAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = configuredAddress.isEmpty ? address : configuredAddress
        let user = sshUser.trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty && !user.isEmpty { return "\(user)@\(host)" }
        return host.isEmpty ? address : host
    }

    static func keychainAccount(address: String, uuid: String) -> String {
        let seed = uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? address : uuid
        let text = Data(seed.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "host-" + (text.isEmpty ? UUID().uuidString : text)
    }

    var servicePortSummary: String {
        "Moonlight: \(moonlightPorts), SSH: \(sshPort.isEmpty ? "default" : sshPort), Companion: \(capslockPort)/\(clipboardMacToWindowsPort)/\(clipboardWindowsToMacPort)"
    }

    static func normalizedAddress(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if result.hasPrefix("[") && result.hasSuffix("]") {
            result.removeFirst()
            result.removeLast()
        }
        return result
    }
}

private struct CompanionCommandRequest: Codable {
    let arguments: [String]
}

private enum CompanionCommandEndpoint {
    static let socketURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MoonlightCompanion/control.sock")
}

private final class CompanionCommandServer {
    private let handler: ([String]) -> String
    private var listenFD: Int32 = -1
    private var running = false

    init(handler: @escaping ([String]) -> String) {
        self.handler = handler
    }

    func start() {
        guard !running else { return }
        let path = CompanionCommandEndpoint.socketURL.path
        try? FileManager.default.createDirectory(
            at: CompanionCommandEndpoint.socketURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8) + [0]
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: pathBytes)
        }
        let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, addressLength)
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            return
        }

        listenFD = fd
        running = true
        chmod(path, 0o600)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        running = false
        if listenFD >= 0 {
            shutdown(listenFD, SHUT_RDWR)
            close(listenFD)
            listenFD = -1
        }
        unlink(CompanionCommandEndpoint.socketURL.path)
    }

    private func acceptLoop() {
        while running {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { continue }
            handle(client)
        }
    }

    private func handle(_ client: Int32) {
        var input = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(client, &buffer, buffer.count)
            if count <= 0 { break }
            input.append(buffer, count: count)
            if input.contains(0x0A) { break }
        }

        let response: String
        if let line = String(data: input, encoding: .utf8),
           let data = line.split(separator: "\n", maxSplits: 1).first?.data(using: .utf8),
           let request = try? JSONDecoder().decode(CompanionCommandRequest.self, from: data) {
            response = handler(request.arguments)
        } else {
            response = "error: invalid command request"
        }
        let output = Data((response + "\n").utf8)
        output.withUnsafeBytes { bytes in
            _ = write(client, bytes.baseAddress, output.count)
        }
        shutdown(client, SHUT_WR)
        close(client)
    }
}

private enum WakeOnLAN {
    static func normalizedMAC(_ value: String) -> [UInt8]? {
        let hex = value.filter { $0.isHexDigit }
        guard hex.count == 12 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        for _ in 0..<6 {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    static func send(macAddress: String, broadcastAddress: String, port: Int) -> String? {
        guard let mac = normalizedMAC(macAddress) else {
            return "Invalid MAC address."
        }
        guard (1...65535).contains(port) else {
            return "Wake port must be between 1 and 65535."
        }
        var packet = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { packet.append(contentsOf: mac) }

        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return "Could not create UDP socket." }
        defer { close(fd) }
        var enabled: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            return "Could not enable UDP broadcast."
        }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        guard inet_pton(AF_INET, broadcastAddress, &address.sin_addr) == 1 else {
            return "Invalid broadcast address."
        }
        let sent = packet.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == packet.count ? nil : "Could not send Wake-on-LAN packet."
    }
}

private func companionHostEnvironment(
    host: CompanionHostRecord,
    settings: CompanionSettings
) -> [String: String] {
    var environment: [String: String] = ["WINDOWS_SSH": settings["WINDOWS_SSH"]]
    let sshAddress = host.sshAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    let sshUser = host.sshUser.trimmingCharacters(in: .whitespacesAndNewlines)
    let sshHost = sshAddress.isEmpty ? host.address : sshAddress
    let authenticationMethod = host.sshAuthMethod.isEmpty ? "config" : host.sshAuthMethod
    let sshConfigurationTargets = [sshAddress, settings["WINDOWS_SSH"], host.address]
    let matchingSystemTarget = authenticationMethod == "config"
        ? SystemSSHConfiguration.matchingTarget(in: sshConfigurationTargets)
        : nil

    if authenticationMethod == "config" {
        // A matching Host block owns HostName, User, Port, and identity
        // selection. Use the matched alias as the SSH target and clear every
        // per-host override so stale editor values cannot bypass that block.
        environment["WINDOWS_SSH_AUTH_METHOD"] = matchingSystemTarget == nil ? "unavailable" : "config"
        environment["WINDOWS_SSH_CONFIG_TARGET"] = matchingSystemTarget ?? ""
        environment["WINDOWS_SSH"] = matchingSystemTarget ?? ""
        environment["WINDOWS_SSH_FALLBACK_TARGET"] = matchingSystemTarget ?? ""
        environment["WINDOWS_SSH_HOST_OVERRIDE"] = ""
        environment["WINDOWS_SSH_USER"] = ""
        environment["WINDOWS_SSH_PORT"] = ""
        environment["WINDOWS_SSH_IDENTITY_FILE"] = ""
    } else {
        environment["WINDOWS_SSH_CONFIG_TARGET"] = ""
        environment["WINDOWS_SSH_AUTH_METHOD"] = authenticationMethod
        environment["WINDOWS_SSH_HOST_OVERRIDE"] = sshHost
        environment["WINDOWS_SSH_FALLBACK_TARGET"] = sshUser.isEmpty ? sshHost : "\(sshUser)@\(sshHost)"
        environment["WINDOWS_SSH_USER"] = sshUser
    }
    environment["WINDOWS_SSH_KEYCHAIN_SERVICE"] = SSHCredentialStore.service
    environment["WINDOWS_SSH_KEYCHAIN_ACCOUNT"] = host.sshKeychainAccount
    if host.sshAuthMethod == "password" {
        let askpass = (Bundle.main.resourceURL ?? URL(fileURLWithPath: "/")).appendingPathComponent("mac/ssh-keychain-askpass.sh").path
        environment["WINDOWS_SSH_BATCH_MODE"] = "no"
        environment["SSH_ASKPASS"] = askpass
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        if environment["DISPLAY"] == nil { environment["DISPLAY"] = ":0" }
    }
    if authenticationMethod != "config",
       !host.sshPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        environment["WINDOWS_SSH_PORT"] = host.sshPort
    }
    if host.sshAuthMethod == "key" && !host.sshIdentityFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        environment["WINDOWS_SSH_IDENTITY_FILE"] = host.sshIdentityFile
    }
    if !host.capslockPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        environment["MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT"] = host.capslockPort
    }
    if !host.clipboardMacToWindowsPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        environment["MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT"] = host.clipboardMacToWindowsPort
    }
    if !host.clipboardWindowsToMacPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        environment["MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT"] = host.clipboardWindowsToMacPort
    }
    return environment
}

private enum MoonlightHostDiscovery {
    static let hostsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MoonlightCompanion/hosts.json")

    static func loadSavedHosts() -> [CompanionHostRecord] {
        guard let data = try? Data(contentsOf: hostsURL),
              let hosts = try? JSONDecoder().decode([CompanionHostRecord].self, from: data) else {
            return []
        }
        return deduplicate(hosts)
    }

    static func saveHosts(_ hosts: [CompanionHostRecord]) throws {
        let directory = hostsURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(deduplicate(hosts))
        try data.write(to: hostsURL, options: .atomic)
    }

    static func candidateHosts(configuredAddress: String) -> [CompanionHostRecord] {
        var candidates = loadSavedHosts()
        let plistHosts = pairedHosts()
        for host in plistHosts {
            merge(host, into: &candidates)
        }

        let configured = configuredAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configured.isEmpty && !configured.contains("x.y.z") {
            merge(CompanionHostRecord(
                name: "",
                uuid: "",
                address: configured,
                applications: [],
                appProbeSucceeded: false,
                serviceProbeSucceeded: nil,
                serviceProbeDetail: "",
                updatedAt: Date()
            ), into: &candidates)
        }
        return deduplicate(candidates)
    }

    private static func pairedHosts() -> [CompanionHostRecord] {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.moonlight-stream.Moonlight.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let values = plist as? [String: Any] else {
            return []
        }

        let count: Int
        if let number = values["hosts.size"] as? NSNumber {
            count = number.intValue
        } else if let string = values["hosts.size"] as? String {
            count = Int(string) ?? 0
        } else {
            count = 0
        }
        guard count > 0 else { return [] }

        var hosts: [CompanionHostRecord] = []
        for index in 1...count {
            func string(_ suffix: String) -> String {
                values["hosts.\(index).\(suffix)"] as? String ?? ""
            }
            let name = string("hostname")
            let uuid = string("uuid")
            let rawMAC = values["hosts.\(index).mac"]
            let wakeMACAddress = Self.formatMAC(rawMAC)
            let address = [string("localaddress"), string("address"), name]
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
            guard !address.isEmpty else { continue }
            hosts.append(CompanionHostRecord(
                name: name.isEmpty ? address : name,
                uuid: uuid,
                address: address,
                applications: [],
                appProbeSucceeded: false,
                wakeMACAddress: wakeMACAddress ?? "",
                serviceProbeSucceeded: nil,
                serviceProbeDetail: "",
                updatedAt: Date()
            ))
        }
        return deduplicate(hosts)
    }

    static func detectedHostName(for address: String) -> String? {
        let target = CompanionHostRecord.normalizedAddress(address)
        guard !target.isEmpty else { return nil }
        for host in pairedHosts() + loadSavedHosts() {
            let hostAddress = CompanionHostRecord.normalizedAddress(host.address)
            let hostName = host.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard hostAddress == target || CompanionHostRecord.normalizedAddress(hostName) == target else { continue }
            guard !hostName.isEmpty else { continue }
            if CompanionHostRecord.normalizedAddress(hostName) == hostAddress { continue }
            return hostName
        }
        return nil
    }

    private static func formatMAC(_ value: Any?) -> String? {
        if let data = value as? Data, data.count == 6 {
            return data.map { String(format: "%02X", $0) }.joined(separator: ":")
        }
        if let bytes = value as? [UInt8], bytes.count == 6 {
            return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
        }
        guard let string = value as? String else { return nil }
        let hex = string.filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        return stride(from: 0, to: 12, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2)
            return String(hex[start..<end]).uppercased()
        }.joined(separator: ":")
    }

    static func probe(host: CompanionHostRecord, appPath: String, launcherPath: String, configPath: String, settings: CompanionSettings) -> CompanionHostRecord {
        var result = host
        let appProbe = runMoonlightList(host.address, appPath: appPath)
        result.updatedAt = Date()
        result.appProbeSucceeded = appProbe.succeeded
        result.isOnline = appProbe.succeeded
        result.applications = appProbe.applications
        result.serviceProbeSucceeded = nil
        result.serviceProbeDetail = appProbe.detail
        if !host.isInternetHost {
            // A transiently missing ARP entry must never erase a MAC already
            // learned from an earlier successful online probe.
            if let macAddress = discoverNeighborMAC(for: host.address) {
                result.wakeMACAddress = macAddress
            }
        }
        guard appProbe.succeeded else { return result }

        let serviceProbe = runServiceCheck(
            host,
            launcherPath: launcherPath,
            configPath: configPath,
            settings: settings
        )
        result.serviceProbeSucceeded = serviceProbe.succeeded
        result.serviceProbeDetail = serviceProbe.detail
        return result
    }

    private static func isPrivateIPv4(_ address: String) -> Bool {
        var rawAddress = in_addr()
        guard inet_pton(AF_INET, address, &rawAddress) == 1 else { return false }
        let value = UInt32(bigEndian: rawAddress.s_addr)
        return (value & 0xFF00_0000) == 0x0A00_0000
            || (value & 0xFFF0_0000) == 0xAC10_0000
            || (value & 0xFFFF_0000) == 0xC0A8_0000
            || (value & 0xFFFF_0000) == 0xA9FE_0000
    }

    private static func discoverNeighborMAC(for host: String) -> String? {
        let addresses = ipv4Addresses(for: host).filter(isPrivateIPv4)
        for attempt in 0..<4 {
            for address in addresses {
                if let mac = neighborMAC(for: address) { return mac }
            }
            if attempt < 3 { usleep(250_000) }
        }
        return nil
    }

    private static func ipv4Addresses(for host: String) -> [String] {
        if isPrivateIPv4(host) { return [host] }
        var hints = addrinfo(
            ai_flags: AI_ADDRCONFIG,
            ai_family: AF_INET,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        for item in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let address = item.pointee.ai_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let socketAddress = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee
            var ipv4 = socketAddress.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let value = String(cString: buffer)
            if !addresses.contains(value) { addresses.append(value) }
        }
        return addresses
    }

    private static func neighborMAC(for address: String) -> String? {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        task.arguments = ["-n", address]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return nil
        }
        guard task.terminationStatus == 0,
              let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8),
              let marker = text.range(of: " at ") else { return nil }
        let candidate = text[marker.upperBound...].split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard let bytes = WakeOnLAN.normalizedMAC(candidate), bytes.count == 6 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    private static func runMoonlightList(_ address: String, appPath: String) -> (succeeded: Bool, applications: [String], detail: String) {
        // Moonlight's log filenames have one-second precision. A list probe
        // launched in the stream process's first second can truncate its log.
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.moonlight-stream.Moonlight" {
            if let launch = app.launchDate {
                let delay = 1.1 - Date().timeIntervalSince(launch)
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            }
        }
        let executable = moonlightExecutable(appPath: appPath)
        let task = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = ["list", address]
        task.standardOutput = stdout
        task.standardError = stderr
        do {
            try task.run()
        } catch {
            return (false, [], error.localizedDescription)
        }
        let timedOut = waitForCompletion(task, timeout: 14)
        let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errorOutput = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let applications = output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let detail = errorOutput
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .last ?? ""
        return (!timedOut && task.terminationStatus == 0, applications, detail)
    }

    private static func runServiceCheck(_ host: CompanionHostRecord, launcherPath: String, configPath: String, settings: CompanionSettings) -> (succeeded: Bool, detail: String) {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [launcherPath, "check-services"]
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = configPath
        environment["MOONLIGHT_COMPANION_TARGET_HOST"] = host.address
        for (key, value) in companionHostEnvironment(host: host, settings: settings) { environment[key] = value }
        task.environment = environment
        do {
            try task.run()
        } catch {
            return (false, error.localizedDescription)
        }
        let timedOut = waitForCompletion(task, timeout: 14)
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let detail = output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .last ?? ""
        return (!timedOut && task.terminationStatus == 0, detail)
    }

    private static func moonlightExecutable(appPath: String) -> String {
        let path = appPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasSuffix(".app") {
            return URL(fileURLWithPath: path).appendingPathComponent("Contents/MacOS/Moonlight").path
        }
        if !path.isEmpty && FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/Applications/Moonlight.app/Contents/MacOS/Moonlight"
    }

    private static func waitForCompletion(_ task: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while task.isRunning && Date() < deadline {
            usleep(100_000)
        }
        if task.isRunning {
            task.terminate()
            task.waitUntilExit()
            return true
        }
        return false
    }

    private static func merge(_ host: CompanionHostRecord, into hosts: inout [CompanionHostRecord]) {
        if let index = hosts.firstIndex(where: { $0.matches(host) }) {
            var updated = hosts[index]
            if !host.name.isEmpty { updated.name = host.name }
            if !host.uuid.isEmpty { updated.uuid = host.uuid }
            if !host.address.isEmpty { updated.address = host.address }
            if !host.wakeMACAddress.isEmpty { updated.wakeMACAddress = host.wakeMACAddress }
            if host.wakeBroadcastAddress != "255.255.255.255" {
                updated.wakeBroadcastAddress = host.wakeBroadcastAddress
            }
            if host.wakePort != 9 { updated.wakePort = host.wakePort }
            hosts[index] = updated
        } else {
            hosts.append(host)
        }
    }

    private static func deduplicate(_ hosts: [CompanionHostRecord]) -> [CompanionHostRecord] {
        var result: [CompanionHostRecord] = []
        for host in hosts {
            merge(host, into: &result)
        }
        return result.sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
    }
}

private enum SystemSSHConfiguration {
    static func matchingTarget(in targets: [String]) -> String? {
        var seen = Set<String>()
        for rawTarget in targets {
            let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = trimmed.split(separator: "@").last.map(String.init) ?? trimmed
            let normalized = CompanionHostRecord.normalizedAddress(target)
            guard !target.isEmpty, seen.insert(normalized).inserted else { continue }
            if hasMatchingHostBlock(for: target) { return target }
        }
        return nil
    }

    private static func hasMatchingHostBlock(for target: String) -> Bool {
        let task = Process()
        let stderr = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        task.arguments = ["-G", "-vvv", "-o", "CanonicalizeHostname=no", "--", target]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = stderr
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return false
        }
        let diagnostics = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard task.terminationStatus == 0 else { return false }
        return diagnostics
            .split(whereSeparator: \.isNewline)
            .contains { applyingOptionsLineHasSpecificMatch(String($0), target: target) }
    }

    private static func applyingOptionsLineHasSpecificMatch(
        _ line: String,
        target: String,
        configurationRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
    ) -> Bool {
        guard let marker = line.range(of: " line "),
              line[marker.upperBound...].contains(": Applying options for "),
              let separator = line[marker.upperBound...].firstIndex(of: ":"),
              let lineNumber = Int(line[marker.upperBound..<separator]) else { return false }

        let configPath = String(line[..<marker.lowerBound]).replacingOccurrences(of: "debug1: ", with: "")
        let rootPath = configurationRoot.standardizedFileURL.path
        guard configPath == rootPath || configPath.hasPrefix(rootPath + "/") else { return false }
        guard let contents = try? String(contentsOfFile: configPath, encoding: .utf8) else { return false }
        let lines = contents.components(separatedBy: .newlines)
        guard lines.indices.contains(lineNumber - 1) else { return false }
        let configLine = lines[lineNumber - 1].trimmingCharacters(in: .whitespacesAndNewlines)
        let directiveParts = configLine.split(whereSeparator: \.isWhitespace).map(String.init)
        guard directiveParts.first?.caseInsensitiveCompare("Host") == .orderedSame else { return false }
        let patterns = directiveParts.dropFirst().prefix { !$0.hasPrefix("#") }
        let host = target.split(separator: "@").last.map(String.init) ?? target
        let positives = patterns.filter { !$0.hasPrefix("!") }
        guard positives.contains(where: { $0 != "*" && wildcard($0, matches: host) }) else { return false }
        return !patterns.contains(where: { $0.hasPrefix("!") && wildcard(String($0.dropFirst()), matches: host) })
    }

    static func selfTest() -> Int32 {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent("MoonlightCompanionSSHProbe-\(UUID().uuidString)", isDirectory: true)
        let config = directory.appendingPathComponent("config")
        let unrelatedConfig = fileManager.temporaryDirectory.appendingPathComponent("MoonlightCompanionSSHProbe-\(UUID().uuidString)")
        defer {
            try? fileManager.removeItem(at: directory)
            try? fileManager.removeItem(at: unrelatedConfig)
        }

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let contents = [
                "Host mibook 192.168.100.100",
                "Host *.example.com !blocked.example.com",
                "Host *"
            ].joined(separator: "\n")
            try contents.write(to: config, atomically: true, encoding: .utf8)
            try contents.write(to: unrelatedConfig, atomically: true, encoding: .utf8)

            func applies(_ path: URL, line: Int, target: String, root: URL) -> Bool {
                applyingOptionsLineHasSpecificMatch(
                    "debug1: \(path.path) line \(line): Applying options for \(target)",
                    target: target,
                    configurationRoot: root
                )
            }
            func expect(_ condition: Bool, _ message: String) throws {
                if !condition {
                    throw NSError(domain: "SystemSSHConfigurationSelfTest", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: message
                    ])
                }
            }

            try expect(applies(config, line: 1, target: "192.168.100.100", root: directory), "alias/address Host rule did not match")
            try expect(applies(config, line: 2, target: "work.example.com", root: directory), "wildcard Host rule did not match")
            try expect(!applies(config, line: 2, target: "blocked.example.com", root: directory), "negated Host pattern was accepted")
            try expect(!applies(config, line: 3, target: "unconfigured-host", root: directory), "global Host * rule was accepted")
            try expect(!applies(unrelatedConfig, line: 1, target: "mibook", root: directory), "SSH config outside ~/.ssh was accepted")
            print("system-ssh-configuration self-test ok")
            return 0
        } catch {
            fputs("system-ssh-configuration self-test failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func wildcard(_ pattern: String, matches value: String) -> Bool {
        var expression = "^"
        for character in pattern {
            switch character {
            case "*": expression += ".*"
            case "?": expression += "."
            default: expression += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        expression += "$"
        guard let regex = try? NSRegularExpression(pattern: expression, options: [.caseInsensitive]) else { return false }
        let range = NSRange(value.startIndex..., in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate {
    private static let transferProgressPrefix = "__MOONLIGHT_COMPANION_PROGRESS__ "
    private static let queuedDropDetailMarker = " Queued drop: "
    private static let cancellableShellWrapper = #"""
set -m
child_pid=
terminate_child() {
  status="${1:-143}"
  if [ -n "${child_pid}" ]; then
    kill -TERM -"${child_pid}" 2>/dev/null || kill -TERM "${child_pid}" 2>/dev/null || true
    wait "${child_pid}" 2>/dev/null || true
  fi
  exit "${status}"
}
trap 'terminate_child 143' TERM
trap 'terminate_child 130' INT
"$@" &
child_pid=$!
wait "${child_pid}"
status=$?
child_pid=
exit "${status}"
"""#

    private var window: NSWindow!
    private var liveLogWindow: NSWindow?
    private var liveLogTextView: NSTextView?
    private var liveLogSearchField: NSSearchField?
    private var liveLogFilterPopup: NSPopUpButton?
    private var commandInputField: NSTextField?
    private var liveLogTimer: Timer?
    private var liveLogOffsets: [URL: UInt64] = [:]
    private var liveLogFileIdentities: [URL: String] = [:]
    private var liveLogLineBuffers: [URL: String] = [:]
    private struct LiveLogEntry {
        let source: String
        let line: String
        let timestampKey: String?
        let sequence: UInt64
    }
    private var liveLogEntries: [LiveLogEntry] = []
    private var liveLogSequence: UInt64 = 0
    private var liveLogLastTimestampBySource: [String: String] = [:]
    private var lastLoggedStatusDetail = ""
    private weak var mainScrollView: NSScrollView?
    private var statusItem: NSStatusItem?
    private var dropStripWindow: NSPanel?
    private var dropOverlayWindow: NSPanel?
    private var statusLabel: NSTextField!
    private var detailLabel: NSTextField!
    private var progressIndicator: NSProgressIndicator!
    private var startButton: NSButton!
    private var isLaunchingMoonlight = false
    private var isCancellingMoonlightLaunch = false
    private var moonlightLogFiles: [Int32: URL] = [:]
    private var stopMoonlightButton: NSButton!
    private var stopButton: NSButton!
    private var serviceStatusButton: NSButton!
    private var windowsSSHTargetLabel: NSTextField!
    private var refreshHostsButton: NSButton!
    private weak var wakeSelectedHostButton: NSButton?
    private weak var wakeSelectedHostHint: NSTextField?
    private var hosts: [CompanionHostRecord] = []
    private var hostPopup: NSPopUpButton?
    private var hostManagerWindow: NSWindow?
    private var hostManagerPopup: NSPopUpButton?
    private var hostEditorFields: [String: NSTextField] = [:]
    private var hostAuthPopup: NSPopUpButton?
    private weak var hostIdentityRow: NSStackView?
    private weak var hostPasswordRow: NSStackView?
    private weak var hostIdentityField: NSTextField?
    private weak var hostChooseIdentityButton: NSButton?
    private var hostPasswordField: NSSecureTextField?
    private weak var hostSavePasswordButton: NSButton?
    private weak var hostClearPasswordButton: NSButton?
    private var hostCredentialStatus: NSTextField?
    private var hostAddressProbeWorkItem: DispatchWorkItem?
    private var hostAddressProbeGeneration = 0
    private var systemSSHConfigurationProbePending = false
    private var systemSSHConfigurationMatchesHost = false
    private var hostInternetCheckbox: NSButton?
    private var wakeMACField: NSTextField?
    private var wakeBroadcastField: NSTextField?
    private var wakePortField: NSTextField?
    private var editingHostAddress: String?
    private var isRefreshingHosts = false
    private var dropStripButton: NSButton!
    private var dropOverlayButton: NSButton!
    private var testTransferButton: NSButton!
    private var openMacReceiveButton: NSButton!
    private var revealMacReceiveButton: NSButton!
    private var copyMacReceiveButton: NSButton!
    private var openWindowsReceiveButton: NSButton!
    private var revealWindowsReceiveButton: NSButton!
    private var copyWindowsReceiveButton: NSButton!
    private var cancelTransferButton: NSButton!
    private var output = Data()
    private var transferProgressLineBuffer = ""
    private var testTransferLineBuffer = ""
    private var queuedFileDrops: [QueuedFileDrop] = []
    private var promisedFileDropSessions: [PromisedFileDropSession] = []
    private var latestMacReceiveURLs: [URL] = []
    private var latestMacReceiveTotalCount = 0
    private var pendingLatestMacReceiveURLs: [URL] = []
    private var pendingLatestMacReceiveTotalCount = 0
    private var latestWindowsReceiveID = ""
    private var latestWindowsReceiveSummary = ""
    private var latestWindowsReceivePaths: [String] = []
    private var pendingLatestWindowsReceiveSummary = ""
    private var pendingLatestWindowsReceivePathCount = 0
    private var pendingMacFileClipboardFailureDetail = ""
    private var pendingWindowsFileClipboardFailureDetail = ""
    private var process: Process?
    private var transferProcess: Process? {
        didSet {
            updateCancelTransferButtonState()
        }
    }
    private var cancelledTransferProcessIDs = Set<Int32>()
    private var isBusy = false
    private enum MoonlightConnection: Equatable {
        case stopped
        case streamingHost(String)
        case unknownHost
    }

    private var moonlightMonitorTimer: Timer?
    private var moonlightStopProcess: Process?
    private var moonlightConnection: MoonlightConnection?
    private var moonlightFullscreenState: Bool?
    private var moonlightGameMouseModeActive = false
    private var clientCursorHidden = false
    private var hiddenCursorDisplays: [CGDirectDisplayID] = []
    private var lastMouseModeLogMessage: String?
    private var lastMouseModeLogAt = Date.distantPast
    private var automaticServiceCheckProcess: Process?
    private var automaticServiceProcess: Process?
    private var windowsAgentRefreshProcess: Process?
    private var dropOverlayTimer: Timer?
    private var latestMacReceiveTimer: Timer?
    private var latestWindowsReceiveTimer: Timer?
    private var macFileClipboardFailureTimer: Timer?
    private var windowsFileClipboardFailureTimer: Timer?
    private var latestMacReceiveStateSignature = ""
    private var latestWindowsReceiveStateSignature = ""
    private var macFileClipboardFailureStateSignature = ""
    private var windowsFileClipboardFailureStateSignature = ""
    private var dropOverlayManuallyShown = false
    private var dropOverlayMouseDownLocation: NSPoint?
    private var dropOverlayDragPasteboardChangeCount: Int?
    private var dropOverlayLastIdlePasteboardChangeCount: Int?
    private let suppressWindowOnLaunch = AppDelegate.shouldSuppressWindowOnLaunch()
    private var dropOverlayMouseDownFrontmostName = ""
    private var dropOverlayMouseDownAt = Date.distantPast
    private var dropOverlayDragCaptured = false
    private var dropOverlayLastFileDragAt = Date.distantPast
    private let stalePromisedDropAge: TimeInterval = 6 * 60 * 60
    private let dropOverlayRefreshInterval: TimeInterval = 0.04
    private let dropOverlayFileDragGraceInterval: TimeInterval = 0.45
    private var settings = CompanionSettings(values: [:])
    private var resourceURL: URL!

    private var companionLogDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Moonlight Companion", isDirectory: true)
    }
    private var commandServer: CompanionCommandServer?

    private var textFields: [String: NSTextField] = [:]
    private var popups: [String: NSPopUpButton] = [:]
    private var popupValues: [String: [String]] = [:]
    private var checks: [String: NSButton] = [:]
    private var languagePopup: NSPopUpButton?

    private struct QueuedFileDrop {
        let urls: [URL]
        let source: FileDropSource
        let cleanupURLs: [URL]
    }

    private final class PromisedFileDropSession {
        let destination: URL
        let operationQueue: OperationQueue
        var cancelled = false

        init(destination: URL, operationQueue: OperationQueue) {
            self.destination = destination
            self.operationQueue = operationQueue
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let resourceURL = Bundle.main.resourceURL else {
            buildWindow()
            fail("Missing app resources.")
            return
        }
        self.resourceURL = resourceURL
        settings = SettingsFile.load(resourceURL: resourceURL)
        activeUILanguage = resolvedUILanguage(settings["MOONLIGHT_COMPANION_LANGUAGE"])
        migrateCompanionLogs()
        applyDockVisibility()
        updateLoginItem()
        hosts = MoonlightHostDiscovery.candidateHosts(configuredAddress: settings["MOONLIGHT_HOST"])
        cleanupStalePromisedDropDirectories()
        buildWindow()
        startCommandServer()
        updateStatusItem()
        refreshMoonlightHosts(showStatus: false)
        startMoonlightMonitor()
        startLatestWindowsReceiveMonitor()
        updateDropOverlayMonitor()
        startLatestMacReceiveMonitor()
        startMacFileClipboardFailureMonitor()
        startWindowsFileClipboardFailureMonitor()
    }

    private func startCommandServer() {
        let server = CompanionCommandServer { [weak self] arguments in
            guard let self else { return "error: Companion is unavailable" }
            if Thread.isMainThread {
                return self.executeCommand(arguments)
            }
            var result = "error: command dispatch failed"
            DispatchQueue.main.sync {
                result = self.executeCommand(arguments)
            }
            return result
        }
        commandServer = server
        server.start()
    }

    private func executeCommand(_ arguments: [String]) -> String {
        guard let rawCommand = arguments.first?.lowercased() else {
            return commandHelp()
        }
        let command = rawCommand == "help" || rawCommand == "-h" || rawCommand == "--help" ? "help" : rawCommand
        switch command {
        case "help":
            return commandHelp()
        case "status":
            let connection = currentMoonlightConnection()
            let state: String
            if isLaunchingMoonlight {
                state = "moonlight: connecting"
            } else {
                switch connection {
                case .stopped: state = "moonlight: stopped"
                case .streamingHost(let host): state = "moonlight: streaming " + host
                case .unknownHost: state = "moonlight: idle"
                }
            }
            return [state, "selected-host: \(settings["MOONLIGHT_HOST"])"].joined(separator: "\n")
        case "start", "start-moonlight":
            guard !isBusy, !isLaunchingMoonlight else { return "error: Companion is busy" }
            if let address = arguments.dropFirst().first, !address.isEmpty {
                _ = selectHost(address: address)
                if textFields["MOONLIGHT_HOST"]?.stringValue != address {
                    settings["MOONLIGHT_HOST"] = address
                    textFields["MOONLIGHT_HOST"]?.stringValue = address
                    updateWindowsSSHTargetLabel(address)
                }
            }
            startMoonlight()
            return "starting moonlight"
        case "stop", "stop-moonlight":
            stopMoonlight()
            return "stopping moonlight"
        case "start-services", "services-start":
            let target = selectedHostAddress() ?? settings["MOONLIGHT_HOST"]
            startAutomaticServicesIfNeeded(targetHost: target)
            return "starting services"
        case "stop-services", "services-stop":
            stopServices()
            return "stopping services"
        case "check-services", "service-status", "services":
            checkServiceStatus()
            return "checking services"
        case "hosts", "list-hosts":
            return hosts.isEmpty ? "no hosts" : hosts.map { "\($0.address)\t\($0.displayTitle)" }.joined(separator: "\n")
        case "host":
            return executeHostCommand(Array(arguments.dropFirst()))
        case "wake", "wake-on-lan":
            guard let address = arguments.dropFirst().first ?? selectedHostAddress() else {
                return "error: select a host or pass a host address"
            }
            let macOverride = arguments.count > 2 ? arguments[2] : nil
            return wakeHost(address: address, macAddress: macOverride)
        case "refresh-hosts", "discover-hosts":
            refreshMoonlightHosts(showStatus: false)
            return "refreshing hosts"
        case "show", "show-window":
            showMainWindow(activate: true)
            return "window shown"
        case "hide", "hide-window":
            window?.orderOut(nil)
            return "window hidden"
        case "logs", "open-logs":
            openLogs()
            return "logs opened"
        case "open-log-directory":
            openLogDirectory()
            return "log directory opened"
        case "test-transfer":
            testFileTransfer()
            return "starting file transfer test"
        case "send-file", "send-files":
            let paths = arguments.dropFirst().map { URL(fileURLWithPath: expandedUserPath($0)) }
            guard !paths.isEmpty else { return "error: missing file path" }
            sendFilesToWindows(paths, source: .companion)
            return "sending \(paths.count) file(s)"
        case "cancel-transfer":
            cancelTransferOperation()
            return "cancelling transfer"
        case "toggle-drop-overlay":
            toggleMoonlightDropOverlay()
            return "toggled drop overlay"
        case "toggle-drop-strip":
            toggleMoonlightDropStrip()
            return "toggled drop strip"
        case "open-mac-folder":
            openMacReceiveFolder()
            return "opening Mac receive folder"
        case "reveal-mac":
            revealLatestMacReceive()
            return "revealing latest Mac receive"
        case "copy-mac":
            copyLatestMacReceive()
            return "copying latest Mac receive"
        case "open-windows-folder":
            openWindowsReceiveFolder()
            return "opening Windows receive folder"
        case "reveal-windows":
            revealLatestWindowsReceive()
            return "revealing latest Windows receive"
        case "copy-windows":
            copyLatestWindowsReceive()
            return "copying latest Windows receive"
        case "permissions":
            openAccessibilitySettings()
            return "opening Accessibility settings"
        case "manage-hosts":
            showHostManager()
            return "host manager opened"
        case "config":
            return executeConfigCommand(Array(arguments.dropFirst()))
        case "quit", "exit":
            quit()
            return "quitting"
        default:
            return "error: unknown command '\(rawCommand)'\n\(commandHelp())"
        }
    }

    private func executeConfigCommand(_ arguments: [String]) -> String {
        guard let operation = arguments.first?.lowercased() else {
            return "usage: config get <KEY> | config set <KEY> <VALUE>"
        }
        switch operation {
        case "get":
            guard let key = arguments.dropFirst().first else { return "error: missing key" }
            return settings.values[key] ?? ""
        case "set":
            guard arguments.count >= 3 else { return "error: missing key or value" }
            let key = arguments[1]
            guard CompanionSettings.orderedKeys.contains(key) else { return "error: unknown setting \(key)" }
            settings[key] = arguments.dropFirst(2).joined(separator: " ")
            do {
                try SettingsFile.save(settings)
                return "saved \(key)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        default:
            return "usage: config get <KEY> | config set <KEY> <VALUE>"
        }
    }

    private func executeHostCommand(_ arguments: [String]) -> String {
        guard let operation = arguments.first?.lowercased() else {
            return "usage: host list | host select ADDRESS | host add NAME ADDRESS [internet] | host delete ADDRESS"
        }
        switch operation {
        case "list":
            return hosts.isEmpty ? "no hosts" : hosts.map { "\($0.address)\t\($0.displayTitle)" }.joined(separator: "\n")
        case "select":
            guard let address = arguments.dropFirst().first, selectHost(address: address) else {
                return "error: host not found"
            }
            return "selected \(address)"
        case "add":
            guard arguments.count >= 3 else {
                return "usage: host add NAME ADDRESS [internet]"
            }
            let name = arguments[1]
            let address = arguments[2]
            let internet = arguments.dropFirst(3).contains { $0.lowercased() == "internet" }
            let record = CompanionHostRecord(name: name, uuid: "", address: address, isInternetHost: internet)
            hosts.append(record)
            do {
                try MoonlightHostDiscovery.saveHosts(hosts)
                rebuildHostPopup()
                rebuildStatusMenu()
                return "added \(address)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        case "delete", "remove":
            guard let address = arguments.dropFirst().first else { return "error: missing address" }
            let oldCount = hosts.count
            hosts.removeAll { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(address) }
            guard hosts.count != oldCount else { return "error: host not found" }
            do {
                try MoonlightHostDiscovery.saveHosts(hosts)
                rebuildHostPopup()
                rebuildStatusMenu()
                return "deleted \(address)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        default:
            return "usage: host list | host select ADDRESS | host add NAME ADDRESS [internet] | host delete ADDRESS"
        }
    }

    private func commandHelp() -> String {
        [
            "Moonlight Companion CLI",
            "status | start [HOST] | stop",
            "wake [HOST] [MAC]",
            "start-services | stop-services | check-services",
            "hosts | host list/select/add/delete | refresh-hosts | show | hide",
            "logs | open-log-directory",
            "test-transfer | send-files PATH... | cancel-transfer",
            "toggle-drop-overlay | toggle-drop-strip",
            "open-mac-folder | reveal-mac | copy-mac",
            "open-windows-folder | reveal-windows | copy-windows",
            "permissions | manage-hosts",
            "config get KEY | config set KEY VALUE",
            "quit"
        ].joined(separator: "\n")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow(activate: true)
        }
        return true
    }

    private func isCurrentProcessFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    private func startMoonlightMonitor() {
        refreshMoonlightStatus(initial: true)
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshMoonlightStatus(initial: false)
        }
        moonlightMonitorTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func moonlightApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { application in
            application.bundleIdentifier == "com.moonlight-stream.Moonlight" ||
                application.localizedName == "Moonlight"
        }
    }

    private func moonlightLogProbe(for application: NSRunningApplication) -> MoonlightStreamProbe? {
        let pid = application.processIdentifier
        if moonlightLogFiles[pid] == nil {
            moonlightLogFiles[pid] = MoonlightLogFile.forProcess(pid)
        }
        guard let logURL = moonlightLogFiles[pid],
              let data = try? Data(contentsOf: logURL),
              let log = String(data: data, encoding: .utf8) else {
            return nil
        }
        return MoonlightStreamProbe.parse(log: log)
    }

    private func requestedMoonlightTarget(for application: NSRunningApplication) -> String? {
        // After the log has proved that a stream exists, preserve the CLI's
        // hostname and optional custom port when selecting Companion services.
        // Arguments alone must never establish the streaming state.
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-p", String(application.processIdentifier), "-o", "command="]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        let arguments = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard let index = arguments.firstIndex(of: "stream"), arguments.index(after: index) < arguments.endIndex else { return nil }
        return String(arguments[arguments.index(after: index)])
    }

    private func normalizedHost(_ value: String) -> String {
        value
            .trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\n\r"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
    }

    private func currentMoonlightConnection() -> MoonlightConnection {
        let applications = moonlightApplications()
        let runningPIDs = Set(applications.map(\.processIdentifier))
        moonlightLogFiles = moonlightLogFiles.filter { runningPIDs.contains($0.key) }
        guard !applications.isEmpty else {
            return .stopped
        }
        for application in applications {
            if let probe = moonlightLogProbe(for: application),
               probe.isStreaming,
               let targetHost = probe.host {
                return .streamingHost(requestedMoonlightTarget(for: application) ?? targetHost)
            }
        }
        return .unknownHost
    }

    private func isConfiguredMoonlightHost(_ host: String) -> Bool {
        let configuredHost = normalizedHost(settings["MOONLIGHT_HOST"])
        return !configuredHost.isEmpty && normalizedHost(host) == configuredHost
    }

    private func streamingHost(from connection: MoonlightConnection) -> String? {
        if case .streamingHost(let host) = connection {
            return host
        }
        return nil
    }

    private func moonlightWindowIsFullscreen() -> Bool? {
        guard let application = moonlightApplications().first else { return nil }

        let accessibilityApp = AXUIElementCreateApplication(application.processIdentifier)
        var windowsValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(accessibilityApp, kAXWindowsAttribute as CFString, &windowsValue) == .success,
           let windows = windowsValue as? [AXUIElement] {
            for window in windows {
                var fullScreenValue: CFTypeRef?
                if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fullScreenValue) == .success,
                   let isFullscreen = fullScreenValue as? Bool {
                    return isFullscreen
                }
            }
        }

        guard let windowInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let screenFrames = NSScreen.screens.map(\.frame)
        guard !screenFrames.isEmpty else { return nil }
        let processID = application.processIdentifier

        for info in windowInfo {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == processID,
                  (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  let boundsValue = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsValue) else {
                continue
            }

            if screenFrames.contains(where: { screen in
                let covered = bounds.intersection(screen)
                return covered.width >= screen.width * 0.97 &&
                    covered.height >= screen.height * 0.97
            }) {
                return true
            }
        }
        return false
    }

    private func sendMoonlightGameMouseShortcut() -> Bool {
        guard moonlightIsFrontmost() else { return false }
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "printf 'toggle-game-mouse\\n' | /usr/bin/nc -w 2 127.0.0.1 47322"]
        task.standardOutput = output
        task.standardError = Pipe()
        do {
            try task.run()
            let response = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            task.waitUntilExit()
            guard task.terminationStatus == 0, response == "ok" else {
                appendMouseModeLog("Keyboard helper rejected Control+Option+Shift+M (\(response ?? "no response")).")
                return false
            }
            appendMouseModeLog("Sent Control+Option+Shift+M through the keyboard helper.")
            return true
        } catch {
            appendMouseModeLog("Cannot contact keyboard helper: \(error.localizedDescription)")
            return false
        }
    }

    private func appendMouseModeLog(_ message: String) {
        let now = Date()
        if lastMouseModeLogMessage == message, now.timeIntervalSince(lastMouseModeLogAt) < 30 {
            return
        }
        lastMouseModeLogMessage = message
        lastMouseModeLogAt = now
        let logURL = companionLogDirectory.appendingPathComponent("moonlight-companion-launch.log")
        try? FileManager.default.createDirectory(at: companionLogDirectory, withIntermediateDirectories: true)
        let timestamp = ISO8601DateFormatter().string(from: now)
        let line = "\(timestamp) mouse-mode: \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logURL.path),
           let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }

    private func appendAppLog(_ category: String, _ message: String) {
        let logURL = companionLogDirectory.appendingPathComponent("moonlight-companion-events.log")
        let formatter = ISO8601DateFormatter()
        let line = "\(formatter.string(from: Date())) [\(category)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        do {
            try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: logURL.path), let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: logURL, options: .atomic)
            }
        } catch {
            // The UI must continue to work if the optional event log cannot be written.
        }
    }

    private func refreshMoonlightFullscreenMouseMode() {
        guard settings.bool("MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN") else {
            if moonlightGameMouseModeActive && moonlightIsFrontmost() && sendMoonlightGameMouseShortcut() {
                moonlightGameMouseModeActive = false
            }
            moonlightFullscreenState = nil
            restoreClientCursor()
            return
        }

        guard case .streamingHost = currentMoonlightConnection() else {
            if moonlightFullscreenState != nil || moonlightGameMouseModeActive || clientCursorHidden {
                appendMouseModeLog("Stream ended; restoring client cursor.")
            }
            moonlightFullscreenState = nil
            moonlightGameMouseModeActive = false
            restoreClientCursor()
            return
        }
        guard let isFullscreen = moonlightWindowIsFullscreen() else {
            appendMouseModeLog("Could not determine Moonlight fullscreen state.")
            return
        }
        if moonlightFullscreenState != isFullscreen {
            appendMouseModeLog("Moonlight fullscreen state changed to \(isFullscreen ? "on" : "off").")
        }
        moonlightFullscreenState = isFullscreen

        guard moonlightIsFrontmost() else {
            restoreClientCursor()
            return
        }

        if isFullscreen {
            hideClientCursor()
            if !moonlightGameMouseModeActive && sendMoonlightGameMouseShortcut() {
                moonlightGameMouseModeActive = true
            }
        } else {
            restoreClientCursor()
            if moonlightGameMouseModeActive && sendMoonlightGameMouseShortcut() {
                moonlightGameMouseModeActive = false
            }
        }
    }

    private func hideClientCursor() {
        guard !clientCursorHidden else { return }
        NSCursor.hide()
        for screen in NSScreen.screens {
            guard let displayNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = CGDirectDisplayID(displayNumber.uint32Value)
            if CGDisplayHideCursor(displayID) == .success {
                hiddenCursorDisplays.append(displayID)
            }
        }
        clientCursorHidden = true
        appendMouseModeLog("Hid the macOS client cursor using AppKit and CoreGraphics.")
    }

    private func restoreClientCursor() {
        guard clientCursorHidden else { return }
        for displayID in hiddenCursorDisplays {
            CGDisplayShowCursor(displayID)
        }
        hiddenCursorDisplays.removeAll()
        NSCursor.unhide()
        clientCursorHidden = false
        appendMouseModeLog("Restored the macOS client cursor.")
    }

    private func refreshMoonlightStatus(initial: Bool) {
        let current = currentMoonlightConnection()
        refreshMoonlightFullscreenMouseMode()
        updateMoonlightActionButtons(current)
        if case .streamingHost(let connectedHost) = current {
            if CompanionHostRecord.normalizedAddress(settings["MOONLIGHT_LAST_HOST"]) != CompanionHostRecord.normalizedAddress(connectedHost) {
                settings["MOONLIGHT_LAST_HOST"] = connectedHost
                try? SettingsFile.save(settings)
                rebuildStatusMenu()
            }
        }
        guard let previous = moonlightConnection else {
            moonlightConnection = current
            rebuildStatusMenu()
            updateMoonlightStatusDisplay(current, initial: initial)
            if case .streamingHost(let host) = current {
                refreshMoonlightHosts(showStatus: false)
                startAutomaticServicesIfNeeded(targetHost: host)
            }
            return
        }

        guard previous != current else { return }
        moonlightConnection = current
        rebuildStatusMenu()
        updateMoonlightStatusDisplay(current, initial: false)

        switch current {
        case .streamingHost(let currentHost):
            refreshMoonlightHosts(showStatus: false)
            if case .streamingHost(let previousHost) = previous,
               normalizedHost(previousHost) == normalizedHost(currentHost) {
                return
            }
            cancelAutomaticServiceCheck()
            if streamingHost(from: previous) != nil {
                stopAutomaticServices()
            } else {
                startAutomaticServicesIfNeeded(targetHost: currentHost)
            }
        case .stopped, .unknownHost:
            cancelAutomaticServiceCheck()
            if streamingHost(from: previous) != nil {
                stopAutomaticServices()
            }
        }
    }

    private func updateMoonlightStatusDisplay(_ connection: MoonlightConnection, initial: Bool) {
        updateMoonlightActionButtons(connection)
        guard !isBusy, transferProcess == nil else { return }
        switch connection {
        case .streamingHost(let host):
            updateWindowsSSHTargetLabel(host)
            if isConfiguredMoonlightHost(host) {
                statusLabel.stringValue = uiText("Moonlight Streaming")
                detailLabel.stringValue = uiText("Moonlight is streaming to configured host: \(host)")
            } else {
                statusLabel.stringValue = uiText("Moonlight Streaming")
                detailLabel.stringValue = uiText("Moonlight is connected to another host: \(host). Checking auxiliary service conditions.")
            }
        case .unknownHost:
            updateWindowsSSHTargetLabel(selectedHostAddress())
            statusLabel.stringValue = uiText("Moonlight Not Streaming")
            detailLabel.stringValue = moonlightApplications().isEmpty
                ? uiText("Moonlight is not streaming.")
                : uiText("Moonlight is open but not streaming.")
        case .stopped:
            updateWindowsSSHTargetLabel(selectedHostAddress())
            statusLabel.stringValue = uiText("Moonlight Not Streaming")
            detailLabel.stringValue = uiText("Moonlight is not streaming.")
        }
    }

    private func updateMoonlightActionButtons(_ connection: MoonlightConnection? = nil) {
        if isLaunchingMoonlight {
            startButton?.isEnabled = false
            stopMoonlightButton?.isEnabled = !isCancellingMoonlightLaunch
            return
        }
        guard !isBusy, moonlightStopProcess == nil else {
            startButton?.isEnabled = false
            stopMoonlightButton?.isEnabled = false
            return
        }
        let current = connection ?? moonlightConnection ?? .stopped
        switch current {
        case .streamingHost:
            startButton?.isEnabled = false
            stopMoonlightButton?.isEnabled = true
        case .stopped, .unknownHost:
            startButton?.isEnabled = true
            stopMoonlightButton?.isEnabled = false
        }
    }

    private func startAutomaticServicesIfNeeded(targetHost: String) {
        guard process == nil,
              automaticServiceCheckProcess == nil,
              automaticServiceProcess == nil else { return }
        guard case .streamingHost(let currentHost) = currentMoonlightConnection(),
              normalizedHost(currentHost) == normalizedHost(targetHost) else { return }

        let launcherURL = resourceURL.appendingPathComponent("mac/moonlight-companion-launch.sh")
        runAutomaticServiceCheck(launcherURL: launcherURL, targetHost: targetHost)
    }

    private func cancelAutomaticServiceCheck() {
        guard let task = automaticServiceCheckProcess else { return }
        task.terminate()
        automaticServiceCheckProcess = nil
    }

    private func runAutomaticServiceCheck(launcherURL: URL, targetHost: String) {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [launcherURL.path, "check-services"]
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        environment["MOONLIGHT_COMPANION_TARGET_HOST"] = targetHost
        if let host = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(targetHost) }) {
            applyHostEnvironment(host, to: &environment)
        } else {
            environment["WINDOWS_SSH_HOST_OVERRIDE"] = targetHost
        }
        task.environment = environment
        task.terminationHandler = { [weak self] task in
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.automaticServiceCheckProcess === task else { return }
                self.automaticServiceCheckProcess = nil
                guard task.terminationStatus == 0,
                      case .streamingHost(let currentHost) = self.currentMoonlightConnection(),
                      self.normalizedHost(currentHost) == self.normalizedHost(targetHost) else {
                    if !output.isEmpty && !self.isBusy {
                        self.detailLabel.stringValue = uiText(output)
                    }
                    return
                }
                self.startAutomaticServices(targetHost: targetHost)
            }
        }
        do {
            try task.run()
            automaticServiceCheckProcess = task
        } catch {
            automaticServiceCheckProcess = nil
            if !isBusy {
                detailLabel.stringValue = uiText("Could not start automatic services: \(error.localizedDescription)")
            }
        }
    }

    private func startAutomaticServices(targetHost: String) {
        let launcherURL = resourceURL.appendingPathComponent("mac/moonlight-companion-launch.sh")
        runAutomaticServiceCommand(
            arguments: [launcherURL.path, "start-services"],
            startsServices: true,
            targetHost: targetHost
        )
    }

    private func stopAutomaticServices() {
        guard automaticServiceProcess == nil else { return }
        let stopURL = resourceURL.appendingPathComponent("mac/stop-moonlight-clipboard-sync.sh")
        runAutomaticServiceCommand(arguments: [stopURL.path], startsServices: false, targetHost: nil)
    }

    private func runAutomaticServiceCommand(arguments: [String], startsServices: Bool, targetHost: String?) {
        guard automaticServiceProcess == nil else { return }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = arguments
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        if let targetHost {
            environment["MOONLIGHT_COMPANION_TARGET_HOST"] = targetHost
            if let host = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(targetHost) }) {
                applyHostEnvironment(host, to: &environment)
            } else {
                environment["WINDOWS_SSH_HOST_OVERRIDE"] = targetHost
            }
        }
        task.environment = environment
        task.terminationHandler = { [weak self] task in
            _ = pipe.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                guard let self else { return }
                self.automaticServiceProcess = nil
                if startsServices {
                    switch self.currentMoonlightConnection() {
                    case .stopped, .unknownHost:
                        self.stopAutomaticServices()
                    case .streamingHost(let currentHost):
                        if let targetHost,
                           self.normalizedHost(currentHost) != self.normalizedHost(targetHost) {
                            self.stopAutomaticServices()
                        }
                    }
                } else if case .streamingHost(let currentHost) = self.currentMoonlightConnection() {
                    self.startAutomaticServicesIfNeeded(targetHost: currentHost)
                }
            }
        }
        do {
            try task.run()
            automaticServiceProcess = task
        } catch {
            automaticServiceProcess = nil
            if !startsServices {
                detailLabel.stringValue = uiText("Could not stop automatic services: \(error.localizedDescription)")
            }
        }
    }

    private func applyHostEnvironment(_ host: CompanionHostRecord, to environment: inout [String: String]) {
        for (key, value) in companionHostEnvironment(host: host, settings: settings) {
            environment[key] = value
        }
        if host.sshAuthMethod == "password" {
            environment["SSH_ASKPASS"] = resourceURL.appendingPathComponent("mac/ssh-keychain-askpass.sh").path
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["DISPLAY"] = environment["DISPLAY"] ?? ":0"
        }
    }

    private func applySelectedHostEnvironment(to environment: inout [String: String]) {
        guard let address = selectedHostAddress(),
              let host = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(address) }) else { return }
        applyHostEnvironment(host, to: &environment)
    }

    private func buildWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Moonlight Companion"
        window.contentMinSize = NSSize(width: 900, height: 540)
        window.isReleasedWhenClosed = false
        window.center()

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = content

        let header = NSTextField(labelWithString: "Moonlight Companion")
        header.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        header.translatesAutoresizingMaskIntoConstraints = false

        statusLabel = NSTextField(labelWithString: uiText("Ready"))
        statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel = NSTextField(labelWithString: SettingsFile.userURL.path)
        detailLabel.font = NSFont.systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        progressIndicator = NSProgressIndicator()
        progressIndicator.style = .spinning
        progressIndicator.controlSize = .regular
        progressIndicator.isHidden = true
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false

        let form = CompanionFormStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 14
        form.translatesAutoresizingMaskIntoConstraints = false

        form.addArrangedSubview(sectionTitle("Connection"))
        let sshControls = NSStackView()
        sshControls.orientation = .horizontal
        sshControls.alignment = .centerY
        sshControls.spacing = 8
        sshControls.addArrangedSubview(text("WINDOWS_SSH", width: 300, flexible: true))
        windowsSSHTargetLabel = NSTextField(labelWithString: "")
        windowsSSHTargetLabel.font = NSFont.systemFont(ofSize: 11)
        windowsSSHTargetLabel.textColor = .secondaryLabelColor
        windowsSSHTargetLabel.lineBreakMode = .byWordWrapping
        windowsSSHTargetLabel.maximumNumberOfLines = 0
        windowsSSHTargetLabel.preferredMaxLayoutWidth = 300
        windowsSSHTargetLabel.translatesAutoresizingMaskIntoConstraints = false
        windowsSSHTargetLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        windowsSSHTargetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sshControls.addArrangedSubview(windowsSSHTargetLabel)
        form.addArrangedSubview(row("Windows SSH", sshControls, fillsWidth: true))
        let hostControls = NSStackView()
        hostControls.orientation = .horizontal
        hostControls.alignment = .centerY
        hostControls.spacing = 8
        let hostSelector = NSPopUpButton()
        hostSelector.target = self
        hostSelector.action = #selector(hostSelectionChanged)
        hostSelector.translatesAutoresizingMaskIntoConstraints = false
        hostSelector.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostSelector.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostSelector.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        hostSelector.cell?.lineBreakMode = .byTruncatingMiddle
        hostPopup = hostSelector
        popups["MOONLIGHT_HOST"] = hostSelector
        hostControls.addArrangedSubview(hostSelector)
        refreshHostsButton = NSButton(title: uiText("Refresh Hosts"), target: self, action: #selector(refreshHostsAction))
        refreshHostsButton.translatesAutoresizingMaskIntoConstraints = false
        hostControls.addArrangedSubview(refreshHostsButton)
        let manageHostsButton = NSButton(title: uiText("Manage Hosts"), target: self, action: #selector(showHostManager))
        manageHostsButton.translatesAutoresizingMaskIntoConstraints = false
        for button in [refreshHostsButton!, manageHostsButton] {
            button.font = NSFont.systemFont(ofSize: 12)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        hostControls.addArrangedSubview(manageHostsButton)
        form.addArrangedSubview(row("Moonlight Host", hostControls, fillsWidth: true))
        form.addArrangedSubview(row("Wake Host", makeWakeControls(), fillsWidth: true))
        rebuildHostPopup()
        form.addArrangedSubview(row("Stream App", text("MOONLIGHT_STREAM_APP")))
        form.addArrangedSubview(row("Moonlight App", text("MOONLIGHT_APP", flexible: true), fillsWidth: true))

        form.addArrangedSubview(sectionTitle("Stream"))
        form.addArrangedSubview(row("Resolution", text("MOONLIGHT_RESOLUTION")))
        form.addArrangedSubview(row("FPS", text("MOONLIGHT_FPS", width: 96)))
        form.addArrangedSubview(row("Bitrate (Mbps)", text("MOONLIGHT_BITRATE", width: 120)))
        form.addArrangedSubview(row("Display Mode", popup("MOONLIGHT_DISPLAY_MODE", items: ["windowed", "fullscreen", "borderless"])))
        form.addArrangedSubview(row("Launch Display", popup("MOONLIGHT_DISPLAY_INDEX", options: displayOptions())))
        form.addArrangedSubview(row("Video Codec", popup("MOONLIGHT_VIDEO_CODEC", items: ["HEVC", "H264", "AV1"])))
        form.addArrangedSubview(check("MOONLIGHT_HDR", title: "HDR"))
        form.addArrangedSubview(check("MOONLIGHT_AUDIO_ON_HOST", title: "Play audio on host"))
        form.addArrangedSubview(row("System Keys", popup("MOONLIGHT_CAPTURE_SYSTEM_KEYS", items: ["always", "fullscreen", "never"])))

        form.addArrangedSubview(sectionTitle("Controls"))
        let languageSelector = popup("MOONLIGHT_COMPANION_LANGUAGE", options: [
            ("system", uiText("System language")),
            ("zh-Hans", uiText("Simplified Chinese")),
            ("zh-Hant", uiText("Traditional Chinese")),
            ("ja", uiText("Japanese")),
            ("ko", uiText("Korean")),
            ("en", uiText("English"))
        ])
        languageSelector.target = self
        languageSelector.action = #selector(languageSelectionChanged)
        languagePopup = languageSelector
        form.addArrangedSubview(row("Language", languageSelector))
        form.addArrangedSubview(check("MOONLIGHT_ABSOLUTE_MOUSE", title: "Absolute mouse"))
        form.addArrangedSubview(check("MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN", title: "Automatically use game mouse mode in fullscreen"))
        form.addArrangedSubview(check("MOONLIGHT_QUIT_EXISTING", title: "Quit existing Moonlight before launch"))
        form.addArrangedSubview(check("MOONLIGHT_COMPANION_SHOW_WINDOW_ON_LAUNCH", title: "Show Companion window on launch"))
        form.addArrangedSubview(check("MOONLIGHT_COMPANION_START_AT_LOGIN", title: "Start Companion at login"))
        form.addArrangedSubview(check("MOONLIGHT_COMPANION_START_HIDDEN", title: "Start Companion hidden"))
        form.addArrangedSubview(check("MOONLIGHT_COMPANION_SHOW_DOCK_ICON", title: "Show Dock icon"))
        form.addArrangedSubview(check("MOONLIGHT_COMPANION_SHOW_STATUS_ITEM", title: "Show menu bar icon"))
        form.addArrangedSubview(check("MOONLIGHT_COMPANION_ACTIVATE_ON_LAUNCH", title: "Bring Companion window forward on launch"))
        form.addArrangedSubview(check("MOONLIGHT_ACTIVATE_ON_LAUNCH", title: "Bring Moonlight forward after launch"))
        form.addArrangedSubview(check("MOONLIGHT_CAPSLOCK_HANGUL", title: "Caps Lock toggles Windows Han/Eng"))
        form.addArrangedSubview(check("MOONLIGHT_SHORTCUT_REMAP", title: "Map Command shortcuts to Windows Control shortcuts"))
        form.addArrangedSubview(check("MOONLIGHT_CLIPBOARD_TCP", title: "Use TCP clipboard channels"))
        form.addArrangedSubview(row("Helper Timeout", text("MOONLIGHT_CLIPBOARD_HELPER_TIMEOUT_SECONDS", width: 96)))
        form.addArrangedSubview(row("TCP I/O Timeout", text("MOONLIGHT_CLIPBOARD_TCP_IO_TIMEOUT_MS", width: 96)))

        form.addArrangedSubview(sectionTitle("Transfer"))
        form.addArrangedSubview(row("Mac Receive Dir", text("MOONLIGHT_TRANSFER_MAC_DIR", width: 520, flexible: true), fillsWidth: true))
        form.addArrangedSubview(row("Windows Receive Dir", text("MOONLIGHT_TRANSFER_WINDOWS_DIR", width: 520, flexible: true), fillsWidth: true))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_DROP_OVERLAY", title: "Use Moonlight window as file drop target"))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_OVERSIZE_DIRECT", title: "Send oversized drops directly to Windows receive folder"))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_SCREEN_DROP_AUTO_PASTE", title: "Paste after Moonlight window or strip drops"))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_ACTIVATE_MOONLIGHT_FOR_PASTE", title: "Bring Moonlight forward before auto-paste"))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_AUTO_PASTE", title: "Paste after Companion fallback drops"))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_NOTIFY", title: "Notify on file transfers"))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_REVEAL_MAC_DIR", title: "Reveal received Mac files in Finder"))
        form.addArrangedSubview(check("MOONLIGHT_TRANSFER_REVEAL_WINDOWS_DIR", title: "Reveal sent Windows files in Explorer"))
        let dropView = FileDropView(source: .companion)
        dropView.delegate = self
        form.addArrangedSubview(row("Companion Drop", dropView))
        dropOverlayButton = NSButton(title: uiText("Show Moonlight Drop Overlay"), target: self, action: #selector(toggleMoonlightDropOverlay))
        dropOverlayButton.translatesAutoresizingMaskIntoConstraints = false
        dropStripButton = NSButton(title: uiText("Show Moonlight Drop Strip"), target: self, action: #selector(toggleMoonlightDropStrip))
        dropStripButton.translatesAutoresizingMaskIntoConstraints = false
        testTransferButton = NSButton(title: uiText("Test File Transfer"), target: self, action: #selector(testFileTransfer))
        testTransferButton.translatesAutoresizingMaskIntoConstraints = false
        openMacReceiveButton = NSButton(title: uiText("Open Mac Folder"), target: self, action: #selector(openMacReceiveFolder))
        openMacReceiveButton.translatesAutoresizingMaskIntoConstraints = false
        revealMacReceiveButton = NSButton(title: uiText("Reveal Last Mac Receive"), target: self, action: #selector(revealLatestMacReceive))
        revealMacReceiveButton.translatesAutoresizingMaskIntoConstraints = false
        revealMacReceiveButton.isEnabled = false
        copyMacReceiveButton = NSButton(title: uiText("Copy Last Mac Receive"), target: self, action: #selector(copyLatestMacReceive))
        copyMacReceiveButton.translatesAutoresizingMaskIntoConstraints = false
        copyMacReceiveButton.isEnabled = false
        openWindowsReceiveButton = NSButton(title: uiText("Open Windows Folder"), target: self, action: #selector(openWindowsReceiveFolder))
        openWindowsReceiveButton.translatesAutoresizingMaskIntoConstraints = false
        revealWindowsReceiveButton = NSButton(title: uiText("Reveal Last Windows Receive"), target: self, action: #selector(revealLatestWindowsReceive))
        revealWindowsReceiveButton.translatesAutoresizingMaskIntoConstraints = false
        revealWindowsReceiveButton.isEnabled = false
        copyWindowsReceiveButton = NSButton(title: uiText("Copy Last Windows Receive"), target: self, action: #selector(copyLatestWindowsReceive))
        copyWindowsReceiveButton.translatesAutoresizingMaskIntoConstraints = false
        copyWindowsReceiveButton.isEnabled = false
        cancelTransferButton = NSButton(title: uiText("Cancel"), target: self, action: #selector(cancelTransferOperation))
        cancelTransferButton.translatesAutoresizingMaskIntoConstraints = false
        cancelTransferButton.isEnabled = false
        let transferDropButtons = CompanionActionRows([dropOverlayButton, dropStripButton, testTransferButton, cancelTransferButton])
        form.addArrangedSubview(row("Drop Actions", transferDropButtons, fillsWidth: true))
        let transferMacFolderButtons = CompanionActionRows([openMacReceiveButton, revealMacReceiveButton, copyMacReceiveButton])
        form.addArrangedSubview(row("Mac Folders", transferMacFolderButtons, fillsWidth: true))
        let transferWindowsFolderButtons = CompanionActionRows([openWindowsReceiveButton, revealWindowsReceiveButton, copyWindowsReceiveButton])
        form.addArrangedSubview(row("Windows Folders", transferWindowsFolderButtons, fillsWidth: true))

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        constrainFormRows(form)
        scrollView.documentView = form
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            form.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            form.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor, constant: -4)
        ])
        mainScrollView = scrollView

        startButton = NSButton(title: uiText("Start Moonlight"), target: self, action: #selector(startMoonlight))
        startButton.keyEquivalent = "\r"
        startButton.translatesAutoresizingMaskIntoConstraints = false

        stopMoonlightButton = NSButton(title: uiText("Stop Moonlight"), target: self, action: #selector(stopMoonlight))
        stopMoonlightButton.translatesAutoresizingMaskIntoConstraints = false

        stopButton = NSButton(title: uiText("Stop Services"), target: self, action: #selector(stopServices))
        stopButton.translatesAutoresizingMaskIntoConstraints = false

        serviceStatusButton = NSButton(title: uiText("Status"), target: self, action: #selector(checkServiceStatus))
        serviceStatusButton.translatesAutoresizingMaskIntoConstraints = false

        let logsButton = NSButton(title: uiText("Logs"), target: self, action: #selector(openLogs))
        logsButton.translatesAutoresizingMaskIntoConstraints = false

        let permissionsButton = NSButton(title: uiText("Permissions"), target: self, action: #selector(openAccessibilitySettings))
        permissionsButton.translatesAutoresizingMaskIntoConstraints = false

        let quitButton = NSButton(title: uiText("Quit"), target: self, action: #selector(quit))
        quitButton.translatesAutoresizingMaskIntoConstraints = false
        for button in [startButton!, stopMoonlightButton!, stopButton!, serviceStatusButton!, logsButton, permissionsButton, quitButton] {
            button.font = NSFont.systemFont(ofSize: 12)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        content.addSubview(header)
        content.addSubview(statusLabel)
        content.addSubview(detailLabel)
        content.addSubview(progressIndicator)
        content.addSubview(scrollView)
        content.addSubview(startButton)
        content.addSubview(stopMoonlightButton)
        content.addSubview(stopButton)
        content.addSubview(serviceStatusButton)
        content.addSubview(permissionsButton)
        content.addSubview(logsButton)
        content.addSubview(quitButton)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),

            progressIndicator.leadingAnchor.constraint(equalTo: header.trailingAnchor, constant: 12),
            progressIndicator.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            progressIndicator.widthAnchor.constraint(equalToConstant: 18),
            progressIndicator.heightAnchor.constraint(equalToConstant: 18),

            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            detailLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            detailLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            detailLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),

            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            scrollView.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 18),
            scrollView.bottomAnchor.constraint(equalTo: startButton.topAnchor, constant: -18),

            startButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            startButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -22),

            stopMoonlightButton.leadingAnchor.constraint(equalTo: startButton.trailingAnchor, constant: 10),
            stopMoonlightButton.centerYAnchor.constraint(equalTo: startButton.centerYAnchor),

            stopButton.leadingAnchor.constraint(equalTo: stopMoonlightButton.trailingAnchor, constant: 10),
            stopButton.centerYAnchor.constraint(equalTo: startButton.centerYAnchor),
            stopButton.trailingAnchor.constraint(lessThanOrEqualTo: serviceStatusButton.leadingAnchor, constant: -10),

            serviceStatusButton.leadingAnchor.constraint(equalTo: stopButton.trailingAnchor, constant: 10),
            serviceStatusButton.centerYAnchor.constraint(equalTo: startButton.centerYAnchor),
            serviceStatusButton.trailingAnchor.constraint(lessThanOrEqualTo: permissionsButton.leadingAnchor, constant: -16),

            quitButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            quitButton.centerYAnchor.constraint(equalTo: startButton.centerYAnchor),

            logsButton.trailingAnchor.constraint(equalTo: quitButton.leadingAnchor, constant: -10),
            logsButton.centerYAnchor.constraint(equalTo: startButton.centerYAnchor),

            permissionsButton.trailingAnchor.constraint(equalTo: logsButton.leadingAnchor, constant: -10),
            permissionsButton.centerYAnchor.constraint(equalTo: startButton.centerYAnchor)
        ])

        self.window = window
        applyDockVisibility()
        let shouldShowWindowOnLaunch = settings.bool("MOONLIGHT_COMPANION_SHOW_WINDOW_ON_LAUNCH") ||
            settings.bool("MOONLIGHT_COMPANION_ACTIVATE_ON_LAUNCH")
        let startedAtLogin = CommandLine.arguments.contains("--login-launch")
        let startHidden = startedAtLogin && settings.bool("MOONLIGHT_COMPANION_START_HIDDEN")
        if !suppressWindowOnLaunch && !startHidden && shouldShowWindowOnLaunch {
            showMainWindow(activate: settings.bool("MOONLIGHT_COMPANION_ACTIVATE_ON_LAUNCH"))
        }
    }

    private static func shouldSuppressWindowOnLaunch() -> Bool {
        let launchArguments = Set(CommandLine.arguments.dropFirst())
        if launchArguments.contains("--background") ||
            launchArguments.contains("--quiet-launch") ||
            launchArguments.contains("--no-window") {
            return true
        }
        return boolEnvironment("MOONLIGHT_COMPANION_SUPPRESS_WINDOW_ON_LAUNCH")
    }

    private static func boolEnvironment(_ key: String) -> Bool {
        switch ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "y", "yes", "true", "on":
            return true
        default:
            return false
        }
    }

    private func showMainWindow(activate: Bool) {
        guard let window else { return }
        if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderFront(nil)
        }
        scrollMainViewToTop()
        DispatchQueue.main.async { [weak self] in
            self?.scrollMainViewToTop()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.scrollMainViewToTop()
        }
    }

    private func scrollMainViewToTop() {
        guard let scrollView = mainScrollView else { return }
        scrollView.layoutSubtreeIfNeeded()
        let clipView = scrollView.contentView
        let documentView = scrollView.documentView
        let topY: CGFloat
        if let documentView, documentView.isFlipped {
            topY = documentView.bounds.minY
        } else if let documentView {
            topY = max(documentView.bounds.minY, documentView.bounds.maxY - clipView.bounds.height)
        } else {
            topY = 0
        }
        clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: topY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func applyDockVisibility() {
        let showDockIcon = settings.bool("MOONLIGHT_COMPANION_SHOW_DOCK_ICON")
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
    }

    @objc private func languageSelectionChanged() {
        _ = saveSettings()
    }

    @objc private func settingsControlChanged() {
        _ = saveSettings()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if let key = hostEditorFields.first(where: { $0.value === field })?.key {
            if key == "address" || key == "sshAddress" {
                scheduleHostAddressProbe(delay: 0)
            }
            return
        }
        guard textFields.values.contains(where: { $0 === field }) else { return }
        _ = saveSettings()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              let key = hostEditorFields.first(where: { $0.value === field })?.key,
              key == "address" || key == "sshAddress" else { return }
        scheduleHostAddressProbe()
    }

    private func rebuildLocalizedInterface() {
        let restoreMainWindow = window?.isVisible ?? false
        hostManagerWindow?.close()
        hostManagerWindow = nil
        hostManagerPopup = nil
        hostEditorFields.removeAll()
        hostAuthPopup = nil
        hostIdentityRow = nil
        hostPasswordRow = nil
        hostPasswordField = nil
        hostCredentialStatus = nil
        hostInternetCheckbox = nil
        editingHostAddress = nil
        hostAddressProbeWorkItem?.cancel()
        hostAddressProbeWorkItem = nil
        hostAddressProbeGeneration += 1
        systemSSHConfigurationProbePending = false
        systemSSHConfigurationMatchesHost = false

        window?.close()
        textFields.removeAll()
        popups.removeAll()
        popupValues.removeAll()
        checks.removeAll()
        languagePopup = nil
        buildWindow()
        updateStatusItem()
        if restoreMainWindow {
            showMainWindow(activate: true)
        }
    }

    private func updateStatusItem() {
        let shouldShow = settings.bool("MOONLIGHT_COMPANION_SHOW_STATUS_ITEM")
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = item.button {
                let image = NSImage(systemSymbolName: "moon.stars.fill", accessibilityDescription: "Moonlight Companion")
                image?.isTemplate = true
                button.image = image
                button.toolTip = "Moonlight Companion"
            }
            statusItem = item
        }
        rebuildStatusMenu()
        statusItem?.isVisible = shouldShow
    }

    private func rebuildStatusMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        menu.addItem(menuItem("Show Companion", action: #selector(showCompanionFromStatusItem)))

        let isStreaming = {
            if case .streamingHost = (moonlightConnection ?? currentMoonlightConnection()) { return true }
            return false
        }()
        if isStreaming {
            menu.addItem(menuItem("Stop Moonlight", action: #selector(stopMoonlight)))
        } else {
            let lastAddress = settings["MOONLIGHT_LAST_HOST"].trimmingCharacters(in: .whitespacesAndNewlines)
            if lastAddress.isEmpty {
                let item = menuItem("Last", action: #selector(startMoonlightFromStatusItem(_:)))
                item.isEnabled = false
                menu.addItem(item)
            } else {
                let lastHost = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(lastAddress) })
                let title = lastHostMenuTitle(lastHost)
                let item = menuItem(title, action: #selector(startMoonlightFromStatusItem(_:)))
                item.representedObject = lastHost?.address ?? lastAddress
                item.isEnabled = !isBusy
                menu.addItem(item)
            }
        }

        let hostMenuItem = NSMenuItem(title: uiText("Start Moonlight"), action: nil, keyEquivalent: "")
        let hostMenu = NSMenu()
        if hosts.isEmpty {
            hostMenu.addItem(withTitle: uiText("No Moonlight hosts found"), action: nil, keyEquivalent: "")
        } else {
            for host in hosts {
                let item = NSMenuItem(title: host.displayTitle, action: #selector(startMoonlightFromStatusItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = host.address
                item.toolTip = host.servicePortSummary
                item.isEnabled = !isBusy
                hostMenu.addItem(item)
            }
        }
        hostMenuItem.submenu = hostMenu
        menu.addItem(hostMenuItem)
        let wakeMenuItem = NSMenuItem(title: uiText("Wake on LAN"), action: nil, keyEquivalent: "")
        let wakeMenu = NSMenu()
        for host in hosts where host.isOnline == false && !host.wakeMACAddress.isEmpty {
            let item = NSMenuItem(title: host.displayTitle, action: #selector(wakeHostFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = host.address
            wakeMenu.addItem(item)
        }
        if wakeMenu.items.isEmpty {
            let item = NSMenuItem(title: uiText("No offline hosts available for Wake-on-LAN"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            wakeMenu.addItem(item)
        }
        wakeMenuItem.submenu = wakeMenu
        menu.addItem(wakeMenuItem)
        menu.addItem(.separator())
        menu.addItem(menuItem("Refresh Hosts", action: #selector(refreshHostsAction)))
        menu.addItem(menuItem("Manage Hosts", action: #selector(showHostManager)))
        menu.addItem(.separator())
        menu.addItem(menuItem("Check Services", action: #selector(checkServiceStatus)))
        menu.addItem(menuItem("Stop Services", action: #selector(stopServices)))
        menu.addItem(.separator())
        menu.addItem(menuItem("Quit", action: #selector(quit)))
        statusItem.menu = menu
    }

    private func lastHostMenuTitle(_ host: CompanionHostRecord?) -> String {
        guard let host else {
            return "\(uiText("Last")): \(uiText("LAN"))"
        }

        let name = host.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = host.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedName = name.lowercased()
        let duplicateName = !normalizedName.isEmpty && hosts.filter {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedName
        }.count > 1

        let location: String
        if host.isInternetHost {
            location = [name, address].filter { !$0.isEmpty }.joined(separator: " · ")
        } else {
            var parts = [uiText("LAN")]
            if !name.isEmpty { parts.append(name) }
            if name.isEmpty || duplicateName, !address.isEmpty { parts.append(address) }
            location = parts.joined(separator: " · ")
        }

        let serviceSuffix = host.serviceProbeSucceeded == false
            ? " · \(uiText("Companion unavailable"))"
            : ""
        return "\(uiText("Last")): \(location)\(serviceSuffix)"
    }

    private func menuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: uiText(title), action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func showCompanionFromStatusItem() {
        showMainWindow(activate: true)
    }

    @objc private func startMoonlightFromStatusItem(_ sender: NSMenuItem) {
        guard !isBusy, !isLaunchingMoonlight else { return }
        guard let address = sender.representedObject as? String else { return }
        if !selectHost(address: address) {
            settings["MOONLIGHT_HOST"] = address
            textFields["MOONLIGHT_HOST"]?.stringValue = address
            updateWindowsSSHTargetLabel(address)
        }
        startMoonlight()
    }

    @objc private func wakeHostFromMenu(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        _ = wakeHost(address: address)
    }

    private func updateLoginItem() {
        let fileManager = FileManager.default
        let enabled = settings.bool("MOONLIGHT_COMPANION_START_AT_LOGIN")
        let url = SettingsFile.loginAgentURL
        if enabled {
            let executable = Bundle.main.executableURL?.path ?? ""
            let plist: [String: Any] = [
                "Label": "com.lunamana.moonlight-companion",
                "ProgramArguments": [executable, "--login-launch"],
                "RunAtLoad": true,
                "ProcessType": "Interactive",
                "LimitLoadToSessionType": "Aqua"
            ]
            do {
                try writeLoginAgentIfChanged(plist, to: url)
                let domain = "gui/\(getuid())"
                if !launchctl(arguments: ["print", "\(domain)/com.lunamana.moonlight-companion"]) {
                    _ = launchctl(arguments: ["bootstrap", domain, url.path])
                }
            } catch {
                detailLabel?.stringValue = uiText("Could not configure login startup: \(error.localizedDescription)")
            }
        } else {
            if !CommandLine.arguments.contains("--login-launch") {
                _ = launchctl(arguments: ["bootout", "gui/\(getuid())/com.lunamana.moonlight-companion"])
            }
            try? fileManager.removeItem(at: url)
        }
    }

    private func launchctl(arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func sectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: uiText(title))
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func constrainFormRows(_ form: NSStackView) {
        for view in form.arrangedSubviews {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
    }

    private func row(_ title: String, _ control: NSView, fillsWidth: Bool = false) -> NSStackView {
        let label = NSTextField(wrappingLabelWithString: uiText(title))
        label.font = NSFont.systemFont(ofSize: 12)
        label.alignment = .right
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = 210
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 210).isActive = true

        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [label, control])
        if !fillsWidth {
            let spacer = NSView()
            spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            stack.addArrangedSubview(spacer)
        }
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func makeWakeControls() -> NSView {
        let button = NSButton(title: uiText("Wake on LAN"), target: self, action: #selector(wakeSelectedHost))
        button.translatesAutoresizingMaskIntoConstraints = false
        wakeSelectedHostButton = button

        let hint = NSTextField(labelWithString: "")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.maximumNumberOfLines = 0
        hint.lineBreakMode = .byWordWrapping
        hint.preferredMaxLayoutWidth = 360
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.toolTip = ""
        wakeSelectedHostHint = hint

        let controls = NSStackView(views: [button, hint])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 10
        controls.translatesAutoresizingMaskIntoConstraints = false
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return controls
    }

    private func text(_ key: String, width: CGFloat = 360, flexible: Bool = false) -> NSTextField {
        let value: String
        if key == "MOONLIGHT_BITRATE", let kbps = Double(settings[key]) {
            value = Self.formatMbps(kbps / 1000)
        } else {
            value = settings[key]
        }
        let field = NSTextField(string: value)
        field.translatesAutoresizingMaskIntoConstraints = false
        if flexible {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: min(width, 220)).isActive = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        } else {
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        field.delegate = self
        textFields[key] = field
        return field
    }

    private static func formatMbps(_ value: Double) -> String {
        var formatted = String(format: "%.3f", value)
        while formatted.contains("."), formatted.last == "0" { formatted.removeLast() }
        if formatted.last == "." { formatted.removeLast() }
        return formatted
    }

    private func popup(_ key: String, items: [String]) -> NSPopUpButton {
        popup(key, options: items.map { ($0, uiText($0)) })
    }

    private func popup(_ key: String, options: [(String, String)]) -> NSPopUpButton {
        let popup = NSPopUpButton()
        let titles = options.map { $0.1 }
        let values = options.map { $0.0 }
        popup.addItems(withTitles: titles)
        popupValues[key] = values
        if let index = values.firstIndex(of: settings[key]) {
            popup.selectItem(at: index)
        } else {
            popup.selectItem(at: 0)
        }
        popup.translatesAutoresizingMaskIntoConstraints = false
        popup.widthAnchor.constraint(equalToConstant: 220).isActive = true
        popup.target = self
        popup.action = #selector(settingsControlChanged)
        popups[key] = popup
        return popup
    }

    private func displayOptions() -> [(String, String)] {
        var result: [(String, String)] = [("default", uiText("Default Display"))]
        for (index, screen) in NSScreen.screens.enumerated() {
            let frame = screen.frame
            let name = screen.localizedName
            result.append(("\(index)", "\(index + 1). \(name) (\(Int(frame.width))x\(Int(frame.height)))"))
        }
        return result
    }

    private func rebuildHostPopup() {
        guard let popup = hostPopup else { return }
        let selectedAddress = settings["MOONLIGHT_HOST"].trimmingCharacters(in: .whitespacesAndNewlines)
        popup.removeAllItems()

        var values = hosts.map { $0.address }
        if hosts.isEmpty {
            let fallback = selectedAddress.isEmpty ? uiText("No Moonlight hosts found") : selectedAddress
            popup.addItem(withTitle: fallback)
            values = [selectedAddress]
        } else {
            popup.addItems(withTitles: hosts.map(compactHostTitle))
        }
        popupValues["MOONLIGHT_HOST"] = values
        if let index = values.firstIndex(where: { CompanionHostRecord.normalizedAddress($0) == CompanionHostRecord.normalizedAddress(selectedAddress) }) {
            popup.selectItem(at: index)
        } else {
            popup.selectItem(at: 0)
        }
        popup.toolTip = hosts.first(where: {
            CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(popupValues["MOONLIGHT_HOST"]?[popup.indexOfSelectedItem] ?? "")
        }).map { "\($0.displayTitle)\n\($0.serviceProbeDetail)\n\($0.servicePortSummary)" }
        updateWakeButtonState()
        rebuildStatusMenu()
    }

    private func compactHostTitle(_ host: CompanionHostRecord) -> String {
        host.displayTitle
            .replacingOccurrences(of: uiText("Available for Companion services"), with: uiText("Companion available"))
            .replacingOccurrences(of: uiText("Unavailable for Companion services"), with: uiText("Companion unavailable"))
    }

    private func mergeHost(_ host: CompanionHostRecord, into hosts: inout [CompanionHostRecord]) {
        if let index = hosts.firstIndex(where: { $0.matches(host) }) {
            var updated = host
            if updated.wakeMACAddress.isEmpty {
                updated.wakeMACAddress = hosts[index].wakeMACAddress
            }
            if updated.wakeBroadcastAddress == "255.255.255.255",
               hosts[index].wakeBroadcastAddress != "255.255.255.255" {
                updated.wakeBroadcastAddress = hosts[index].wakeBroadcastAddress
            }
            if updated.wakePort == 9, hosts[index].wakePort != 9 {
                updated.wakePort = hosts[index].wakePort
            }
            hosts[index] = updated
        } else {
            hosts.append(host)
        }
    }

    private func refreshMoonlightHosts(showStatus: Bool) {
        guard !isRefreshingHosts, !isLaunchingMoonlight else { return }
        isRefreshingHosts = true
        refreshHostsButton?.isEnabled = false
        if showStatus {
            statusLabel.stringValue = uiText("Starting")
            detailLabel.stringValue = uiText("Discovering Moonlight hosts...")
        }

        let configuredAddress = selectedHostAddress() ?? settings["MOONLIGHT_HOST"]
        let candidates = MoonlightHostDiscovery.candidateHosts(configuredAddress: configuredAddress)
        let appPath = settings["MOONLIGHT_APP"]
        let launcherPath = resourceURL.appendingPathComponent("mac/moonlight-companion-launch.sh").path
        let configPath = SettingsFile.userURL.path

        // Persist candidates before the potentially slow application and
        // service probes finish, so newly detected hosts are immediately
        // available in Host Management.
        let candidateList = candidates.sorted {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
        hosts = candidateList
        rebuildHostPopup()
        reloadHostManagerList(selectAddress: selectedHostAddress())
        do {
            try MoonlightHostDiscovery.saveHosts(candidateList)
        } catch {
            appendAppLog("error", "Could not save detected host candidates: \(error.localizedDescription)")
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var probed: [CompanionHostRecord] = []
            for candidate in candidates {
                probed.append(MoonlightHostDiscovery.probe(
                    host: candidate,
                    appPath: appPath,
                    launcherPath: launcherPath,
                    configPath: configPath,
                    settings: self?.settings ?? CompanionSettings(values: [:])
                ))
            }

            let saved = MoonlightHostDiscovery.loadSavedHosts()
            var merged = saved
            for host in probed {
                self?.mergeHost(host, into: &merged)
            }
            let sorted = merged.sorted {
                $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
            }
            do {
                try MoonlightHostDiscovery.saveHosts(sorted)
                self?.appendAppLog("hosts", "Saved \(sorted.count) discovered or configured hosts.")
            } catch {
                self?.appendAppLog("error", "Could not save discovered hosts: \(error.localizedDescription)")
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.hosts = sorted
                self.rebuildHostPopup()
                self.reloadHostManagerList(selectAddress: self.selectedHostAddress())
                self.refreshSelectedHostMACFieldIfEmpty()
                self.refreshSelectedHostNameFieldIfEmpty()
                self.isRefreshingHosts = false
                self.refreshHostsButton?.isEnabled = !self.isBusy
                let available = sorted.filter { $0.appProbeSucceeded && $0.serviceProbeSucceeded == true }.count
                let unavailable = sorted.filter { $0.appProbeSucceeded && $0.serviceProbeSucceeded == false }.count
                self.updateMoonlightStatusDisplay(self.currentMoonlightConnection(), initial: false)
                if showStatus {
                    self.detailLabel.stringValue = uiText("Host list refreshed") + ": \(sorted.count) · \(available) / \(unavailable)"
                }
            }
        }
    }

    @objc private func refreshHostsAction() {
        refreshMoonlightHosts(showStatus: true)
    }

    private func selectedHostAddress() -> String? {
        guard let popup = hostPopup,
              let values = popupValues["MOONLIGHT_HOST"],
              popup.indexOfSelectedItem >= 0,
              popup.indexOfSelectedItem < values.count else {
            return nil
        }
        let value = values[popup.indexOfSelectedItem].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func updateWindowsSSHTargetLabel(_ address: String?) {
        guard let windowsSSHTargetLabel else { return }
        let alias = textFields["WINDOWS_SSH"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? settings["WINDOWS_SSH"]
        let target = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if target.isEmpty {
            windowsSSHTargetLabel.stringValue = "\(uiText("Current target")): \(uiText("Waiting for Moonlight target"))"
        } else if alias.isEmpty || CompanionHostRecord.normalizedAddress(alias) == CompanionHostRecord.normalizedAddress(target) {
            windowsSSHTargetLabel.stringValue = "\(uiText("Current target")): \(target)"
        } else {
            windowsSSHTargetLabel.stringValue = "\(uiText("Current target")): \(alias) → \(target)"
        }
    }

    @objc private func hostSelectionChanged() {
        let address = selectedHostAddress()
        let current = currentMoonlightConnection()
        updateWindowsSSHTargetLabel(streamingHost(from: current) ?? address)
        detailLabel.stringValue = address ?? uiText("Waiting for Moonlight target")
        _ = saveSettings()
        updateWakeButtonState()
    }

    private func updateWakeButtonState() {
        let selectedAddress = selectedHostAddress() ?? settings["MOONLIGHT_HOST"]
        let selectedHost = hosts.first {
            CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(selectedAddress)
        }
        let message: String
        let enabled: Bool
        if selectedHost == nil || selectedAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            enabled = false
            message = "Select a host to enable Wake-on-LAN."
        } else if selectedHost?.isOnline == nil {
            enabled = false
            message = "Host status unknown; refresh hosts first."
        } else if selectedHost?.isOnline == true {
            enabled = false
            message = "Host is online; Wake-on-LAN is disabled."
        } else if selectedHost?.wakeMACAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            enabled = false
            message = "Configure a host MAC address before sending Wake-on-LAN."
        } else {
            enabled = true
            message = "Host is offline; Wake-on-LAN is available."
        }
        wakeSelectedHostButton?.isEnabled = enabled
        wakeSelectedHostHint?.stringValue = uiText(message)
        wakeSelectedHostHint?.toolTip = uiText(message)
    }

    private func selectHost(address: String) -> Bool {
        guard let popup = hostPopup,
              let values = popupValues["MOONLIGHT_HOST"],
              let index = values.firstIndex(where: { CompanionHostRecord.normalizedAddress($0) == CompanionHostRecord.normalizedAddress(address) }) else {
            return false
        }
        popup.selectItem(at: index)
        hostSelectionChanged()
        return true
    }

    @objc private func wakeSelectedHost() {
        guard let address = selectedHostAddress() else {
            detailLabel.stringValue = "Select a host first."
            return
        }
        _ = wakeHost(address: address)
    }

    private func wakeHost(address: String, macAddress overrideMAC: String? = nil) -> String {
        guard let host = hosts.first(where: {
            CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(address)
        }) else {
            return "error: host not found: \(address)"
        }
        guard let isOnline = host.isOnline else {
            let message = "Host status unknown; refresh hosts first."
            detailLabel?.stringValue = uiText(message)
            return "error: \(message)"
        }
        guard !isOnline else {
            let message = "Host is online; Wake-on-LAN is disabled."
            detailLabel?.stringValue = uiText(message)
            return "error: \(message)"
        }
        let macAddress = overrideMAC ?? host.wakeMACAddress
        guard !macAddress.isEmpty else {
            let message = "Configure a host MAC address before sending Wake-on-LAN."
            detailLabel?.stringValue = uiText(message)
            return "error: \(message)"
        }
        if let error = WakeOnLAN.send(
            macAddress: macAddress,
            broadcastAddress: host.wakeBroadcastAddress,
            port: host.wakePort
        ) {
            detailLabel?.stringValue = uiText("Wake-on-LAN failed: \(error)")
            return "error: \(error)"
        }
        detailLabel?.stringValue = uiText("Wake packet sent to \(host.name.isEmpty ? host.address : host.name).")
        return "wake packet sent to \(host.address) via \(host.wakeBroadcastAddress):\(host.wakePort)"
    }

    @objc private func showHostManager() {
        syncHostRecordsForManagement()
        if let hostManagerWindow {
            hostManagerWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = uiText("Host Management")
        panel.contentMinSize = NSSize(width: 900, height: 540)
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.delegate = self

        let root = CompanionFormStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false

        let selectorRow = NSStackView()
        selectorRow.orientation = .horizontal
        selectorRow.alignment = .centerY
        selectorRow.spacing = 8
        let selector = NSPopUpButton()
        selector.target = self
        selector.action = #selector(hostManagerSelectionChanged)
        selector.translatesAutoresizingMaskIntoConstraints = false
        selector.setContentHuggingPriority(.defaultLow, for: .horizontal)
        selector.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        selector.cell?.lineBreakMode = .byTruncatingMiddle
        selector.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        hostManagerPopup = selector
        selectorRow.addArrangedSubview(selector)
        let refresh = NSButton(title: uiText("Refresh Hosts"), target: self, action: #selector(refreshHostsAction))
        refresh.setContentCompressionResistancePriority(.required, for: .horizontal)
        selectorRow.addArrangedSubview(refresh)
        for (title, action) in [("Add", #selector(addManagedHost)), ("Delete", #selector(deleteManagedHost))] {
            let button = NSButton(title: uiText(title), target: self, action: action)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            selectorRow.addArrangedSubview(button)
        }
        root.addArrangedSubview(selectorRow)

        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 9
        for (key, title) in [
            ("name", "Host Name"), ("address", "Stream Address"), ("sshAddress", "SSH Address"),
            ("sshUser", "SSH User"), ("sshPort", "SSH Port")
        ] {
            let field = NSTextField(string: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.delegate = self
            hostEditorFields[key] = field
            form.addArrangedSubview(row(title, field, fillsWidth: true))
        }
        let authPopup = NSPopUpButton()
        authPopup.addItems(withTitles: [uiText("SSH Configuration / Agent"), uiText("SSH Identity File"), uiText("SSH Password")])
        authPopup.target = self
        authPopup.action = #selector(hostAuthenticationChanged)
        hostAuthPopup = authPopup
        form.addArrangedSubview(row("SSH Authentication", authPopup))

        let identityField = NSTextField(string: "")
        identityField.translatesAutoresizingMaskIntoConstraints = false
        identityField.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        identityField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        identityField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostEditorFields["sshIdentityFile"] = identityField
        hostIdentityField = identityField
        let chooseIdentity = NSButton(title: uiText("Choose SSH Identity"), target: self, action: #selector(chooseSSHIdentityFile))
        chooseIdentity.font = NSFont.systemFont(ofSize: 12)
        chooseIdentity.setContentCompressionResistancePriority(.required, for: .horizontal)
        hostChooseIdentityButton = chooseIdentity
        let identityRow = NSStackView(views: [identityField, chooseIdentity])
        identityRow.orientation = .horizontal
        identityRow.alignment = .centerY
        identityRow.spacing = 6
        let identityFormRow = row("SSH Identity File", identityRow, fillsWidth: true)
        hostIdentityRow = identityFormRow
        form.addArrangedSubview(identityFormRow)

        let passwordField = NSSecureTextField(string: "")
        passwordField.translatesAutoresizingMaskIntoConstraints = false
        passwordField.widthAnchor.constraint(greaterThanOrEqualToConstant: 250).isActive = true
        passwordField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        passwordField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostPasswordField = passwordField
        let credentialActions = NSStackView()
        credentialActions.orientation = .horizontal
        credentialActions.spacing = 6
        let savePassword = NSButton(title: uiText("Save"), target: self, action: #selector(saveSSHPassword))
        let clearPassword = NSButton(title: uiText("Clear Saved Password"), target: self, action: #selector(clearSSHPassword))
        for button in [savePassword, clearPassword] {
            button.font = NSFont.systemFont(ofSize: 12)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        hostSavePasswordButton = savePassword
        hostClearPasswordButton = clearPassword
        credentialActions.addArrangedSubview(savePassword)
        credentialActions.addArrangedSubview(clearPassword)
        let credentialRow = NSStackView(views: [passwordField, credentialActions])
        credentialRow.orientation = .horizontal
        credentialRow.alignment = .centerY
        credentialRow.spacing = 6
        let passwordFormRow = row("SSH Password", credentialRow, fillsWidth: true)
        hostPasswordRow = passwordFormRow
        form.addArrangedSubview(passwordFormRow)
        let credentialStatus = NSTextField(wrappingLabelWithString: uiText("Password is stored in the macOS Keychain."))
        credentialStatus.font = NSFont.systemFont(ofSize: 11)
        credentialStatus.textColor = .secondaryLabelColor
        credentialStatus.maximumNumberOfLines = 0
        credentialStatus.lineBreakMode = .byWordWrapping
        credentialStatus.preferredMaxLayoutWidth = 760
        hostCredentialStatus = credentialStatus
        form.addArrangedSubview(row("", credentialStatus, fillsWidth: true))

        for (key, title) in [
            ("moonlightPorts", "Moonlight Ports"), ("capslockPort", "Caps Lock Port"),
            ("clipboardMacToWindowsPort", "Clipboard Mac to Windows Port"),
            ("clipboardWindowsToMacPort", "Clipboard Windows to Mac Port"),
            ("wakeMACAddress", "MAC Address"), ("wakeBroadcastAddress", "Broadcast Address"),
            ("wakePort", "Wake Port")
        ] {
            let field = NSTextField(string: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            if key == "moonlightPorts" {
                field.isEditable = false
                field.isSelectable = true
                field.textColor = .secondaryLabelColor
                field.toolTip = uiText("Moonlight protocol ports are fixed and shown for forwarding reference only.")
            }
            hostEditorFields[key] = field
            form.addArrangedSubview(row(title, field, fillsWidth: true))
        }
        hostInternetCheckbox = NSButton(checkboxWithTitle: uiText("Internet host"), target: nil, action: nil)
        hostInternetCheckbox?.state = .on
        form.addArrangedSubview(row("", hostInternetCheckbox!))
        root.addArrangedSubview(form)

        let note = NSTextField(wrappingLabelWithString: uiText("Moonlight ports must also be forwarded on the router to Sunshine. The Moonlight client uses its own protocol ports; Companion stores this list as a per-host forwarding reference."))
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.maximumNumberOfLines = 0
        note.preferredMaxLayoutWidth = 780
        root.addArrangedSubview(note)

        let actions = NSStackView()
        actions.orientation = .horizontal
        actions.spacing = 8
        let edit = NSButton(title: uiText("Edit"), target: self, action: #selector(editManagedHost))
        let save = NSButton(title: uiText("Save Host"), target: self, action: #selector(saveManagedHost))
        let close = NSButton(title: uiText("Close"), target: self, action: #selector(closeHostManager))
        actions.addArrangedSubview(edit)
        actions.addArrangedSubview(save)
        actions.addArrangedSubview(close)
        actions.translatesAutoresizingMaskIntoConstraints = false
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        constrainFormRows(form)
        constrainFormRows(root)
        scrollView.documentView = root
        panel.contentView?.addSubview(scrollView)
        panel.contentView?.addSubview(actions)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor, constant: 20),
            scrollView.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor, constant: -20),
            scrollView.topAnchor.constraint(equalTo: panel.contentView!.topAnchor, constant: 18),
            scrollView.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -12),
            root.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            root.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            root.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor, constant: -4),
            actions.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor, constant: 20),
            actions.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor, constant: -18)
        ])
        hostManagerWindow = panel
        reloadHostManagerList(selectAddress: selectedHostAddress())
        if let address = selectedHostAddress(), let host = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(address) }) {
            loadHostIntoEditor(host)
        } else {
            clearHostEditor()
        }
        scheduleHostAddressProbe(delay: 0)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func syncHostRecordsForManagement() {
        let selectedAddress = selectedHostAddress()
        let candidates = MoonlightHostDiscovery.candidateHosts(configuredAddress: settings["MOONLIGHT_HOST"])
        guard !candidates.isEmpty else { return }
        hosts = candidates.sorted {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
        try? MoonlightHostDiscovery.saveHosts(hosts)
        rebuildHostPopup()
        reloadHostManagerList(selectAddress: selectedAddress)
        refreshSelectedHostNameFieldIfEmpty()
        if let host = managedHostSelection(), host.wakeMACAddress.isEmpty == false {
            let fieldIsEmpty = hostEditorFields["wakeMACAddress"]?.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
            if fieldIsEmpty { hostEditorFields["wakeMACAddress"]?.stringValue = host.wakeMACAddress }
        }
    }

    private func refreshSelectedHostMACFieldIfEmpty() {
        guard let selected = managedHostSelection(), !selected.wakeMACAddress.isEmpty,
              let field = hostEditorFields["wakeMACAddress"],
              field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        field.stringValue = selected.wakeMACAddress
    }

    private func refreshSelectedHostNameFieldIfEmpty() {
        guard let selected = managedHostSelection(),
              let name = MoonlightHostDiscovery.detectedHostName(for: selected.address),
              let field = hostEditorFields["name"],
              field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        field.stringValue = name
    }

    private func migrateCompanionLogs() {
        let oldDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(
            at: oldDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        try? fileManager.createDirectory(at: companionLogDirectory, withIntermediateDirectories: true)
        for source in files where source.lastPathComponent.hasPrefix("moonlight-") && source.pathExtension == "log" {
            guard (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let destination = companionLogDirectory.appendingPathComponent(source.lastPathComponent)
            if !fileManager.fileExists(atPath: destination.path) {
                try? fileManager.moveItem(at: source, to: destination)
                continue
            }
            guard let oldData = try? Data(contentsOf: source), !oldData.isEmpty,
                  let handle = try? FileHandle(forWritingTo: destination) else { continue }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("\n--- migrated from Library/Logs ---\n".utf8))
            try? handle.write(contentsOf: oldData)
            try? fileManager.removeItem(at: source)
        }
    }

    private func reloadHostManagerList(selectAddress: String?) {
        guard let popup = hostManagerPopup else { return }
        let managedHosts = hosts
        popup.removeAllItems()
        popup.addItems(withTitles: managedHosts.map(compactHostTitle))
        if let selectAddress,
           let index = managedHosts.firstIndex(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(selectAddress) }) {
            popup.selectItem(at: index)
        }
    }

    private func managedHostSelection() -> CompanionHostRecord? {
        guard let popup = hostManagerPopup else { return nil }
        let index = popup.indexOfSelectedItem
        let managedHosts = hosts
        return managedHosts.indices.contains(index) ? managedHosts[index] : nil
    }

    private func loadHostIntoEditor(_ host: CompanionHostRecord) {
        hostManagerPopup?.toolTip = "\(host.displayTitle)\n\(host.servicePortSummary)"
        hostEditorFields["name"]?.stringValue = host.name
        hostEditorFields["address"]?.stringValue = host.address
        hostEditorFields["sshAddress"]?.stringValue = host.sshAddress
        hostEditorFields["sshUser"]?.stringValue = host.sshUser
        hostEditorFields["sshPort"]?.stringValue = host.sshPort
        hostEditorFields["sshIdentityFile"]?.stringValue = host.sshIdentityFile
        hostAuthPopup?.selectItem(at: ["config", "key", "password"].firstIndex(of: host.sshAuthMethod) ?? 0)
        hostPasswordField?.stringValue = ""
        hostCredentialStatus?.stringValue = SSHCredentialStore.password(for: host.sshKeychainAccount) == nil
            ? uiText("No SSH password saved.") : uiText("Password is stored in the macOS Keychain.")
        hostEditorFields["moonlightPorts"]?.stringValue = host.moonlightPorts
        hostEditorFields["capslockPort"]?.stringValue = host.capslockPort
        hostEditorFields["clipboardMacToWindowsPort"]?.stringValue = host.clipboardMacToWindowsPort
        hostEditorFields["clipboardWindowsToMacPort"]?.stringValue = host.clipboardWindowsToMacPort
        hostEditorFields["wakeMACAddress"]?.stringValue = host.wakeMACAddress
        hostEditorFields["wakeBroadcastAddress"]?.stringValue = host.wakeBroadcastAddress
        hostEditorFields["wakePort"]?.stringValue = String(host.wakePort)
        hostInternetCheckbox?.state = host.isInternetHost ? .on : .off
        editingHostAddress = host.address
        hostAuthenticationChanged()
        scheduleHostAddressProbe(delay: 0)
    }

    private func systemSSHConfigurationTargets(address: String, sshAddress: String) -> [String] {
        [sshAddress, settings["WINDOWS_SSH"], address]
    }

    private func scheduleHostAddressProbe(delay: TimeInterval = 0.55) {
        hostAddressProbeWorkItem?.cancel()
        hostAddressProbeGeneration += 1
        let generation = hostAddressProbeGeneration
        let address = hostEditorFields["address"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sshAddress = hostEditorFields["sshAddress"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targets = systemSSHConfigurationTargets(address: address, sshAddress: sshAddress)
        guard !address.isEmpty else {
            systemSSHConfigurationProbePending = false
            systemSSHConfigurationMatchesHost = false
            hostAuthenticationChanged()
            return
        }

        systemSSHConfigurationProbePending = true
        systemSSHConfigurationMatchesHost = false
        hostAuthenticationChanged()
        let workItem = DispatchWorkItem { [weak self] in
            DispatchQueue.global(qos: .utility).async {
                let matchingTarget = SystemSSHConfiguration.matchingTarget(in: targets)
                let detectedName = MoonlightHostDiscovery.detectedHostName(for: address)
                DispatchQueue.main.async {
                    guard let self,
                          self.hostAddressProbeGeneration == generation,
                          self.hostEditorFields["address"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == address,
                          self.hostEditorFields["sshAddress"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == sshAddress else { return }
                    self.hostAddressProbeWorkItem = nil
                    self.systemSSHConfigurationProbePending = false
                    self.systemSSHConfigurationMatchesHost = matchingTarget != nil
                    if let detectedName,
                       let nameField = self.hostEditorFields["name"],
                       nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        nameField.stringValue = detectedName
                    }
                    self.hostAuthenticationChanged()
                }
            }
        }
        hostAddressProbeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    @objc private func hostAuthenticationChanged() {
        let mode = hostAuthPopup?.indexOfSelectedItem ?? 0
        let usesSystemSSHConfiguration = mode == 0
        let usesKey = mode == 1
        let usesPassword = mode == 2
        hostIdentityRow?.isHidden = false
        hostPasswordRow?.isHidden = false
        hostCredentialStatus?.isHidden = false

        hostAuthPopup?.item(at: 0)?.isEnabled = systemSSHConfigurationMatchesHost
        hostAuthPopup?.toolTip = uiText(systemSSHConfigurationMatchesHost
            ? "A matching system SSH configuration was found."
            : "SSH configuration / agent authentication is unavailable for this host.")
        let systemManagedFields = usesSystemSSHConfiguration && systemSSHConfigurationMatchesHost
        for key in ["sshAddress", "sshUser", "sshPort"] {
            guard let field = hostEditorFields[key] else { continue }
            field.isEnabled = !systemManagedFields
            field.isEditable = !systemManagedFields
            field.placeholderString = systemManagedFields ? uiText("Managed by system SSH") : ""
            field.toolTip = systemManagedFields ? uiText("System SSH configuration provides this field.") : nil
        }

        hostIdentityField?.isEnabled = usesKey
        hostIdentityField?.isEditable = usesKey
        hostIdentityField?.placeholderString = uiText(usesKey
            ? "Choose a private key" : "Not used by this authentication method")
        hostIdentityField?.toolTip = uiText(
            usesKey
                ? "Select a private key file for SSH key authentication."
                : (usesPassword
                    ? "SSH password authentication does not use a private key file."
                    : "SSH config/agent authentication does not use a private key file.")
        )
        hostChooseIdentityButton?.isEnabled = usesKey

        hostPasswordField?.isEnabled = usesPassword
        hostPasswordField?.isEditable = usesPassword
        hostPasswordField?.placeholderString = uiText(usesPassword
            ? "Enter password, then save" : "Not used by this authentication method")
        hostPasswordField?.toolTip = uiText(
            usesPassword
                ? "Enter the SSH password, then save it to Keychain."
                : (usesKey
                    ? "SSH key authentication does not use a password field."
                    : "SSH configuration / agent authentication does not use a password field.")
        )
        hostSavePasswordButton?.isEnabled = usesPassword
        hostClearPasswordButton?.isEnabled = usesPassword
        if usesSystemSSHConfiguration {
            hostCredentialStatus?.stringValue = systemSSHConfigurationProbePending
                ? uiText("Checking system SSH configuration...")
                : uiText(systemSSHConfigurationMatchesHost
                    ? "A matching system SSH configuration was found."
                    : "SSH configuration / agent authentication is unavailable for this host.")
        } else if usesPassword {
            hostCredentialStatus?.stringValue = SSHCredentialStore.password(for: selectedEditorCredentialAccount()) == nil
                ? uiText("No SSH password saved.")
                : uiText("Password is stored in the macOS Keychain.")
        } else {
            hostCredentialStatus?.stringValue = uiText(usesKey
                ? "SSH key authentication does not use a password field."
                : "SSH configuration / agent authentication does not use a password field.")
        }
    }

    @objc private func chooseSSHIdentityFile() {
        let panel = NSOpenPanel()
        panel.title = uiText("Select an SSH private key")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if let path = hostEditorFields["sshIdentityFile"]?.stringValue, !path.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
        } else {
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        hostEditorFields["sshIdentityFile"]?.stringValue = url.path
    }

    private func selectedEditorCredentialAccount() -> String {
        if let old = editingHostAddress,
           let host = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(old) }) {
            return host.sshKeychainAccount
        }
        let address = hostEditorFields["address"]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return CompanionHostRecord.keychainAccount(address: address, uuid: "")
    }

    @objc private func saveSSHPassword() {
        let password = hostPasswordField?.stringValue ?? ""
        guard !password.isEmpty else {
            hostCredentialStatus?.stringValue = uiText("No SSH password saved.")
            return
        }
        let status = SSHCredentialStore.save(password: password, for: selectedEditorCredentialAccount())
        hostPasswordField?.stringValue = ""
        hostCredentialStatus?.stringValue = status == errSecSuccess
            ? uiText("SSH password saved in Keychain.") : "Keychain error: \(status)"
    }

    @objc private func clearSSHPassword() {
        let status = SSHCredentialStore.remove(account: selectedEditorCredentialAccount())
        hostPasswordField?.stringValue = ""
        hostCredentialStatus?.stringValue = status == errSecSuccess || status == errSecItemNotFound
            ? uiText("No SSH password saved.") : "Keychain error: \(status)"
    }

    private func clearHostEditor() {
        for field in hostEditorFields.values { field.stringValue = "" }
        hostAuthPopup?.selectItem(at: 0)
        hostPasswordField?.stringValue = ""
        hostCredentialStatus?.stringValue = uiText("No SSH password saved.")
        hostEditorFields["moonlightPorts"]?.stringValue = "TCP 47984,47989,48010; UDP 47998,47999,48000,48002,48010"
        hostEditorFields["capslockPort"]?.stringValue = "47321"
        hostEditorFields["clipboardMacToWindowsPort"]?.stringValue = "47331"
        hostEditorFields["clipboardWindowsToMacPort"]?.stringValue = "47332"
        hostEditorFields["wakeMACAddress"]?.stringValue = ""
        hostEditorFields["wakeBroadcastAddress"]?.stringValue = "255.255.255.255"
        hostEditorFields["wakePort"]?.stringValue = "9"
        hostInternetCheckbox?.state = .on
        editingHostAddress = nil
        hostAuthenticationChanged()
    }

    @objc private func hostManagerSelectionChanged() {
        if let host = managedHostSelection() { loadHostIntoEditor(host) }
    }

    @objc private func addManagedHost() {
        editingHostAddress = nil
        clearHostEditor()
        hostEditorFields["address"]?.becomeFirstResponder()
    }

    @objc private func editManagedHost() {
        guard let host = managedHostSelection() else { return }
        loadHostIntoEditor(host)
        hostEditorFields["name"]?.becomeFirstResponder()
    }

    @objc private func deleteManagedHost() {
        guard let host = managedHostSelection() else { return }
        hosts.removeAll { $0.matches(host) }
        do {
            try MoonlightHostDiscovery.saveHosts(hosts)
            reloadHostManagerList(selectAddress: nil)
            clearHostEditor()
            rebuildHostPopup()
            rebuildStatusMenu()
        } catch {
            showFailure("Could not delete host: \(error.localizedDescription)")
        }
    }

    @objc private func saveManagedHost() {
        let value: (String) -> String = { [hostEditorFields] key in
            hostEditorFields[key]?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let address = value("address")
        guard !address.isEmpty, !address.contains(where: \.isWhitespace) else {
            showFailure("Enter a valid host address without spaces.")
            return
        }
        guard !value("sshAddress").contains(where: \.isWhitespace),
              !value("sshUser").contains(where: \.isWhitespace) else {
            showFailure("SSH address and username must not contain spaces.")
            return
        }
        let portKeys = ["sshPort", "capslockPort", "clipboardMacToWindowsPort", "clipboardWindowsToMacPort"]
        for key in portKeys where !value(key).isEmpty {
            guard let port = Int(value(key)), (1...65535).contains(port) else {
                showFailure("Ports must be integers from 1 to 65535.")
                return
            }
        }
        guard value("wakeMACAddress").isEmpty || WakeOnLAN.normalizedMAC(value("wakeMACAddress")) != nil else {
            showFailure("Enter a valid MAC address for Wake-on-LAN.")
            return
        }
        guard let wakePort = Int(value("wakePort")), (1...65535).contains(wakePort) else {
            showFailure("Wake port must be an integer from 1 to 65535.")
            return
        }
        let protocolPorts = value("moonlightPorts")
        let portNumbers = protocolPorts.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard !protocolPorts.isEmpty,
              protocolPorts.range(of: #"^[A-Za-z0-9 ,;:=]+$"#, options: .regularExpression) != nil,
              !portNumbers.isEmpty,
              portNumbers.allSatisfy({ (1...65535).contains($0) }) else {
            showFailure("Enter Moonlight TCP/UDP ports as a port list from 1 to 65535.")
            return
        }
        let editedHost = editingHostAddress.flatMap { oldAddress in
            hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(oldAddress) })
        }
        if let oldAddress = editingHostAddress {
            hosts.removeAll { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(oldAddress) }
        }
        var host = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(address) })
            ?? editedHost
            ?? CompanionHostRecord(name: "", uuid: "", address: address)
        let enteredName = value("name")
        host.name = enteredName.isEmpty
            ? (MoonlightHostDiscovery.detectedHostName(for: address) ?? enteredName)
            : enteredName
        host.address = address
        host.isInternetHost = hostInternetCheckbox?.state == .on
        host.sshAddress = value("sshAddress")
        host.sshUser = value("sshUser")
        host.sshPort = value("sshPort")
        host.sshAuthMethod = ["config", "key", "password"][min(max(hostAuthPopup?.indexOfSelectedItem ?? 0, 0), 2)]
        if host.sshAuthMethod == "config" && SystemSSHConfiguration.matchingTarget(in: systemSSHConfigurationTargets(address: address, sshAddress: value("sshAddress"))) == nil {
            showFailure("SSH configuration / agent authentication is unavailable for this host.")
            scheduleHostAddressProbe(delay: 0)
            return
        }
        host.sshIdentityFile = value("sshIdentityFile")
        if host.sshAuthMethod == "key" && !FileManager.default.fileExists(atPath: host.sshIdentityFile) {
            showFailure("Private key file does not exist.")
            return
        }
        if host.sshAuthMethod == "password" && SSHCredentialStore.password(for: host.sshKeychainAccount) == nil {
            showFailure("Password authentication requires a saved password.")
            return
        }
        host.moonlightPorts = value("moonlightPorts")
        host.capslockPort = value("capslockPort")
        host.clipboardMacToWindowsPort = value("clipboardMacToWindowsPort")
        host.clipboardWindowsToMacPort = value("clipboardWindowsToMacPort")
        host.wakeMACAddress = value("wakeMACAddress")
        host.wakeBroadcastAddress = value("wakeBroadcastAddress")
        host.wakePort = wakePort
        host.updatedAt = Date()
        if let index = hosts.firstIndex(where: { $0.matches(host) }) {
            hosts[index] = host
        } else {
            hosts.append(host)
        }
        hosts.sort { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
        do {
            try MoonlightHostDiscovery.saveHosts(hosts)
            reloadHostManagerList(selectAddress: address)
            rebuildHostPopup()
            rebuildStatusMenu()
            _ = selectHost(address: address)
            editingHostAddress = address
        } catch {
            showFailure("Could not save host: \(error.localizedDescription)")
        }
    }

    @objc private func closeHostManager() {
        hostManagerWindow?.close()
        hostManagerWindow = nil
        hostManagerPopup = nil
        hostEditorFields.removeAll()
        hostAuthPopup = nil
        hostIdentityRow = nil
        hostPasswordRow = nil
        hostPasswordField = nil
        hostCredentialStatus = nil
        hostInternetCheckbox = nil
        editingHostAddress = nil
        hostAddressProbeWorkItem?.cancel()
        hostAddressProbeWorkItem = nil
        hostAddressProbeGeneration += 1
        systemSSHConfigurationProbePending = false
        systemSSHConfigurationMatchesHost = false
    }

    private func check(_ key: String, title: String) -> NSButton {
        let button = NSButton(checkboxWithTitle: uiText(title), target: self, action: #selector(settingsControlChanged))
        button.state = settings.bool(key) ? .on : .off
        button.font = NSFont.systemFont(ofSize: 13)
        button.alignment = .left
        button.cell?.wraps = true
        button.cell?.usesSingleLineMode = false
        button.cell?.lineBreakMode = .byWordWrapping
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.translatesAutoresizingMaskIntoConstraints = false
        checks[key] = button
        return button
    }

    private func collectSettings() -> CompanionSettings {
        var next = settings
        for (key, field) in textFields {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "MOONLIGHT_BITRATE" {
                if let mbps = Double(value), mbps.isFinite, mbps > 0 {
                    next[key] = String(Int((mbps * 1000).rounded()))
                }
            } else {
                next[key] = value
            }
        }
        for (key, popup) in popups {
            let index = popup.indexOfSelectedItem
            if let values = popupValues[key], index >= 0, index < values.count {
                next[key] = values[index]
            } else {
                next[key] = popup.titleOfSelectedItem ?? next[key]
            }
        }
        for (key, button) in checks {
            next.setBool(key, button.state == .on)
        }
        return next
    }

    @discardableResult
    private func saveSettings() -> Bool {
        do {
            let previousPreference = settings["MOONLIGHT_COMPANION_LANGUAGE"]
            let previousLanguage = activeUILanguage
            let previousLoginStartup = settings.bool("MOONLIGHT_COMPANION_START_AT_LOGIN")
            let previousWindowsReceiveDirectory = settings["MOONLIGHT_TRANSFER_WINDOWS_DIR"]
            settings = collectSettings()
            activeUILanguage = resolvedUILanguage(settings["MOONLIGHT_COMPANION_LANGUAGE"])
            let languageChanged = previousPreference != settings["MOONLIGHT_COMPANION_LANGUAGE"] ||
                previousLanguage != activeUILanguage
            try SettingsFile.save(settings)
            if let bitrateField = textFields["MOONLIGHT_BITRATE"],
               let kbps = Double(settings["MOONLIGHT_BITRATE"]) {
                bitrateField.stringValue = Self.formatMbps(kbps / 1000)
            }
            applyDockVisibility()
            updateStatusItem()
            if previousLoginStartup != settings.bool("MOONLIGHT_COMPANION_START_AT_LOGIN") {
                updateLoginItem()
            }
            if previousWindowsReceiveDirectory != settings["MOONLIGHT_TRANSFER_WINDOWS_DIR"] {
                refreshWindowsAgentSettings()
            }
            updateDropOverlayMonitor()
            if languageChanged {
                rebuildLocalizedInterface()
            }
            statusLabel.stringValue = uiText("Saved")
            detailLabel.stringValue = SettingsFile.userURL.path
            return true
        } catch {
            fail("Could not save settings: \(error.localizedDescription)")
            return false
        }
    }

    private func refreshWindowsAgentSettings() {
        guard windowsAgentRefreshProcess == nil else { return }
        let scriptURL = resourceURL.appendingPathComponent("mac/deploy-windows-agent.sh")
        guard FileManager.default.isExecutableFile(atPath: scriptURL.path) else {
            appendAppLog("error", "Windows receive directory changed, but the Windows agent deploy script is missing.")
            return
        }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [scriptURL.path]
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        applySelectedHostEnvironment(to: &environment)
        task.environment = environment
        task.terminationHandler = { [weak self] task in
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                guard let self, self.windowsAgentRefreshProcess === task else { return }
                self.windowsAgentRefreshProcess = nil
                if task.terminationStatus == 0 {
                    self.appendAppLog("transfer", "Windows receive directory updated and agent restarted: \(self.settings["MOONLIGHT_TRANSFER_WINDOWS_DIR"]).")
                } else {
                    self.appendAppLog("error", "Could not update Windows receive directory: \(output.isEmpty ? "deploy exited with status \\(task.terminationStatus)" : output)")
                }
            }
        }
        do {
            try task.run()
            windowsAgentRefreshProcess = task
            appendAppLog("transfer", "Updating Windows receive directory in the agent.")
        } catch {
            appendAppLog("error", "Could not start Windows agent refresh: \(error.localizedDescription)")
        }
    }

    @objc private func startMoonlight() {
        guard !isBusy, !isLaunchingMoonlight else { return }
        if let address = selectedHostAddress() {
            settings["MOONLIGHT_LAST_HOST"] = address
        }
        guard saveSettings() else { return }
        runLauncher()
    }

    private func runLauncher() {
        let launcherURL = resourceURL.appendingPathComponent("mac/moonlight-companion-launch.sh")
        guard FileManager.default.isExecutableFile(atPath: launcherURL.path) else {
            fail("Launcher is missing or not executable: \(launcherURL.path)")
            return
        }

        output = Data()
        isLaunchingMoonlight = true
        isCancellingMoonlightLaunch = false
        rebuildStatusMenu()
        setBusy(true, status: "Starting", detail: "Starting clipboard sync, keyboard helper, and Moonlight.")

        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [launcherURL.path]
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        environment["MOONLIGHT_COMPANION_TARGET_HOST"] = settings["MOONLIGHT_HOST"]
        environment["MOONLIGHT_COMPANION_STREAM_HOST"] = settings["MOONLIGHT_HOST"]
        // The app monitor owns auxiliary service startup. Do not start a second
        // copy from the shell when the first real stream notification arrives.
        environment["MOONLIGHT_COMPANION_DEFER_SERVICES"] = "yes"
        if let host = hosts.first(where: { CompanionHostRecord.normalizedAddress($0.address) == CompanionHostRecord.normalizedAddress(settings["MOONLIGHT_HOST"]) }) {
            applyHostEnvironment(host, to: &environment)
            try? MoonlightHostDiscovery.saveHosts(hosts)
            rebuildStatusMenu()
        } else {
            environment["WINDOWS_SSH_HOST_OVERRIDE"] = settings["MOONLIGHT_HOST"]
        }
        task.environment = environment

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.output.append(data)
            }
        }

        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                pipe.fileHandleForReading.readabilityHandler = nil
                self?.process = nil
                self?.isLaunchingMoonlight = false
                self?.isCancellingMoonlightLaunch = false
                self?.rebuildStatusMenu()
                if task.terminationStatus == 0 {
                    self?.setBusy(false, status: "Moonlight Not Streaming", detail: "Moonlight launched with saved settings.")
                    if let self {
                        let connection = self.currentMoonlightConnection()
                        self.updateMoonlightStatusDisplay(connection, initial: false)
                        if case .streamingHost(let host) = connection {
                            self.startAutomaticServicesIfNeeded(targetHost: host)
                        }
                    }
                } else if task.terminationStatus == 130 {
                    self?.setBusy(false, status: "Cancelled", detail: "Moonlight was asked to quit.", startQueuedDropsWhenIdle: false)
                } else {
                    self?.clearQueuedFileDrops()
                    self?.setBusy(false, status: "Failed", detail: "Moonlight connection failed. See Live Logs for details.", startQueuedDropsWhenIdle: false)
                    self?.showFailure("Moonlight connection failed. See Live Logs for details.")
                }
            }
        }

        do {
            try task.run()
            process = task
        } catch {
            isLaunchingMoonlight = false
            fail(error.localizedDescription)
        }
    }

    private func setBusy(
        _ busy: Bool,
        status: String,
        detail: String,
        startQueuedDropsWhenIdle: Bool = true,
        showPendingMacReceiveWhenIdle: Bool = true,
        showPendingWindowsReceiveWhenIdle: Bool = true,
        showPendingMacFileClipboardFailureWhenIdle: Bool = true,
        showPendingWindowsFileClipboardFailureWhenIdle: Bool = true
    ) {
        let logDetail = "\(status): \(detail)"
        if logDetail != lastLoggedStatusDetail {
            lastLoggedStatusDetail = logDetail
            let category = logDetail.localizedCaseInsensitiveContains("file") ||
                logDetail.localizedCaseInsensitiveContains("transfer") ||
                logDetail.localizedCaseInsensitiveContains("Windows receive")
                ? "transfer" : "app"
            appendAppLog(category, logDetail)
        }
        isBusy = busy
        progressIndicator.isHidden = !busy
        if busy {
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
        }
        startButton.isEnabled = !busy
        stopButton.isEnabled = !busy
        refreshHostsButton?.isEnabled = !busy && !isRefreshingHosts
        if busy {
            stopMoonlightButton.isEnabled = false
        } else {
            updateMoonlightActionButtons(currentMoonlightConnection())
        }
        dropStripButton?.isEnabled = !busy
        dropOverlayButton?.isEnabled = !busy
        testTransferButton?.isEnabled = !busy
        openMacReceiveButton?.isEnabled = !busy
        revealMacReceiveButton?.isEnabled = !busy && !latestMacReceiveURLs.isEmpty
        copyMacReceiveButton?.isEnabled = !busy && !latestMacReceiveURLs.isEmpty
        openWindowsReceiveButton?.isEnabled = !busy
        revealWindowsReceiveButton?.isEnabled = !busy && !latestWindowsReceiveID.isEmpty
        copyWindowsReceiveButton?.isEnabled = !busy && !latestWindowsReceiveID.isEmpty
        updateCancelTransferButtonState()
        updateMoonlightActionButtons()
        statusLabel.stringValue = uiText(status)
        detailLabel.stringValue = uiText(detail)

        if !busy && (
            startQueuedDropsWhenIdle ||
            showPendingMacReceiveWhenIdle ||
            showPendingWindowsReceiveWhenIdle ||
            showPendingMacFileClipboardFailureWhenIdle ||
            showPendingWindowsFileClipboardFailureWhenIdle
        ) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if self.startNextQueuedFileDropIfIdle(allowStart: startQueuedDropsWhenIdle) {
                    return
                }
                if showPendingMacReceiveWhenIdle,
                   self.showPendingLatestMacReceiveIfIdle() {
                    return
                }
                if showPendingWindowsReceiveWhenIdle,
                   self.showPendingLatestWindowsReceiveIfIdle() {
                    return
                }
                if showPendingMacFileClipboardFailureWhenIdle {
                    if self.showPendingMacFileClipboardFailureIfIdle() {
                        return
                    }
                }
                if showPendingWindowsFileClipboardFailureWhenIdle {
                    self.showPendingWindowsFileClipboardFailureIfIdle()
                }
            }
        }
    }

    private func clearQueuedFileDrops() {
        queuedFileDrops.forEach { cleanupTemporaryDropURLs($0.cleanupURLs) }
        queuedFileDrops.removeAll()
    }

    private func updateCancelTransferButtonState() {
        cancelTransferButton?.isEnabled = transferProcess != nil || !promisedFileDropSessions.isEmpty
    }

    private func cancelPromisedFileDrops() -> Int {
        let sessions = promisedFileDropSessions
        promisedFileDropSessions.removeAll()
        for session in sessions {
            session.cancelled = true
            session.operationQueue.cancelAllOperations()
            cleanupTemporaryDropURLs([session.destination])
        }
        updateCancelTransferButtonState()
        return sessions.count
    }

    private func queueFileDropIfBusy(_ urls: [URL], source: FileDropSource, cleanupURLs: [URL] = []) -> Bool {
        guard isBusy || transferProcess != nil else {
            return false
        }

        queuedFileDrops.append(QueuedFileDrop(urls: urls, source: source, cleanupURLs: cleanupURLs))
        let summary = fileTransferSummary(for: urls)
        let queueText = queuedFileDrops.count == 1
            ? "1 drop queued"
            : "\(queuedFileDrops.count) drops queued"
        appendQueuedDropNotice("\(summary.detail) queued. \(queueText); it will send after the current operation.")
        return true
    }

    private func appendQueuedDropNotice(_ notice: String) {
        let currentDetail = detailWithoutQueuedDropNotice()
        if currentDetail.isEmpty {
            detailLabel.stringValue = notice
        } else {
            detailLabel.stringValue = "\(currentDetail)\(Self.queuedDropDetailMarker)\(notice)"
        }
    }

    private func detailWithoutQueuedDropNotice() -> String {
        let detail = detailLabel.stringValue
        guard let markerRange = detail.range(of: Self.queuedDropDetailMarker) else {
            return detail
        }
        return String(detail[..<markerRange.lowerBound])
    }

    @discardableResult
    private func startNextQueuedFileDropIfIdle(allowStart: Bool = true) -> Bool {
        guard allowStart,
              !isBusy,
              transferProcess == nil,
              !queuedFileDrops.isEmpty else {
            return false
        }

        let nextDrop = queuedFileDrops.removeFirst()
        sendFilesToWindows(nextDrop.urls, source: nextDrop.source, cleanupURLs: nextDrop.cleanupURLs)
        return true
    }

    private func startLatestMacReceiveMonitor() {
        updateLatestMacReceiveStatus(initial: true)
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateLatestMacReceiveStatus(initial: false)
        }
        latestMacReceiveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateLatestMacReceiveStatus(initial: Bool) {
        let stateURL = latestMacReceiveStateURL()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: stateURL.path),
              let modifiedAt = attributes[.modificationDate] as? Date else {
            latestMacReceiveStateSignature = ""
            latestMacReceiveURLs = []
            latestMacReceiveTotalCount = 0
            pendingLatestMacReceiveURLs = []
            pendingLatestMacReceiveTotalCount = 0
            updateLatestMacReceiveButtonState()
            return
        }

        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let signature = "\(modifiedAt.timeIntervalSince1970):\(size)"
        guard signature != latestMacReceiveStateSignature else {
            refreshLatestMacReceiveAvailability(initial: initial)
            return
        }
        latestMacReceiveStateSignature = signature

        let state = SettingsFile.parse(url: stateURL)
        let urls = latestMacReceiveFileURLs(from: state)
        guard !urls.isEmpty else {
            latestMacReceiveURLs = []
            latestMacReceiveTotalCount = 0
            pendingLatestMacReceiveURLs = []
            pendingLatestMacReceiveTotalCount = 0
            updateLatestMacReceiveButtonState()
            return
        }
        let existingURLs = existingFileURLs(from: urls)
        guard !existingURLs.isEmpty else {
            latestMacReceiveURLs = []
            latestMacReceiveTotalCount = urls.count
            pendingLatestMacReceiveURLs = []
            pendingLatestMacReceiveTotalCount = 0
            updateLatestMacReceiveButtonState()
            if !initial {
                statusLabel.stringValue = uiText("Mac Files Missing")
                detailLabel.stringValue = uiText("The latest received files are no longer in the Mac receive folder.")
            }
            return
        }

        latestMacReceiveURLs = existingURLs
        latestMacReceiveTotalCount = urls.count
        updateLatestMacReceiveButtonState()

        if !initial {
            if isBusy {
                pendingLatestMacReceiveURLs = existingURLs
                pendingLatestMacReceiveTotalCount = urls.count
            } else {
                showLatestMacReceiveStatus(existingURLs, totalCount: urls.count)
            }
        }
    }

    private func refreshLatestMacReceiveAvailability(initial: Bool) {
        guard !latestMacReceiveURLs.isEmpty else {
            return
        }

        let state = SettingsFile.parse(url: latestMacReceiveStateURL())
        let urls = latestMacReceiveFileURLs(from: state)
        let totalCount = urls.isEmpty ? latestMacReceiveTotalCount : urls.count
        let existingURLs = existingFileURLs(from: urls.isEmpty ? latestMacReceiveURLs : urls)
        guard existingURLs.count != latestMacReceiveURLs.count ||
                totalCount != latestMacReceiveTotalCount else {
            return
        }

        latestMacReceiveURLs = existingURLs
        latestMacReceiveTotalCount = totalCount
        pendingLatestMacReceiveURLs = existingFileURLs(from: pendingLatestMacReceiveURLs)
        if pendingLatestMacReceiveURLs.isEmpty {
            pendingLatestMacReceiveTotalCount = 0
        } else if pendingLatestMacReceiveTotalCount == 0 {
            pendingLatestMacReceiveTotalCount = pendingLatestMacReceiveURLs.count
        }
        updateLatestMacReceiveButtonState()

        if existingURLs.isEmpty && !initial {
            statusLabel.stringValue = uiText("Mac Files Missing")
            detailLabel.stringValue = uiText("The latest received files are no longer in the Mac receive folder.")
        } else if totalCount > existingURLs.count && !initial {
            if isBusy || transferProcess != nil {
                pendingLatestMacReceiveURLs = existingURLs
                pendingLatestMacReceiveTotalCount = totalCount
            } else {
                showLatestMacReceiveStatus(existingURLs, totalCount: totalCount)
            }
        }
    }

    @discardableResult
    private func showPendingLatestMacReceiveIfIdle() -> Bool {
        guard !isBusy,
              transferProcess == nil,
              !pendingLatestMacReceiveURLs.isEmpty else {
            return false
        }

        showLatestMacReceiveStatus(
            pendingLatestMacReceiveURLs,
            totalCount: pendingLatestMacReceiveTotalCount
        )
        return true
    }

    private func showLatestMacReceiveStatus(_ urls: [URL], totalCount: Int? = nil) {
        pendingLatestMacReceiveURLs = []
        pendingLatestMacReceiveTotalCount = 0
        statusLabel.stringValue = uiText("Files Received")
        let summary = FileDropReader.dropSummary(for: urls)
        detailLabel.stringValue = uiText(moonlightMacReceiveAvailabilityDetail(
            availableCount: urls.count,
            totalCount: totalCount ?? urls.count,
            summary: summary
        ))
    }

    private func pruneLatestMacReceiveState(to remainingURLs: [URL]) {
        let urls = remainingURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }

        let state = SettingsFile.parse(url: latestMacReceiveStateURL())
        let values = moonlightPrunedMacReceiveState(state, remainingURLs: urls)
        writeSimpleState(values, to: latestMacReceiveStateURL())
        latestMacReceiveURLs = urls
        latestMacReceiveTotalCount = urls.count
        if let attributes = try? FileManager.default.attributesOfItem(atPath: latestMacReceiveStateURL().path),
           let modifiedAt = attributes[.modificationDate] as? Date {
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            latestMacReceiveStateSignature = "\(modifiedAt.timeIntervalSince1970):\(size)"
        }
        updateLatestMacReceiveButtonState()
    }

    private func updateLatestMacReceiveButtonState() {
        revealMacReceiveButton?.isEnabled = !isBusy && !latestMacReceiveURLs.isEmpty
        copyMacReceiveButton?.isEnabled = !isBusy && !latestMacReceiveURLs.isEmpty
    }

    private func latestWindowsReceiveStateURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MoonlightCompanion/latest-windows-receive-state.txt")
    }

    private func startLatestWindowsReceiveMonitor() {
        updateLatestWindowsReceiveStatus(initial: true)
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateLatestWindowsReceiveStatus(initial: false)
        }
        latestWindowsReceiveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateLatestWindowsReceiveStatus(initial: Bool) {
        let stateURL = latestWindowsReceiveStateURL()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: stateURL.path),
              let modifiedAt = attributes[.modificationDate] as? Date else {
            latestWindowsReceiveStateSignature = ""
            latestWindowsReceiveID = ""
            latestWindowsReceiveSummary = ""
            latestWindowsReceivePaths = []
            pendingLatestWindowsReceiveSummary = ""
            pendingLatestWindowsReceivePathCount = 0
            updateLatestWindowsReceiveButtonState()
            return
        }

        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let signature = "\(modifiedAt.timeIntervalSince1970):\(size)"
        guard signature != latestWindowsReceiveStateSignature else {
            return
        }
        latestWindowsReceiveStateSignature = signature
        let previousID = latestWindowsReceiveID
        loadLatestWindowsReceiveState()
        guard !initial,
              !latestWindowsReceiveID.isEmpty,
              latestWindowsReceiveID != previousID else {
            return
        }

        if isBusy || transferProcess != nil {
            pendingLatestWindowsReceiveSummary = latestWindowsReceiveSummary
            pendingLatestWindowsReceivePathCount = latestWindowsReceivePaths.count
        } else {
            showLatestWindowsReceiveStatus(
                summary: latestWindowsReceiveSummary,
                pathCount: latestWindowsReceivePaths.count
            )
        }
    }

    private func loadLatestWindowsReceiveState() {
        let state = SettingsFile.parse(url: latestWindowsReceiveStateURL())
        let id = state["id"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let importedPaths = latestWindowsImportedPaths(from: state)
        latestWindowsReceiveID = windowsImportConfirmed(state, importedPaths: importedPaths) ? id : ""
        latestWindowsReceiveSummary = windowsImportSummary(state)
        latestWindowsReceivePaths = importedPaths
        updateLatestWindowsReceiveButtonState()
    }

    private func windowsImportConfirmed(_ state: [String: String], importedPaths: [String]? = nil) -> Bool {
        let id = state["id"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let confirmation = state["confirmation"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let paths = importedPaths ?? latestWindowsImportedPaths(from: state)
        return moonlightWindowsImportConfirmed(id: id, confirmation: confirmation, importedPaths: paths)
    }

    private func windowsClipboardReady(_ state: [String: String]) -> Bool {
        let value = state["clipboard_ready"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return value.isEmpty || value == "1" || value == "y" || value == "yes" || value == "true" || value == "on"
    }

    private func recordLatestWindowsReceiveState(_ state: [String: String]) {
        let id = state["id"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let confirmation = state["confirmation"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let importedPaths = latestWindowsImportedPaths(from: state)
        guard windowsImportConfirmed(state, importedPaths: importedPaths) else {
            clearLatestWindowsReceiveState()
            return
        }

        latestWindowsReceiveID = id
        latestWindowsReceiveSummary = windowsImportSummary(state)
        latestWindowsReceivePaths = importedPaths
        var values: [String: String] = [
            "bytes": state["bytes"] ?? "",
            "confirmation": confirmation,
            "clipboard_ready": state["clipboard_ready"] ?? "",
            "id": id,
            "imported_names_b64": state["imported_names_b64"] ?? "",
            "imported_paths": "\(importedPaths.count)",
            "kind": state["kind"] ?? ""
        ]
        for (index, path) in latestWindowsReceivePaths.enumerated() {
            values["imported_path_\(index + 1)"] = path
            values["imported_path_\(index + 1)_b64"] = base64StateValue(path)
        }
        writeSimpleState(values, to: latestWindowsReceiveStateURL())
        updateLatestWindowsReceiveButtonState()
    }

    private func pruneLatestWindowsReceiveState(
        to remainingPaths: [String],
        clipboardReadyOverride: String? = nil
    ) {
        let paths = remainingPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !paths.isEmpty else { return }

        var state = SettingsFile.parse(url: latestWindowsReceiveStateURL())
        if (state["id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state["id"] = latestWindowsReceiveID
        }
        if (state["confirmation"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state["confirmation"] = "direct-clipboard"
        }
        if (state["kind"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state["kind"] = "files"
        }
        recordLatestWindowsReceiveState(moonlightPrunedWindowsReceiveState(
            state,
            remainingPaths: paths,
            clipboardReadyOverride: clipboardReadyOverride
        ))
    }

    private func clearLatestWindowsReceiveState() {
        latestWindowsReceiveID = ""
        latestWindowsReceiveSummary = ""
        latestWindowsReceivePaths = []
        pendingLatestWindowsReceiveSummary = ""
        pendingLatestWindowsReceivePathCount = 0
        latestWindowsReceiveStateSignature = ""
        try? FileManager.default.removeItem(at: latestWindowsReceiveStateURL())
        updateLatestWindowsReceiveButtonState()
    }

    private func latestWindowsImportedPaths(from state: [String: String]) -> [String] {
        let importedPaths = Int(state["imported_paths"] ?? "") ?? 0
        guard importedPaths > 0 else { return [] }

        var paths: [String] = []
        for index in 1...importedPaths {
            let path = decodedStateValue(state["imported_path_\(index)_b64"]) ??
                state["imported_path_\(index)"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !path.isEmpty {
                paths.append(path)
            }
        }
        return paths
    }

    private func windowsImportSummary(_ state: [String: String]) -> String {
        moonlightWindowsImportSummary(
            importedNamesB64: state["imported_names_b64"] ?? "",
            importedPaths: latestWindowsImportedPaths(from: state)
        )
    }

    private func writeSimpleState(_ values: [String: String], to url: URL) {
        let text = values.keys.sorted()
            .map { key in "\(key)=\(values[key] ?? "")" }
            .joined(separator: "\n") + "\n"
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            detailLabel.stringValue = uiText("Could not save receive state: \(error.localizedDescription)")
        }
    }

    private func updateLatestWindowsReceiveButtonState() {
        revealWindowsReceiveButton?.isEnabled = !isBusy && !latestWindowsReceiveID.isEmpty
        copyWindowsReceiveButton?.isEnabled = !isBusy && !latestWindowsReceiveID.isEmpty
    }

    @discardableResult
    private func showPendingLatestWindowsReceiveIfIdle() -> Bool {
        guard !isBusy,
              transferProcess == nil,
              !pendingLatestWindowsReceiveSummary.isEmpty || pendingLatestWindowsReceivePathCount > 0 else {
            return false
        }

        showLatestWindowsReceiveStatus(
            summary: pendingLatestWindowsReceiveSummary,
            pathCount: pendingLatestWindowsReceivePathCount
        )
        return true
    }

    private func showLatestWindowsReceiveStatus(summary: String, pathCount: Int) {
        pendingLatestWindowsReceiveSummary = ""
        pendingLatestWindowsReceivePathCount = 0
        statusLabel.stringValue = uiText("Windows Files Received")
        detailLabel.stringValue = uiText(moonlightWindowsReceiveAvailabilityDetail(summary: summary, pathCount: pathCount))
    }

    private func macFileClipboardFailureStateURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MoonlightCompanion/mac-file-clipboard-failure-state.txt")
    }

    private func windowsFileClipboardFailureStateURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MoonlightCompanion/windows-file-clipboard-failure-state.txt")
    }

    private func startMacFileClipboardFailureMonitor() {
        updateMacFileClipboardFailureStatus(initial: true)
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateMacFileClipboardFailureStatus(initial: false)
        }
        macFileClipboardFailureTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateMacFileClipboardFailureStatus(initial: Bool) {
        let stateURL = macFileClipboardFailureStateURL()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: stateURL.path),
              let modifiedAt = attributes[.modificationDate] as? Date else {
            macFileClipboardFailureStateSignature = ""
            pendingMacFileClipboardFailureDetail = ""
            clearResolvedMacFileClipboardFailureIfVisible(initial: initial)
            return
        }

        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let signature = "\(modifiedAt.timeIntervalSince1970):\(size)"
        guard signature != macFileClipboardFailureStateSignature else {
            if !initial {
                showPendingMacFileClipboardFailureIfIdle()
            }
            return
        }
        macFileClipboardFailureStateSignature = signature

        let state = SettingsFile.parse(url: stateURL)
        guard let detail = macFileClipboardFailureDetail(from: state) else {
            pendingMacFileClipboardFailureDetail = ""
            clearResolvedMacFileClipboardFailureIfVisible(initial: initial)
            return
        }

        if !initial {
            if isBusy || transferProcess != nil {
                pendingMacFileClipboardFailureDetail = detail
            } else {
                showMacFileClipboardFailureStatus(detail)
            }
        }
    }

    private func macFileClipboardFailureDetail(from state: [String: String]) -> String? {
        let status = state["status"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard status == "stale-mac-file-clipboard" else {
            return nil
        }

        let detail = decodedStateValue(state["message_b64"]) ??
            state["message"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return detail.isEmpty ? nil : detail
    }

    @discardableResult
    private func showPendingMacFileClipboardFailureIfIdle() -> Bool {
        guard !isBusy,
              transferProcess == nil,
              !pendingMacFileClipboardFailureDetail.isEmpty else {
            return false
        }

        showMacFileClipboardFailureStatus(pendingMacFileClipboardFailureDetail)
        return true
    }

    private func showMacFileClipboardFailureStatus(_ detail: String) {
        pendingMacFileClipboardFailureDetail = ""
        statusLabel.stringValue = uiText("Mac Clipboard File Missing")
        detailLabel.stringValue = uiText("Could not send Mac file clipboard: \(detail)")
    }

    private func clearResolvedMacFileClipboardFailureIfVisible(initial: Bool) {
        guard !initial,
              !isBusy,
              transferProcess == nil,
              statusLabel.stringValue == uiText("Mac Clipboard File Missing") else {
            return
        }

        statusLabel.stringValue = uiText("Ready")
        detailLabel.stringValue = uiText("Mac file clipboard issue cleared.")
    }

    private func startWindowsFileClipboardFailureMonitor() {
        updateWindowsFileClipboardFailureStatus(initial: true)
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateWindowsFileClipboardFailureStatus(initial: false)
        }
        windowsFileClipboardFailureTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateWindowsFileClipboardFailureStatus(initial: Bool) {
        let stateURL = windowsFileClipboardFailureStateURL()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: stateURL.path),
              let modifiedAt = attributes[.modificationDate] as? Date else {
            windowsFileClipboardFailureStateSignature = ""
            pendingWindowsFileClipboardFailureDetail = ""
            clearResolvedWindowsFileClipboardFailureIfVisible(initial: initial)
            return
        }

        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let signature = "\(modifiedAt.timeIntervalSince1970):\(size)"
        guard signature != windowsFileClipboardFailureStateSignature else {
            if !initial {
                showPendingWindowsFileClipboardFailureIfIdle()
            }
            return
        }
        windowsFileClipboardFailureStateSignature = signature

        let state = SettingsFile.parse(url: stateURL)
        guard let detail = windowsFileClipboardFailureDetail(from: state) else {
            pendingWindowsFileClipboardFailureDetail = ""
            clearResolvedWindowsFileClipboardFailureIfVisible(initial: initial)
            return
        }

        if !initial {
            if isBusy || transferProcess != nil {
                pendingWindowsFileClipboardFailureDetail = detail
            } else {
                showWindowsFileClipboardFailureStatus(detail)
            }
        }
    }

    private func windowsFileClipboardFailureDetail(from state: [String: String]) -> String? {
        let status = state["status"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard status == "stale-windows-file-clipboard" else {
            return nil
        }

        let detail = decodedStateValue(state["message_b64"]) ??
            state["message"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return detail.isEmpty ? nil : detail
    }

    @discardableResult
    private func showPendingWindowsFileClipboardFailureIfIdle() -> Bool {
        guard !isBusy,
              transferProcess == nil,
              !pendingWindowsFileClipboardFailureDetail.isEmpty else {
            return false
        }

        showWindowsFileClipboardFailureStatus(pendingWindowsFileClipboardFailureDetail)
        return true
    }

    private func showWindowsFileClipboardFailureStatus(_ detail: String) {
        pendingWindowsFileClipboardFailureDetail = ""
        statusLabel.stringValue = uiText("Windows Clipboard File Missing")
        detailLabel.stringValue = uiText("Could not receive Windows file clipboard: \(detail)")
    }

    private func clearResolvedWindowsFileClipboardFailureIfVisible(initial: Bool) {
        guard !initial,
              !isBusy,
              transferProcess == nil,
              statusLabel.stringValue == uiText("Windows Clipboard File Missing") else {
            return
        }

        statusLabel.stringValue = uiText("Ready")
        detailLabel.stringValue = uiText("Windows file clipboard issue cleared.")
    }

    private func consumeTransferCancellation(for task: Process) -> Bool {
        let processID = task.processIdentifier
        guard cancelledTransferProcessIDs.contains(processID) else {
            return false
        }
        cancelledTransferProcessIDs.remove(processID)
        return true
    }

    private func configureCancellableTransferTask(_ task: Process, scriptURL: URL, arguments: [String] = []) {
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = ["-c", Self.cancellableShellWrapper, "moonlight-companion-transfer", scriptURL.path] + arguments
    }

    private func appendTransferOutput(_ data: Data, progressStatus: String) {
        output.append(data)
        guard let text = String(data: data, encoding: .utf8) else {
            return
        }

        transferProgressLineBuffer += text
        while let newlineRange = transferProgressLineBuffer.range(of: "\n") {
            let line = String(transferProgressLineBuffer[..<newlineRange.lowerBound])
            let nextIndex = transferProgressLineBuffer.index(after: newlineRange.lowerBound)
            transferProgressLineBuffer.removeSubrange(..<nextIndex)
            updateTransferProgress(from: line, status: progressStatus)
        }
    }

    private func updateTransferProgress(from line: String, status: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(Self.transferProgressPrefix) else {
            return
        }

        let messageStart = trimmed.index(trimmed.startIndex, offsetBy: Self.transferProgressPrefix.count)
        let message = String(trimmed[messageStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            return
        }

        statusLabel.stringValue = uiText(status)
        detailLabel.stringValue = uiText(message)
        appendAppLog("transfer", "\(status): \(message)")
    }

    private func filteredTransferOutputText() -> String? {
        guard let text = String(data: output, encoding: .utf8) else {
            return nil
        }

        let filteredLines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                !line.trimmingCharacters(in: .whitespacesAndNewlines)
                    .hasPrefix(Self.transferProgressPrefix)
            }
        let filtered = filteredLines
            .map(String.init)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return filtered.isEmpty ? nil : filtered
    }

    private func appendTestTransferOutput(_ data: Data) {
        output.append(data)
        guard let text = String(data: data, encoding: .utf8) else {
            return
        }

        testTransferLineBuffer += text
        while let newlineRange = testTransferLineBuffer.range(of: "\n") {
            let line = String(testTransferLineBuffer[..<newlineRange.lowerBound])
            let nextIndex = testTransferLineBuffer.index(after: newlineRange.lowerBound)
            testTransferLineBuffer.removeSubrange(..<nextIndex)
            updateTestTransferProgress(from: line)
        }
    }

    private func updateTestTransferProgress(from line: String) {
        let message = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            return
        }

        statusLabel.stringValue = uiText("Testing Transfer")
        detailLabel.stringValue = uiText(message)
    }

    private func fail(_ message: String) {
        clearQueuedFileDrops()
        setBusy(false, status: "Failed", detail: message, startQueuedDropsWhenIdle: false)
        showFailure(message)
    }

    private func showFailure(_ message: String) {
        guard NSApp.isActive, window?.isVisible == true else {
            return
        }
        let alert = NSAlert()
        alert.messageText = uiText("Moonlight Companion failed")
        alert.informativeText = uiText(failureDetails(prefix: message))
        alert.alertStyle = .warning
        alert.addButton(withTitle: uiText("OK"))
        alert.runModal()
    }

    private func failureDetails(prefix: String) -> String {
        guard let text = String(data: output, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return prefix
        }

        let suffix = text.count > 1800 ? String(text.suffix(1800)) : text
        return "\(prefix)\n\n\(suffix)"
    }

    @objc private func stopServices() {
        let stopURL = resourceURL.appendingPathComponent("mac/stop-moonlight-clipboard-sync.sh")
        guard FileManager.default.isExecutableFile(atPath: stopURL.path) else {
            fail("Stop script is missing or not executable: \(stopURL.path)")
            return
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [stopURL.path]
        do {
            try task.run()
            task.waitUntilExit()
            statusLabel.stringValue = uiText(task.terminationStatus == 0 ? "Stopped" : "Stop Failed")
            detailLabel.stringValue = uiText(task.terminationStatus == 0 ? "Moonlight Companion services stopped." : "Stop script exited with status \(task.terminationStatus).")
        } catch {
            fail(error.localizedDescription)
        }
    }

    @objc private func checkServiceStatus() {
        let statusURL = resourceURL.appendingPathComponent("mac/status-moonlight-clipboard-sync.sh")
        guard FileManager.default.isExecutableFile(atPath: statusURL.path) else {
            fail("Status script is missing or not executable: \(statusURL.path)")
            return
        }

        serviceStatusButton.isEnabled = false

        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [statusURL.path]
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        applySelectedHostEnvironment(to: &environment)
        task.environment = environment
        task.terminationHandler = { [weak self] process in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.serviceStatusButton.isEnabled = true
                let succeeded = process.terminationStatus == 0
                self.showServiceStatusOutput(output, succeeded: succeeded)
            }
        }

        do {
            try task.run()
        } catch {
            serviceStatusButton.isEnabled = true
            fail(error.localizedDescription)
        }
    }

    private func serviceStatusSummary(from output: String) -> String {
        let serviceLines = output
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                line.contains(": ") &&
                    !line.hasPrefix("plist:") &&
                    !line.hasPrefix("clipboard TCP plist:") &&
                    !line.hasPrefix("clipboard tunnel plist:") &&
                    !line.hasPrefix("keyboard helper plist:") &&
                    !line.hasPrefix("caps tunnel plist:")
            }
            .prefix(5)
            .map { line in
                line.count > 120 ? String(line.prefix(117)) + "..." : line
            }
        let summary = serviceLines.joined(separator: "\n")
        return summary.isEmpty ? "No service status output." : summary
    }

    private func showServiceStatusOutput(_ output: String, succeeded: Bool) {
        let alert = NSAlert()
        alert.messageText = uiText(succeeded ? "Moonlight Companion Services" : "Service Status Failed")
        alert.informativeText = uiText(serviceStatusSummary(from: output))
        alert.addButton(withTitle: uiText("OK"))
        alert.runModal()
    }

    @objc private func stopMoonlight() {
        if isLaunchingMoonlight {
            isCancellingMoonlightLaunch = true
            process?.terminate()
            updateMoonlightActionButtons()
            return
        }
        guard moonlightStopProcess == nil else { return }
        let launcherURL = resourceURL.appendingPathComponent("mac/moonlight-companion-launch.sh")
        guard FileManager.default.isExecutableFile(atPath: launcherURL.path) else {
            fail("Launcher is missing or not executable: \(launcherURL.path)")
            return
        }

        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [launcherURL.path, "stop-moonlight"]
        task.standardOutput = output
        task.standardError = output
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        task.environment = environment
        task.terminationHandler = { [weak self] task in
            let detail = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                guard let self, self.moonlightStopProcess === task else { return }
                self.moonlightStopProcess = nil
                self.refreshMoonlightStatus(initial: false)
                if task.terminationStatus != 0 {
                    self.fail(detail.isEmpty ? "Moonlight stop exited with status \(task.terminationStatus)." : detail)
                }
            }
        }
        moonlightStopProcess = task
        updateMoonlightActionButtons()
        do {
            try task.run()
        } catch {
            moonlightStopProcess = nil
            updateMoonlightActionButtons()
            fail(error.localizedDescription)
        }
    }

    @objc private func openLogs() {
        if let liveLogWindow {
            liveLogWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            refreshLiveLogs()
            return
        }

        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 520),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        panel.title = uiText("Live Logs")
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let textView = NSTextView(frame: NSRect(origin: .zero, size: scrollView.contentSize))
        textView.isEditable = false
        textView.isSelectable = true
        textView.allowsUndo = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        let openDirectoryButton = NSButton(title: uiText("Open Log Directory"), target: self, action: #selector(openLogDirectory))
        openDirectoryButton.translatesAutoresizingMaskIntoConstraints = false
        let searchField = NSSearchField()
        searchField.placeholderString = uiText("Search logs")
        searchField.target = self
        searchField.action = #selector(liveLogFilterChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        let filterPopup = NSPopUpButton()
        filterPopup.addItems(withTitles: ["All", "Errors", "Transfers", "Clipboard", "Services"].map(uiText))
        filterPopup.target = self
        filterPopup.action = #selector(liveLogFilterChanged)
        filterPopup.translatesAutoresizingMaskIntoConstraints = false
        let filterRow = NSStackView(views: [searchField, filterPopup])
        filterRow.orientation = .horizontal
        filterRow.alignment = .centerY
        filterRow.spacing = 8
        filterRow.translatesAutoresizingMaskIntoConstraints = false
        let commandField = NSTextField()
        commandField.placeholderString = uiText("Enter command, e.g. status or start HOST")
        commandField.translatesAutoresizingMaskIntoConstraints = false
        commandField.target = self
        commandField.action = #selector(runConsoleCommand)
        let runCommandButton = NSButton(title: uiText("Run"), target: self, action: #selector(runConsoleCommand))
        runCommandButton.translatesAutoresizingMaskIntoConstraints = false
        let commandRow = NSStackView(views: [commandField, runCommandButton])
        commandRow.orientation = .horizontal
        commandRow.alignment = .centerY
        commandRow.spacing = 8
        commandRow.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(openDirectoryButton)
        content.addSubview(filterRow)
        content.addSubview(scrollView)
        content.addSubview(commandRow)
        panel.contentView = content
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            openDirectoryButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            openDirectoryButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            filterRow.leadingAnchor.constraint(equalTo: openDirectoryButton.trailingAnchor, constant: 12),
            filterRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            filterRow.centerYAnchor.constraint(equalTo: openDirectoryButton.centerYAnchor),
            filterPopup.widthAnchor.constraint(equalToConstant: 132),
            filterRow.bottomAnchor.constraint(equalTo: scrollView.topAnchor, constant: -8),
            scrollView.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 40),
            scrollView.bottomAnchor.constraint(equalTo: commandRow.topAnchor, constant: -8),
            commandRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            commandRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            commandRow.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            runCommandButton.widthAnchor.constraint(equalToConstant: 72)
        ])

        liveLogWindow = panel
        liveLogTextView = textView
        liveLogSearchField = searchField
        liveLogFilterPopup = filterPopup
        commandInputField = commandField
        liveLogOffsets.removeAll()
        liveLogFileIdentities.removeAll()
        liveLogLineBuffers.removeAll()
        liveLogEntries.removeAll()
        liveLogSequence = 0
        liveLogLastTimestampBySource.removeAll()
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeFirstResponder(textView)
        refreshLiveLogs()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshLiveLogs()
        }
        liveLogTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func runConsoleCommand() {
        guard let field = commandInputField else { return }
        let input = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        field.stringValue = ""
        let arguments = commandArguments(from: input)
        let result = executeCommand(arguments)
        appendLiveLog(source: "command", text: "$ \(input)\n\(result)")
    }

    @objc private func liveLogFilterChanged() {
        renderLiveLogs()
    }

    private func appendLiveLog(source: String, text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for line in lines where !line.isEmpty {
            let timestamp: String
            let normalizedLine: String
            if let existing = Self.liveLogTimestampKey(in: line) {
                timestamp = existing
                normalizedLine = line
            } else {
                timestamp = Self.liveLogTimestampKey(in: ISO8601DateFormatter().string(from: Date())) ?? ""
                normalizedLine = "\(timestamp) \(line)"
            }
            if !timestamp.isEmpty {
                liveLogLastTimestampBySource[source] = timestamp
            }
            liveLogSequence &+= 1
            liveLogEntries.append(LiveLogEntry(
                source: source,
                line: "[\(source)] \(normalizedLine)",
                timestampKey: liveLogLastTimestampBySource[source],
                sequence: liveLogSequence
            ))
        }
        renderLiveLogs()
    }

    private static func liveLogTimestampKey(in line: String) -> String? {
        let pattern = #"^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}"#
        guard let range = line.range(of: pattern, options: .regularExpression) else { return nil }
        return String(line[range]).replacingOccurrences(of: "T", with: " ")
    }

    private func renderLiveLogs() {
        guard let textView = liveLogTextView else { return }
        let wasAtBottom = textView.enclosingScrollView.map { $0.contentView.bounds.maxY >= textView.frame.height - 4 } ?? false
        let query = liveLogSearchField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let selectedFilter = liveLogFilterPopup?.titleOfSelectedItem ?? "All"
        let filterTitle = ["All", "Errors", "Transfers", "Clipboard", "Services"].first { uiText($0) == selectedFilter } ?? "All"
        let filtered = liveLogEntries.filter { entry in
            let combined = entry.line
            guard query.isEmpty || combined.localizedCaseInsensitiveContains(query) else { return false }
            switch filterTitle {
            case "Errors":
                return combined.range(of: "error|failed|failure|unavailable|could not|cannot|timeout", options: .regularExpression.union(.caseInsensitive)) != nil
            case "Transfers":
                return combined.localizedCaseInsensitiveContains("transfer") || combined.localizedCaseInsensitiveContains("file") || combined.localizedCaseInsensitiveContains("drop")
            case "Clipboard":
                return combined.localizedCaseInsensitiveContains("clipboard") || combined.localizedCaseInsensitiveContains("pasteboard")
            case "Services":
                return combined.localizedCaseInsensitiveContains("service") || combined.localizedCaseInsensitiveContains("agent") || combined.localizedCaseInsensitiveContains("tunnel")
            default:
                return true
            }
        }
        let sorted = filtered.sorted { left, right in
            switch (left.timestampKey, right.timestampKey) {
            case let (leftTime?, rightTime?) where leftTime != rightTime:
                return leftTime < rightTime
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return left.sequence < right.sequence
            }
        }
        let rendered = sorted.map(\.line).joined(separator: "\n")
        textView.string = rendered
        if wasAtBottom { textView.scrollToEndOfDocument(nil) }
    }

    private func commandArguments(from input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for character in input {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    current.append(character)
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private func liveLogURLs() -> [URL] {
        let logDirectory = companionLogDirectory
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: logDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return contents.filter { url in
            let name = url.lastPathComponent
            guard name.hasPrefix("moonlight-"), name.contains(".log") else { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    @objc private func openLogDirectory() {
        let logDirectory = companionLogDirectory
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(logDirectory)
    }

    private func refreshLiveLogs() {
        guard let textView = liveLogTextView else { return }
        let fileManager = FileManager.default
        for url in liveLogURLs() {
            guard fileManager.fileExists(atPath: url.path),
                  let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  let size = (attributes[.size] as? NSNumber)?.uint64Value else {
                continue
            }

            let identity = "\(attributes[.systemNumber] ?? 0):\(attributes[.systemFileNumber] ?? 0)"
            var offset = liveLogOffsets[url] ?? 0
            if liveLogFileIdentities[url] != identity || size < offset { offset = 0 }
            liveLogFileIdentities[url] = identity
            guard size > offset else {
                liveLogOffsets[url] = offset
                continue
            }

            do {
                let handle = try FileHandle(forReadingFrom: url)
                try handle.seek(toOffset: offset)
                let data = try handle.readToEnd() ?? Data()
                try handle.close()
                liveLogOffsets[url] = offset + UInt64(data.count)
                guard !data.isEmpty else { continue }

                let wasAtBottom = textView.enclosingScrollView.map {
                    let clipView = $0.contentView
                    let documentHeight = textView.frame.height
                    return clipView.bounds.maxY >= documentHeight - 4
                } ?? false
                let selectedRange = textView.selectedRange()
                let hadSelection = selectedRange.length > 0
                var buffered = liveLogLineBuffers[url] ?? ""
                buffered.append(String(decoding: data, as: UTF8.self))
                let components = buffered.components(separatedBy: "\n")
                let hasFinalNewline = buffered.hasSuffix("\n")
                let completeCount = max(0, components.count - 1)
                if completeCount > 0 {
                    appendLiveLog(
                        source: url.lastPathComponent,
                        text: components.prefix(completeCount).joined(separator: "\n")
                    )
                }
                liveLogLineBuffers[url] = hasFinalNewline ? "" : (components.last ?? "")
                if hadSelection {
                    let maxLocation = textView.string.utf16.count
                    let restoredLength = min(selectedRange.length, max(0, maxLocation - selectedRange.location))
                    textView.setSelectedRange(
                        NSRange(location: min(selectedRange.location, maxLocation), length: restoredLength),
                        affinity: .downstream,
                        stillSelecting: false
                    )
                }
                if wasAtBottom && !hadSelection {
                    textView.scrollToEndOfDocument(nil)
                }
            } catch {
                continue
            }
        }
    }

    @objc private func cancelTransferOperation() {
        guard let task = transferProcess else {
            let promisedDropCount = cancelPromisedFileDrops()
            guard promisedDropCount > 0 else { return }
            let queuedDropCount = queuedFileDrops.count
            clearQueuedFileDrops()
            setBusy(false, status: "Cancelled", detail: queuedDropCount == 0
                ? "Cancelled \(promisedDropCount) promised file drop(s)."
                : "Cancelled \(promisedDropCount) promised file drop(s) and cleared \(queuedDropCount) queued drop(s).",
                startQueuedDropsWhenIdle: false
            )
            return
        }
        cancelledTransferProcessIDs.insert(task.processIdentifier)
        let queuedDropCount = queuedFileDrops.count
        let promisedDropCount = cancelPromisedFileDrops()
        clearQueuedFileDrops()
        task.terminate()
        cancelTransferButton?.isEnabled = false
            statusLabel.stringValue = uiText("Cancelling")
        var detail = "Stopping the current transfer operation."
        if queuedDropCount > 0 {
            detail += " Clearing \(queuedDropCount) queued drop(s)."
        }
        if promisedDropCount > 0 {
            detail += " Cancelling \(promisedDropCount) promised file drop(s)."
        }
        detailLabel.stringValue = uiText(detail)
    }

    @objc private func openMacReceiveFolder() {
        openMacReceiveFolderWithStatusUpdate(true)
    }

    private func openMacReceiveFolderWithStatusUpdate(_ updateStatus: Bool) {
        let settings = collectSettings()
        let rawPath = settings["MOONLIGHT_TRANSFER_MAC_DIR"].isEmpty
            ? "${HOME}/Downloads/Moonlight Companion"
            : settings["MOONLIGHT_TRANSFER_MAC_DIR"]
        let url = URL(fileURLWithPath: expandedUserPath(rawPath), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
            if updateStatus {
                statusLabel.stringValue = uiText("Mac Folder Opened")
                detailLabel.stringValue = url.path
            }
        } catch {
            fail("Could not open receive folder: \(error.localizedDescription)")
        }
    }

    @objc private func revealLatestMacReceive() {
        let state = SettingsFile.parse(url: latestMacReceiveStateURL())
        let urls = latestMacReceiveFileURLs(from: state)
        let existingURLs = existingFileURLs(from: urls)
        guard !existingURLs.isEmpty else {
            latestMacReceiveURLs = []
            latestMacReceiveTotalCount = urls.count
            updateLatestMacReceiveButtonState()
            openMacReceiveFolderWithStatusUpdate(false)
            statusLabel.stringValue = uiText("Mac Folder Opened")
            detailLabel.stringValue = uiText(urls.isEmpty
                ? "No latest received Mac file state was found yet."
                : "The latest received file was no longer found; opened the receive folder.")
            return
        }

        latestMacReceiveURLs = existingURLs
        latestMacReceiveTotalCount = urls.count
        updateLatestMacReceiveButtonState()
        NSWorkspace.shared.activateFileViewerSelecting(existingURLs)
        statusLabel.stringValue = uiText("Mac Files Revealed")
        detailLabel.stringValue = uiText(moonlightMacReceiveAvailabilityDetail(
            availableCount: existingURLs.count,
            totalCount: urls.count,
            summary: FileDropReader.dropSummary(for: existingURLs)
        ))
        if existingURLs.count < urls.count {
            pruneLatestMacReceiveState(to: existingURLs)
        }
    }

    @objc private func copyLatestMacReceive() {
        let state = SettingsFile.parse(url: latestMacReceiveStateURL())
        let urls = latestMacReceiveFileURLs(from: state)
        let existingURLs = existingFileURLs(from: urls)
        guard !existingURLs.isEmpty else {
            latestMacReceiveURLs = []
            latestMacReceiveTotalCount = urls.count
            updateLatestMacReceiveButtonState()
            statusLabel.stringValue = uiText("Copy Failed")
            detailLabel.stringValue = uiText(urls.isEmpty
                ? "No latest received Mac file state was found yet."
                : "The latest received file was no longer found.")
            return
        }

        let result = withLatestMacReceiveClipboardLock {
            restoreLatestMacReceiveToClipboard(existingURLs)
        }

        if result == .copied {
            latestMacReceiveURLs = existingURLs
            latestMacReceiveTotalCount = urls.count
            updateLatestMacReceiveButtonState()
            statusLabel.stringValue = uiText("Mac Files Copied")
            detailLabel.stringValue = uiText(moonlightMacReceiveCopyDetail(
                availableCount: existingURLs.count,
                totalCount: urls.count,
                summary: FileDropReader.dropSummary(for: existingURLs)
            ))
            if existingURLs.count < urls.count {
                pruneLatestMacReceiveState(to: existingURLs)
            }
        } else if result == .missingID {
            statusLabel.stringValue = uiText("Copy Failed")
            detailLabel.stringValue = uiText("Could not prepare the latest received files for clipboard restore.")
        } else {
            statusLabel.stringValue = uiText("Copy Failed")
            detailLabel.stringValue = uiText("Could not put the latest received files on the Mac clipboard.")
        }
    }

    private enum ReceiveClipboardRestoreResult {
        case copied
        case missingID
        case pasteboardFailed
    }

    private func restoreLatestMacReceiveToClipboard(_ urls: [URL]) -> ReceiveClipboardRestoreResult {
        if let restoredID = writeFileURLsToPasteboardUsingHelper(urls) {
            markLatestMacReceiveRestoredToClipboard(restoredID: restoredID)
            return .copied
        }

        guard let restoredID = payloadIDForFileURLs(urls) else {
            return .missingID
        }

        guard writeFileURLsToPasteboardDirectly(urls) else {
            return .pasteboardFailed
        }

        markLatestMacReceiveRestoredToClipboard(restoredID: restoredID)
        return .copied
    }

    private func writeFileURLsToPasteboardUsingHelper(_ urls: [URL]) -> String? {
        let helperURL = clipboardHelperURL()
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            return nil
        }

        let payloadURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("moonlight-companion-set-files-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: payloadURL)
        }

        let task = Process()
        let pipe = Pipe()
        task.executableURL = helperURL
        task.arguments = ["set-files", payloadURL.path] + urls.map(\.path)
        task.standardOutput = pipe
        task.standardError = Pipe()

        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return nil
        }
        guard task.terminationStatus == 0 else {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return SettingsFile.parse(text: text)["id"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func writeFileURLsToPasteboardDirectly(_ urls: [URL]) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let wroteObjects = pasteboard.writeObjects(urls.map { $0 as NSURL })
        let wroteLegacyPaths = pasteboard.setPropertyList(urls.map(\.path), forType: FileDropReader.filenamesPasteboardType)
        return wroteObjects || wroteLegacyPaths
    }

    private func markLatestMacReceiveRestoredToClipboard(restoredID: String) {
        markMacClipboardRestoreIgnored(restoredID: restoredID)

        var state = SettingsFile.parse(url: latestMacReceiveStateURL())
        guard !state.isEmpty else {
            return
        }

        state["normalized_id"] = restoredID
        if (state["windows_id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state["windows_id"] = restoredID
        }
        writeSimpleState(state, to: latestMacReceiveStateURL())
    }

    private func markMacClipboardRestoreIgnored(restoredID: String) {
        let values = [
            "id": restoredID,
            "reason": "gui-latest-mac-receive-restore"
        ]
        writeSimpleState(values, to: macClipboardIgnoreStateURL())
    }

    private func withLatestMacReceiveClipboardLock<T>(_ body: () -> T) -> T {
        let lockURL = URL(fileURLWithPath: latestMacReceiveStateURL().path + ".lock")
        try? FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? "restoring\n".write(to: lockURL, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: lockURL)
        }
        return body()
    }

    private func payloadIDForFileURLs(_ urls: [URL]) -> String? {
        let helperURL = clipboardHelperURL()
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            return nil
        }

        let payloadURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("moonlight-companion-restore-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: payloadURL)
        }

        let task = Process()
        let pipe = Pipe()
        task.executableURL = helperURL
        task.arguments = ["export-paths", payloadURL.path] + urls.map(\.path)
        task.standardOutput = pipe
        task.standardError = Pipe()

        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return nil
        }
        guard task.terminationStatus == 0 else {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return SettingsFile.parse(text: text)["id"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func clipboardHelperURL() -> URL {
        let configuredHelper = settings["MOONLIGHT_CLIPBOARD_HELPER"]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !configuredHelper.isEmpty {
            return URL(fileURLWithPath: expandedUserPath(configuredHelper))
        }

        return clipboardRuntimeDirectory().appendingPathComponent("moonclipctl")
    }

    private func clipboardRuntimeDirectory() -> URL {
        let configuredRuntime = settings["MOONLIGHT_CLIPBOARD_RUNTIME_DIR"]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !configuredRuntime.isEmpty {
            return URL(fileURLWithPath: expandedUserPath(configuredRuntime), isDirectory: true)
        }

        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MoonlightClipboardSync", isDirectory: true)
    }

    private func latestMacReceiveStateURL() -> URL {
        clipboardRuntimeDirectory().appendingPathComponent("clipboard-tcp-windows-state.txt")
    }

    private func macClipboardIgnoreStateURL() -> URL {
        clipboardRuntimeDirectory().appendingPathComponent("clipboard-mac-ignore-state.txt")
    }

    private func latestMacReceiveFileURLs(from state: [String: String]) -> [URL] {
        guard state["kind"] == "files" else {
            return []
        }

        let count = Int(state["file_paths"] ?? "") ?? Int(state["files"] ?? "") ?? 0
        guard count > 0 else {
            return []
        }

        return (1...count).compactMap { index in
            let rawPath = decodedStateValue(state["file_path_\(index)_b64"]) ??
                state["file_path_\(index)"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let path = expandedUserPath(rawPath)
            return path.isEmpty ? nil : URL(fileURLWithPath: path)
        }
    }

    private func base64StateValue(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
    }

    private func decodedStateValue(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              let data = Data(base64Encoded: value),
              let decoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        return decoded
    }

    private func existingFileURLs(from urls: [URL]) -> [URL] {
        urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    @objc private func openWindowsReceiveFolder() {
        guard saveSettings() else { return }

        setBusy(true, status: "Opening Windows Folder", detail: "Asking Windows to open the receive folder.")
        requestWindowsReceiveFolderOpen(selectLatestImport: false) { [weak self] succeeded, detail, _ in
            if detail == "cancelled" {
                self?.clearQueuedFileDrops()
                self?.setBusy(false, status: "Cancelled", detail: "Windows receive folder open was cancelled.", startQueuedDropsWhenIdle: false)
                return
            }
            if succeeded {
                self?.setBusy(false, status: "Windows Folder Opened", detail: detail)
            } else {
                self?.clearQueuedFileDrops()
                self?.setBusy(false, status: "Open Failed", detail: detail, startQueuedDropsWhenIdle: false)
                self?.showFailure("Windows receive folder opener failed.")
            }
        }
    }

    @objc private func revealLatestWindowsReceive() {
        guard saveSettings() else { return }
        loadLatestWindowsReceiveState()
        let expectedImportID = latestWindowsReceiveID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expectedImportID.isEmpty else {
            clearLatestWindowsReceiveState()
            statusLabel.stringValue = uiText("No Windows Receive")
            detailLabel.stringValue = uiText("No confirmed latest Windows receive state is available yet.")
            return
        }

        let revealDetail = latestWindowsReceiveSummary.isEmpty
            ? "Asking Windows to select the latest received item."
            : "Asking Windows to select \(latestWindowsReceiveSummary)."
        setBusy(true, status: "Revealing Windows Files", detail: revealDetail)
        let selectPaths = latestWindowsReceivePaths
        requestWindowsReceiveFolderOpen(
            selectLatestImport: selectPaths.isEmpty,
            expectedImportID: expectedImportID,
            selectPaths: selectPaths
        ) { [weak self] succeeded, detail, remainingPaths in
            if detail == "cancelled" {
                self?.clearQueuedFileDrops()
                self?.setBusy(false, status: "Cancelled", detail: "Windows receive reveal was cancelled.", startQueuedDropsWhenIdle: false)
                return
            }
            if succeeded {
                if self?.windowsReceiveRevealStateExpired(detail) == true {
                    self?.clearLatestWindowsReceiveState()
                    self?.setBusy(false, status: "Windows Receive Missing", detail: detail)
                    return
                }
                let status = detail.contains("select") ? "Windows Files Revealed" : "Windows Folder Opened"
                let partial = self?.windowsReceiveRevealStatePartiallyMissing(detail) == true
                if partial && !remainingPaths.isEmpty {
                    self?.pruneLatestWindowsReceiveState(to: remainingPaths)
                }
                let summary = self?.latestWindowsReceiveSummary ?? ""
                let resultDetail = moonlightWindowsReceiveRevealResultDetail(
                    summary: summary,
                    openerDetail: detail,
                    remainingPathCount: remainingPaths.count
                )
                self?.setBusy(false, status: status, detail: resultDetail)
            } else {
                self?.clearQueuedFileDrops()
                self?.setBusy(false, status: "Reveal Failed", detail: detail, startQueuedDropsWhenIdle: false)
                self?.showFailure("Windows receive reveal failed.")
            }
        }
    }

    @objc private func copyLatestWindowsReceive() {
        guard saveSettings() else { return }
        loadLatestWindowsReceiveState()
        let expectedImportID = latestWindowsReceiveID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expectedImportID.isEmpty else {
            clearLatestWindowsReceiveState()
            statusLabel.stringValue = uiText("No Windows Receive")
            detailLabel.stringValue = uiText("No confirmed latest Windows receive state is available yet.")
            return
        }

        let selectPaths = latestWindowsReceivePaths
        guard !selectPaths.isEmpty else {
            statusLabel.stringValue = uiText("Copy Failed")
            detailLabel.stringValue = uiText("No confirmed Windows receive paths are available for clipboard restore.")
            return
        }

        let copyDetail = latestWindowsReceiveSummary.isEmpty
            ? "Asking Windows to put the latest received item on the clipboard."
            : "Asking Windows to put \(latestWindowsReceiveSummary) on the clipboard."
        setBusy(true, status: "Copying Windows Files", detail: copyDetail)
        requestWindowsReceiveClipboardRestore(
            expectedImportID: expectedImportID,
            selectPaths: selectPaths
        ) { [weak self] succeeded, detail, remainingPaths in
            if detail == "cancelled" {
                self?.clearQueuedFileDrops()
                self?.setBusy(false, status: "Cancelled", detail: "Windows receive clipboard restore was cancelled.", startQueuedDropsWhenIdle: false)
                return
            }
            if succeeded {
                if self?.windowsReceiveRevealStateExpired(detail) == true {
                    self?.clearLatestWindowsReceiveState()
                    self?.setBusy(false, status: "Windows Receive Missing", detail: detail)
                    return
                }
                let partial = self?.windowsReceiveRevealStatePartiallyMissing(detail) == true
                if partial && !remainingPaths.isEmpty {
                    self?.pruneLatestWindowsReceiveState(to: remainingPaths, clipboardReadyOverride: "yes")
                }
                let summary = self?.latestWindowsReceiveSummary ?? ""
                let resultDetail: String
                if partial && !summary.isEmpty && !remainingPaths.isEmpty {
                    let verb = remainingPaths.count == 1 ? "is" : "are"
                    resultDetail = "\(summary) \(verb) ready on the Windows clipboard. Some received items were unavailable."
                } else if partial {
                    resultDetail = detail
                } else if summary.isEmpty {
                    resultDetail = detail
                } else {
                    resultDetail = "\(summary) is ready on the Windows clipboard."
                }
                self?.setBusy(false, status: "Windows Files Copied", detail: resultDetail)
            } else {
                self?.setBusy(false, status: "Copy Failed", detail: detail, startQueuedDropsWhenIdle: false)
            }
        }
    }

    private func windowsReceiveRevealStateExpired(_ detail: String) -> Bool {
        !windowsReceiveRevealStatePartiallyMissing(detail) &&
            (detail.contains("did not match") ||
            detail.contains("state was unavailable") ||
            detail.contains("item was unavailable") ||
            detail.contains("items were unavailable"))
    }

    private func windowsReceiveRevealStatePartiallyMissing(_ detail: String) -> Bool {
        moonlightWindowsReceiveDetailIsPartiallyMissing(detail)
    }

    private func requestWindowsReceiveClipboardRestore(
        expectedImportID: String,
        selectPaths: [String],
        completion: @escaping (Bool, String, [String]) -> Void
    ) {
        let copierURL = resourceURL.appendingPathComponent("mac/copy-windows-receive-to-clipboard.sh")
        guard FileManager.default.isExecutableFile(atPath: copierURL.path) else {
            completion(false, "Windows receive clipboard copier is missing or not executable: \(copierURL.path)", [])
            return
        }

        let task = Process()
        let pipe = Pipe()
        var arguments = [
            copierURL.path,
            "--expected-id",
            expectedImportID
        ]
        for path in selectPaths where !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            arguments.append(contentsOf: ["--select-path", path])
        }
        configureCancellableTransferTask(task, scriptURL: copierURL, arguments: Array(arguments.dropFirst()))
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        environment["MOONLIGHT_COPY_MACHINE_OUTPUT"] = "yes"
        applySelectedHostEnvironment(to: &environment)
        task.environment = environment

        task.terminationHandler = { [weak self] task in
            let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: outputData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let output = moonlightParseWindowsReceiveClipboardRestoreOutput(
                text,
                fallbackDetail: "Windows clipboard restore exited with status \(task.terminationStatus)."
            )
            DispatchQueue.main.async {
                let cancelled = self?.consumeTransferCancellation(for: task) == true
                if self?.transferProcess === task {
                    self?.transferProcess = nil
                }
                if cancelled {
                    completion(false, "cancelled", [])
                    return
                }
                completion(task.terminationStatus == 0, output.detail, output.remainingPaths)
            }
        }

        do {
            try task.run()
            transferProcess = task
        } catch {
            completion(false, error.localizedDescription, [])
        }
    }

    private func requestWindowsReceiveFolderOpen(
        selectLatestImport: Bool,
        expectedImportID: String? = nil,
        selectPaths: [String] = [],
        completion: @escaping (Bool, String, [String]) -> Void
    ) {
        let openerURL = resourceURL.appendingPathComponent("mac/open-windows-receive-folder.sh")
        guard FileManager.default.isExecutableFile(atPath: openerURL.path) else {
            completion(false, "Windows receive folder opener is missing or not executable: \(openerURL.path)", [])
            return
        }

        let task = Process()
        let pipe = Pipe()
        var arguments = [openerURL.path]
        if selectLatestImport {
            arguments.append("--latest-import")
        }
        if let expectedImportID,
           !expectedImportID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            arguments.append(contentsOf: ["--expected-id", expectedImportID])
        }
        for path in selectPaths where !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            arguments.append(contentsOf: ["--select-path", path])
        }
        configureCancellableTransferTask(task, scriptURL: openerURL, arguments: Array(arguments.dropFirst()))
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        environment["MOONLIGHT_OPEN_MACHINE_OUTPUT"] = "yes"
        applySelectedHostEnvironment(to: &environment)
        task.environment = environment

        task.terminationHandler = { [weak self] task in
            let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: outputData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let output = moonlightParseWindowsReceiveFolderOpenOutput(
                text,
                fallbackDetail: "Windows folder opener exited with status \(task.terminationStatus)."
            )
            DispatchQueue.main.async {
                let cancelled = self?.consumeTransferCancellation(for: task) == true
                if self?.transferProcess === task {
                    self?.transferProcess = nil
                }
                if cancelled {
                    completion(false, "cancelled", [])
                    return
                }
                completion(task.terminationStatus == 0, output.detail, output.remainingPaths)
            }
        }

        do {
            try task.run()
            transferProcess = task
        } catch {
            completion(false, error.localizedDescription, [])
        }
    }

    @objc private func testFileTransfer() {
        guard saveSettings() else { return }

        let testURL = resourceURL.appendingPathComponent("mac/test-file-transfer.sh")
        guard FileManager.default.isExecutableFile(atPath: testURL.path) else {
            fail("File transfer test is missing or not executable: \(testURL.path)")
            return
        }

        output = Data()
        testTransferLineBuffer = ""
        setBusy(true, status: "Testing Transfer", detail: "Checking Mac -> Windows and Windows -> Mac file transfer.")

        let task = Process()
        let pipe = Pipe()
        configureCancellableTransferTask(task, scriptURL: testURL)
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        applySelectedHostEnvironment(to: &environment)
        task.environment = environment

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.appendTestTransferOutput(data)
            }
        }

        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                pipe.fileHandleForReading.readabilityHandler = nil
                if self?.consumeTransferCancellation(for: task) == true {
                    self?.transferProcess = nil
                    self?.setBusy(false, status: "Cancelled", detail: "File transfer test was cancelled.", startQueuedDropsWhenIdle: false)
                    return
                }
                self?.transferProcess = nil
                let text = String(data: self?.output ?? Data(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = text?.isEmpty == false ? text! : "File transfer test exited with status \(task.terminationStatus)."
                if task.terminationStatus == 0 {
                    self?.setBusy(false, status: "Transfer OK", detail: detail)
                } else {
                    self?.clearQueuedFileDrops()
                    self?.setBusy(false, status: "Transfer Failed", detail: detail, startQueuedDropsWhenIdle: false)
                    self?.showFailure("File transfer test failed.")
                }
            }
        }

        do {
            try task.run()
            transferProcess = task
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func expandedUserPath(_ rawPath: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let expanded = rawPath
            .replacingOccurrences(of: "${HOME}", with: home)
            .replacingOccurrences(of: "$HOME", with: home)
        return (expanded as NSString).expandingTildeInPath
    }

    @objc private func toggleMoonlightDropStrip() {
        guard saveSettings() else { return }
        if let panel = dropStripWindow, panel.isVisible {
            panel.orderOut(nil)
            dropStripButton.title = uiText("Show Moonlight Drop Strip")
            return
        }
        showMoonlightDropStrip()
    }

    @objc private func toggleMoonlightDropOverlay() {
        guard saveSettings() else { return }
        if let panel = dropOverlayWindow, panel.isVisible {
            hideMoonlightDropOverlay()
            return
        }
        showMoonlightDropOverlay(manual: true)
    }

    private func updateDropOverlayMonitor() {
        dropOverlayTimer?.invalidate()
        dropOverlayTimer = nil

        guard settings.bool("MOONLIGHT_TRANSFER_DROP_OVERLAY") else {
            if !dropOverlayManuallyShown {
                hideMoonlightDropOverlay()
            }
            return
        }

        let timer = Timer(timeInterval: dropOverlayRefreshInterval, repeats: true) { [weak self] _ in
            self?.refreshDropOverlayForFileDrag()
        }
        dropOverlayTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshDropOverlayForFileDrag() {
        guard !dropOverlayManuallyShown else {
            if dropOverlayWindow?.isVisible == true {
                positionDropOverlay()
            }
            return
        }

        if shouldShowDropOverlayForCurrentDrag() {
            showMoonlightDropOverlay(manual: false)
        } else if dropOverlayWindow?.isVisible == true {
            hideMoonlightDropOverlay()
        }
    }

    private func shouldShowDropOverlayForCurrentDrag() -> Bool {
        guard settings.bool("MOONLIGHT_TRANSFER_DROP_OVERLAY") else {
            resetDropOverlayDragTracking()
            return false
        }

        let dragPasteboard = NSPasteboard(name: .drag)
        let currentPasteboardChangeCount = dragPasteboard.changeCount
        guard (NSEvent.pressedMouseButtons & 1) == 1,
              let moonlightFrame = moonlightWindowFrame() else {
            dropOverlayLastIdlePasteboardChangeCount = currentPasteboardChangeCount
            resetDropOverlayDragTracking()
            return false
        }

        let mouseLocation = NSEvent.mouseLocation
        let frontmostName = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        let now = Date()
        let mouseIsOverMoonlight = mouseIsOverUnobscuredMoonlightWindow(
            at: mouseLocation,
            fallbackFrame: moonlightFrame
        )

        if dropOverlayDragCaptured {
            let hasCurrentFileDrag = dropOverlayDragPasteboardChangeCount.map {
                FileDropReader.hasNewFileDropContent(from: dragPasteboard, since: $0)
            } ?? false
            if hasCurrentFileDrag {
                dropOverlayLastFileDragAt = now
            }
            return mouseIsOverMoonlight &&
                (hasCurrentFileDrag || now.timeIntervalSince(dropOverlayLastFileDragAt) <= dropOverlayFileDragGraceInterval)
        }

        if dropOverlayMouseDownLocation == nil {
            dropOverlayMouseDownLocation = mouseLocation
            dropOverlayDragPasteboardChangeCount = dropOverlayLastIdlePasteboardChangeCount ?? currentPasteboardChangeCount
            dropOverlayMouseDownFrontmostName = frontmostName
            dropOverlayMouseDownAt = now
            return false
        }

        if dropOverlayMouseDownFrontmostName == "Moonlight" || dropOverlayMouseDownFrontmostName == "Moonlight Companion" {
            return false
        }

        guard now.timeIntervalSince(dropOverlayMouseDownAt) >= 0.10,
              let mouseDownLocation = dropOverlayMouseDownLocation,
              distance(from: mouseDownLocation, to: mouseLocation) >= 18 else {
            return false
        }

        guard mouseIsOverMoonlight else {
            return false
        }

        let hasCurrentFileDrag = dropOverlayDragPasteboardChangeCount.map {
            FileDropReader.hasNewFileDropContent(from: dragPasteboard, since: $0)
        } ?? false
        if hasCurrentFileDrag {
            dropOverlayDragCaptured = true
            dropOverlayLastFileDragAt = now
            return true
        }
        return false
    }

    private func resetDropOverlayDragTracking() {
        dropOverlayMouseDownLocation = nil
        dropOverlayDragPasteboardChangeCount = nil
        dropOverlayMouseDownFrontmostName = ""
        dropOverlayMouseDownAt = .distantPast
        dropOverlayDragCaptured = false
        dropOverlayLastFileDragAt = .distantPast
    }

    private func distance(from start: NSPoint, to end: NSPoint) -> CGFloat {
        let dx = end.x - start.x
        let dy = end.y - start.y
        return sqrt(dx * dx + dy * dy)
    }

    private func showMoonlightDropOverlay(manual: Bool) {
        if manual {
            dropOverlayManuallyShown = true
        }
        guard let moonlightFrame = moonlightWindowFrame() else {
            if manual {
                fail("Moonlight window was not found.")
            }
            return
        }

        if dropOverlayWindow == nil {
            let panel = NSPanel(
                contentRect: moonlightFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.title = uiText("Moonlight Drop Overlay")
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.hasShadow = false
            panel.backgroundColor = .clear
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.delegate = self

            let overlayView = MoonlightDropOverlayView(frame: NSRect(origin: .zero, size: moonlightFrame.size))
            overlayView.delegate = self
            panel.contentView = overlayView
            dropOverlayWindow = panel
        }

        positionDropOverlay(frame: moonlightFrame)
        dropOverlayWindow?.level = manual ? .statusBar : .normal
        if manual {
            dropOverlayWindow?.orderFrontRegardless()
        } else if let moonlightWindowNumber = moonlightWindowNumber() {
            dropOverlayWindow?.order(.above, relativeTo: moonlightWindowNumber)
        } else {
            dropOverlayWindow?.orderOut(nil)
            return
        }
        dropOverlayButton.title = uiText("Hide Moonlight Drop Overlay")
    }

    private func hideMoonlightDropOverlay() {
        dropOverlayManuallyShown = false
        resetDropOverlayDragTracking()
        dropOverlayWindow?.orderOut(nil)
        dropOverlayButton?.title = uiText("Show Moonlight Drop Overlay")
    }

    private func positionDropOverlay(frame: NSRect? = nil) {
        guard let panel = dropOverlayWindow else { return }
        let targetFrame = frame ?? moonlightWindowFrame()
        guard let targetFrame else { return }
        panel.setFrame(targetFrame, display: true)
        if let overlayView = panel.contentView as? MoonlightDropOverlayView {
            overlayView.frame = NSRect(origin: .zero, size: targetFrame.size)
        }
    }

    private func showMoonlightDropStrip() {
        if dropStripWindow == nil {
            let size = NSSize(width: 260, height: 92)
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            panel.title = uiText("Moonlight Drop")
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.delegate = self

            let dropView = FileDropView(
                title: uiText("Drop to Windows"),
                detail: uiText("Release files here"),
                source: .moonlightSurface,
                width: size.width - 24,
                height: size.height - 28
            )
            dropView.delegate = self
            let content = NSView(frame: NSRect(origin: .zero, size: size))
            content.addSubview(dropView)
            panel.contentView = content
            NSLayoutConstraint.activate([
                dropView.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                dropView.centerYAnchor.constraint(equalTo: content.centerYAnchor)
            ])
            dropStripWindow = panel
        }

        positionDropStrip()
        dropStripWindow?.orderFront(nil)
        dropStripButton.title = uiText("Hide Moonlight Drop Strip")
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else {
            return
        }
        if let strip = dropStripWindow, closingWindow === strip {
            dropStripWindow = nil
            dropStripButton?.title = uiText("Show Moonlight Drop Strip")
        }
        if let overlay = dropOverlayWindow, closingWindow === overlay {
            dropOverlayWindow = nil
            dropOverlayManuallyShown = false
            dropOverlayButton?.title = uiText("Show Moonlight Drop Overlay")
        }
        if let hostManagerWindow, closingWindow === hostManagerWindow {
            self.hostManagerWindow = nil
            hostManagerPopup = nil
            hostEditorFields.removeAll()
            hostInternetCheckbox = nil
            editingHostAddress = nil
        }
        if let liveLogWindow, closingWindow === liveLogWindow {
            self.liveLogWindow = nil
            liveLogTextView = nil
            commandInputField = nil
            liveLogOffsets.removeAll()
            liveLogFileIdentities.removeAll()
            liveLogLineBuffers.removeAll()
            liveLogEntries.removeAll()
            liveLogLastTimestampBySource.removeAll()
            liveLogTimer?.invalidate()
            liveLogTimer = nil
        }
    }

    private func positionDropStrip() {
        guard let panel = dropStripWindow else { return }

        let panelSize = panel.frame.size
        let moonlightFrame = moonlightWindowFrame()
        let targetFrame: NSRect
        if let moonlightFrame {
            targetFrame = NSRect(
                x: moonlightFrame.maxX - panelSize.width - 16,
                y: moonlightFrame.maxY - panelSize.height - 44,
                width: panelSize.width,
                height: panelSize.height
            )
        } else {
            let visibleFrame = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? .zero
            targetFrame = NSRect(
                x: visibleFrame.maxX - panelSize.width - 18,
                y: visibleFrame.midY - panelSize.height / 2,
                width: panelSize.width,
                height: panelSize.height
            )
        }

        panel.setFrame(clampedFrame(targetFrame, near: moonlightFrame), display: true)
    }

    private func moonlightWindowFrame() -> NSRect? {
        moonlightWindowFrameFromCoreGraphics() ?? moonlightWindowFrameFromSystemEvents()
    }

    private func moonlightWindowNumber() -> Int? {
        guard let windowInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        let moonlightPIDs = Set(moonlightApplications().map(\.processIdentifier))
        for info in windowInfo {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  moonlightPIDs.contains(ownerPID),
                  (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  let windowNumber = info[kCGWindowNumber as String] as? Int else {
                continue
            }
            return windowNumber
        }
        return nil
    }

    private func mouseIsOverUnobscuredMoonlightWindow(at point: NSPoint, fallbackFrame: NSRect) -> Bool {
        guard fallbackFrame.contains(point),
              let windowInfo = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]] else {
            return false
        }

        let moonlightPIDs = Set(moonlightApplications().map(\.processIdentifier))
        let overlayWindowNumber = dropOverlayWindow?.windowNumber

        // CGWindowListCopyWindowInfo is ordered from front to back. The first
        // visible window containing the pointer is therefore the one that can
        // actually receive the drag at that location.
        for info in windowInfo {
            guard (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let boundsValue = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsValue),
                  let frame = appKitFrameFromTopLeftFrame(
                      x: Double(bounds.origin.x),
                      y: Double(bounds.origin.y),
                      width: Double(bounds.width),
                      height: Double(bounds.height)
                  ),
                  frame.contains(point) else {
                continue
            }

            if let overlayWindowNumber,
               (info[kCGWindowNumber as String] as? Int) == overlayWindowNumber {
                return true
            }

            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t else {
                return false
            }
            return moonlightPIDs.contains(ownerPID)
        }

        return false
    }

    private func moonlightWindowFrameFromCoreGraphics() -> NSRect? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        for window in windows {
            guard (window[kCGWindowOwnerName as String] as? String) == "Moonlight",
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  bounds.width >= 200,
                  bounds.height >= 200 else {
                continue
            }
            return appKitFrameFromTopLeftFrame(
                x: Double(bounds.origin.x),
                y: Double(bounds.origin.y),
                width: Double(bounds.width),
                height: Double(bounds.height)
            )
        }
        return nil
    }

    private func moonlightWindowFrameFromSystemEvents() -> NSRect? {
        let script = """
        tell application "System Events"
            set moonProcesses to processes whose name is "Moonlight"
            if (count of moonProcesses) is 0 then return ""
            tell item 1 of moonProcesses
                if (count of windows) is 0 then return ""
                set windowPosition to position of window 1
                set windowSize to size of window 1
                return (item 1 of windowPosition as text) & "," & (item 2 of windowPosition as text) & "," & (item 1 of windowSize as text) & "," & (item 2 of windowSize as text)
            end tell
        end tell
        """
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        guard process.terminationStatus == 0 else {
            return nil
        }

        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let rawText = String(data: output, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawText.isEmpty else {
            return nil
        }

        let parts = rawText.split(separator: ",").compactMap {
            Double(String($0).trimmingCharacters(in: .whitespaces))
        }
        guard parts.count == 4 else {
            return nil
        }

        return appKitFrameFromTopLeftFrame(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }

    private func appKitFrameFromTopLeftFrame(x: Double, y: Double, width: Double, height: Double) -> NSRect? {
        guard let mainHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }
        return NSRect(x: x, y: mainHeight - y - height, width: width, height: height)
    }

    private func clampedFrame(_ frame: NSRect, near reference: NSRect?) -> NSRect {
        let point = reference.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else {
            return frame
        }

        let minX = visibleFrame.minX + 8
        let maxX = visibleFrame.maxX - frame.width - 8
        let minY = visibleFrame.minY + 8
        let maxY = visibleFrame.maxY - frame.height - 8
        let x = min(max(frame.minX, minX), maxX)
        let y = min(max(frame.minY, minY), maxY)
        return NSRect(x: x, y: y, width: frame.width, height: frame.height)
    }

    private func sendFilesToWindows(_ urls: [URL], source: FileDropSource, cleanupURLs: [URL] = []) {
        guard !urls.isEmpty else { return }
        guard saveSettings() else {
            cleanupTemporaryDropURLs(cleanupURLs)
            return
        }
        let pasteAfterSend = shouldPasteAfterSend(for: source)
        let summary = fileTransferSummary(for: urls)

        let senderURL = resourceURL.appendingPathComponent("mac/send-files-to-windows.sh")
        guard FileManager.default.isExecutableFile(atPath: senderURL.path) else {
            cleanupTemporaryDropURLs(cleanupURLs)
            fail("File sender is missing or not executable: \(senderURL.path)")
            return
        }

        output = Data()
        transferProgressLineBuffer = ""
        setBusy(true, status: "Sending Files", detail: "Sending \(summary.detail) to Windows.")
        let transferResultStateURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("moonlight-companion-send-\(UUID().uuidString).state")

        let task = Process()
        let pipe = Pipe()
        configureCancellableTransferTask(task, scriptURL: senderURL, arguments: urls.map(\.path))
        task.currentDirectoryURL = resourceURL
        task.standardOutput = pipe
        task.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["MOONLIGHT_COMPANION_CONFIG"] = SettingsFile.userURL.path
        environment["MOONLIGHT_TRANSFER_RESULT_STATE"] = transferResultStateURL.path
        environment["MOONLIGHT_TRANSFER_PROGRESS_EVENTS"] = "yes"
        applySelectedHostEnvironment(to: &environment)
        if pasteAfterSend || settings.bool("MOONLIGHT_TRANSFER_REVEAL_WINDOWS_DIR") {
            environment["MOONLIGHT_TRANSFER_CONFIRM_TIMEOUT_MS"] = "8000"
        }
        task.environment = environment

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                self?.appendTransferOutput(data, progressStatus: "Sending Files")
            }
        }

        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                pipe.fileHandleForReading.readabilityHandler = nil
                if self?.consumeTransferCancellation(for: task) == true {
                    self?.transferProcess = nil
                    try? FileManager.default.removeItem(at: transferResultStateURL)
                    self?.cleanupTemporaryDropURLs(cleanupURLs)
                    self?.setBusy(false, status: "Cancelled", detail: "\(summary.detail) send was cancelled.", startQueuedDropsWhenIdle: false)
                    return
                }
                self?.transferProcess = nil
                let text = self?.filteredTransferOutputText()
                self?.cleanupTemporaryDropURLs(cleanupURLs)
                if task.terminationStatus == 0 {
                    let transferResult = SettingsFile.parse(url: transferResultStateURL)
                    try? FileManager.default.removeItem(at: transferResultStateURL)
                    self?.recordLatestWindowsReceiveState(transferResult)
                    var detail = text?.isEmpty == false ? text! : "\(summary.detail) sent to Windows."
                    let importConfirmed = self?.windowsImportConfirmed(transferResult) == true
                    let clipboardReady = self?.windowsClipboardReady(transferResult) == true
                    var pasteSummary = importConfirmed
                        ? (clipboardReady ? "Ready on the Windows clipboard." : "Copied to the Windows receive folder.")
                        : "Windows import confirmation is pending."
                    if pasteAfterSend && importConfirmed && clipboardReady {
                        let allowActivation = self?.settings.bool("MOONLIGHT_TRANSFER_ACTIVATE_MOONLIGHT_FOR_PASTE") == true
                        switch self?.pasteIntoMoonlight(allowActivation: allowActivation) ?? .failed {
                        case .pasted:
                            pasteSummary = "Pasted into Moonlight."
                            detail += " Sent Ctrl+V to Moonlight."
                        case .skippedNotFocused:
                            pasteSummary = "Ready on the Windows clipboard; Moonlight was not focused, so Companion did not bring it forward."
                            detail += " Skipped Ctrl+V because Moonlight was not focused."
                        case .failed:
                            pasteSummary = "Ready on the Windows clipboard; paste shortcut failed."
                            detail += " Could not send Ctrl+V to Moonlight."
                        }
                    } else if pasteAfterSend && importConfirmed {
                        pasteSummary = "Copied to the Windows receive folder; Windows clipboard handoff was unavailable."
                        detail += " Skipped Ctrl+V because Windows clipboard handoff was unavailable."
                    } else if pasteAfterSend {
                        pasteSummary = "Windows import confirmation is pending; paste manually after it lands."
                        detail += " Skipped Ctrl+V because Windows import confirmation is pending."
                    }
                    self?.notifyMoonlightDropIfNeeded(source: source, title: "Files sent to Windows", body: "\(summary.notification) transferred. \(pasteSummary)")
                    if self?.settings.bool("MOONLIGHT_TRANSFER_REVEAL_WINDOWS_DIR") == true && importConfirmed {
                        self?.setBusy(true, status: "Opening Windows Folder", detail: "\(detail) Opening Windows receive result.")
                        self?.requestWindowsReceiveFolderOpen(
                            selectLatestImport: true,
                            expectedImportID: transferResult["id"],
                            selectPaths: self?.latestWindowsImportedPaths(from: transferResult) ?? []
                        ) { [weak self] succeeded, openDetail, remainingPaths in
                            if openDetail == "cancelled" {
                                self?.clearQueuedFileDrops()
                                self?.setBusy(false, status: "Cancelled", detail: "Windows receive reveal was cancelled.", startQueuedDropsWhenIdle: false)
                                return
                            }
                            let expired = self?.windowsReceiveRevealStateExpired(openDetail) == true
                            if expired {
                                self?.clearLatestWindowsReceiveState()
                            } else if succeeded {
                                var revealedResult = transferResult
                                if self?.windowsReceiveRevealStatePartiallyMissing(openDetail) == true,
                                   !remainingPaths.isEmpty {
                                    revealedResult["imported_paths"] = "\(remainingPaths.count)"
                                    revealedResult["imported_names_b64"] = ""
                                    for (index, path) in remainingPaths.enumerated() {
                                        revealedResult["imported_path_\(index + 1)"] = path
                                        revealedResult["imported_path_\(index + 1)_b64"] = self?.base64StateValue(path) ?? ""
                                    }
                                }
                                if (Int(revealedResult["imported_paths"] ?? "") ?? 0) <= 0 {
                                    revealedResult["imported_paths"] = "1"
                                }
                                let revealConfirmation = revealedResult["confirmation"] ?? ""
                                if revealConfirmation.isEmpty || revealConfirmation == "pending" {
                                    revealedResult["confirmation"] = "windows-reveal"
                                }
                                self?.recordLatestWindowsReceiveState(revealedResult)
                            }
                            var revealSummary = self?.windowsImportSummary(transferResult) ?? ""
                            if revealSummary.isEmpty {
                                revealSummary = summary.detail
                            }
                            let revealPathCount = remainingPaths.isEmpty
                                ? (self?.latestWindowsImportedPaths(from: transferResult).count ?? 0)
                                : remainingPaths.count
                            let suffix = moonlightWindowsReceiveAutoRevealSuffix(
                                summary: revealSummary,
                                openerDetail: openDetail,
                                remainingPathCount: revealPathCount,
                                succeeded: succeeded,
                                expired: expired
                            )
                            self?.setBusy(false, status: "Files Sent", detail: detail + suffix)
                        }
                    } else {
                        if self?.settings.bool("MOONLIGHT_TRANSFER_REVEAL_WINDOWS_DIR") == true {
                            detail += " Skipped Windows reveal because import confirmation is pending."
                        }
                        self?.setBusy(false, status: "Files Sent", detail: detail)
                    }
                } else {
                    try? FileManager.default.removeItem(at: transferResultStateURL)
                    let detail = text?.isEmpty == false ? text! : "File sender exited with status \(task.terminationStatus)."
                    self?.notifyMoonlightDropIfNeeded(source: source, title: "File transfer failed", body: detail)
                    self?.clearQueuedFileDrops()
                    self?.setBusy(false, status: "Send Failed", detail: detail, startQueuedDropsWhenIdle: false)
                    self?.showFailure("File sender exited with status \(task.terminationStatus).")
                }
            }
        }

        do {
            try task.run()
            transferProcess = task
        } catch {
            cleanupTemporaryDropURLs(cleanupURLs)
            notifyMoonlightDropIfNeeded(source: source, title: "File transfer failed", body: error.localizedDescription)
            fail(error.localizedDescription)
        }
    }

    private func cleanupTemporaryDropURLs(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func cleanupStalePromisedDropDirectories(now: Date = Date()) {
        let fm = FileManager.default
        let tempURL = fm.temporaryDirectory
        guard let items = try? fm.contentsOfDirectory(
            at: tempURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for item in items where item.lastPathComponent.hasPrefix("moonlight-promised-drop-") {
            guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey]),
                  values.isDirectory == true else {
                continue
            }
            let referenceDate = values.contentModificationDate ?? values.creationDate
            guard let referenceDate,
                  now.timeIntervalSince(referenceDate) >= stalePromisedDropAge else {
                continue
            }
            try? fm.removeItem(at: item)
        }
    }

    private func receivePromisedFilesToWindows(_ receivers: [NSFilePromiseReceiver], source: FileDropSource) {
        guard !receivers.isEmpty else { return }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("moonlight-promised-drop-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            fail("Could not prepare promised file drop: \(error.localizedDescription)")
            return
        }

        let wasAlreadyBusy = isBusy || transferProcess != nil
        let itemText = receivers.count == 1 ? "1 promised item" : "\(receivers.count) promised items"
        if wasAlreadyBusy {
            appendQueuedDropNotice("Preparing \(itemText) from the drop; it will send after the current operation.")
        } else {
            setBusy(true, status: "Preparing Drop", detail: "Receiving \(itemText) from the source app.")
        }

        let operationQueue = OperationQueue()
        operationQueue.name = "Moonlight Companion promised file receiver"
        operationQueue.maxConcurrentOperationCount = min(max(receivers.count, 1), 4)
        let session = PromisedFileDropSession(destination: destination, operationQueue: operationQueue)
        promisedFileDropSessions.append(session)
        updateCancelTransferButtonState()
        let group = DispatchGroup()
        let lock = NSLock()
        var promisedURLs = Array<URL?>(repeating: nil, count: receivers.count)
        var errors: [String] = []

        for (index, receiver) in receivers.enumerated() {
            group.enter()
            receiver.receivePromisedFiles(
                atDestination: destination,
                options: [:],
                operationQueue: operationQueue
            ) { url, error in
                lock.lock()
                promisedURLs[index] = url
                if let error {
                    errors.append(error.localizedDescription)
                }
                lock.unlock()
                group.leave()
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            self.promisedFileDropSessions.removeAll { $0 === session }
            self.updateCancelTransferButtonState()
            if session.cancelled {
                self.cleanupTemporaryDropURLs([destination])
                return
            }
            let urls = promisedURLs.compactMap { $0 }
            if !errors.isEmpty || urls.count != receivers.count {
                self.cleanupTemporaryDropURLs([destination])
                let detail = self.promisedFileDropFailureDetail(
                    receivedCount: urls.count,
                    expectedCount: receivers.count,
                    errors: errors
                )
                self.reportPromisedFileDropFailure(detail, source: source, wasAlreadyBusy: wasAlreadyBusy)
                return
            }
            guard !urls.isEmpty else {
                self.cleanupTemporaryDropURLs([destination])
                let detail = "The source app did not provide any promised files."
                self.reportPromisedFileDropFailure(detail, source: source, wasAlreadyBusy: wasAlreadyBusy)
                return
            }

            if !wasAlreadyBusy {
                self.setBusy(false, status: "Drop Ready", detail: FileDropReader.dropSummary(for: urls), startQueuedDropsWhenIdle: false)
            }

            if self.queueFileDropIfBusy(urls, source: source, cleanupURLs: [destination]) {
                return
            }
            self.sendFilesToWindows(urls, source: source, cleanupURLs: [destination])
        }
    }

    private func reportPromisedFileDropFailure(_ detail: String, source: FileDropSource, wasAlreadyBusy: Bool) {
        notifyMoonlightDropIfNeeded(source: source, title: "File transfer failed", body: detail)
        let stillBusy = isBusy || transferProcess != nil
        if wasAlreadyBusy && stillBusy {
            return
        }

        setBusy(false, status: "Drop Failed", detail: detail, startQueuedDropsWhenIdle: false)
        showFailure("Promised file drop failed.")
    }

    private func promisedFileDropFailureDetail(receivedCount: Int, expectedCount: Int, errors: [String]) -> String {
        let missingCount = max(expectedCount - receivedCount, 0)
        var detail = expectedCount == 1
            ? "Could not prepare the promised file from the source app."
            : "Could not prepare all \(expectedCount) promised files from the source app."
        if missingCount > 0 {
            detail += " \(missingCount) item(s) were not provided."
        }
        if let firstError = errors.first?.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstError.isEmpty {
            detail += " \(firstError)"
        }
        return detail
    }

    private struct TransferSummary {
        let detail: String
        let notification: String
    }

    private func fileTransferSummary(for urls: [URL]) -> TransferSummary {
        let itemNames = urls.map { url in
            url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
        }
        let itemText = itemNames.count == 1 ? "1 item" : "\(itemNames.count) items"
        let sizeText = quickTransferSizeText(for: urls)
        let namesText = summarizedNames(itemNames)
        let detail = sizeText.map { "\(itemText) (\($0)): \(namesText)" }
            ?? "\(itemText): \(namesText)"
        let notification = sizeText.map { "\(itemText) (\($0))" } ?? itemText
        return TransferSummary(detail: detail, notification: notification)
    }

    private func quickTransferSizeText(for urls: [URL]) -> String? {
        var total: UInt64 = 0
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                return nil
            }
            if isDirectory.boolValue {
                return nil
            }
            total += fileByteCount(url)
        }
        return formattedByteCount(total)
    }

    private func summarizedNames(_ names: [String]) -> String {
        moonlightSummarizedNames(names)
    }

    private func formattedByteCount(_ bytes: UInt64) -> String {
        let cappedBytes = min(bytes, UInt64(Int64.max))
        return ByteCountFormatter.string(fromByteCount: Int64(cappedBytes), countStyle: .file)
    }

    private func fileByteCount(_ url: URL) -> UInt64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return UInt64(values?.fileSize ?? 0)
    }

    private func shouldPasteAfterSend(for source: FileDropSource) -> Bool {
        switch source {
        case .moonlightSurface:
            return settings.bool("MOONLIGHT_TRANSFER_SCREEN_DROP_AUTO_PASTE")
        case .companion:
            return settings.bool("MOONLIGHT_TRANSFER_AUTO_PASTE")
        }
    }

    private enum MoonlightPasteResult {
        case pasted
        case skippedNotFocused
        case failed
    }

    private func pasteIntoMoonlight(allowActivation: Bool) -> MoonlightPasteResult {
        if !allowActivation && !moonlightIsFrontmost() {
            return .skippedNotFocused
        }

        let script: String
        if allowActivation {
            script = """
            tell application "Moonlight" to activate
            delay 0.15
            tell application "System Events"
                keystroke "v" using control down
            end tell
            """
        } else {
            script = """
            tell application "System Events"
                keystroke "v" using control down
            end tell
            """
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", script]
        task.standardOutput = Pipe()
        task.standardError = Pipe()

        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0 ? .pasted : .failed
        } catch {
            return .failed
        }
    }

    private func moonlightIsFrontmost() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return false
        }
        if app.localizedName == "Moonlight" {
            return true
        }
        return app.bundleURL?.lastPathComponent == "Moonlight.app"
    }

    private func notifyMoonlightDropIfNeeded(source: FileDropSource, title: String, body: String) {
        guard source == .moonlightSurface,
              settings.bool("MOONLIGHT_TRANSFER_NOTIFY") else {
            return
        }

        let script = """
        on run argv
            display notification (item 2 of argv) with title "Moonlight Companion" subtitle (item 1 of argv)
        end run
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", script, title, body]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        try? task.run()
    }

    @objc private func openAccessibilitySettings() {
        requestKeyboardHelperPermissions()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func requestKeyboardHelperPermissions() {
        let helperURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Moonlight Caps Lock Hangul.app")
        guard FileManager.default.fileExists(atPath: helperURL.path) else {
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--request-permissions"]
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                self?.detailLabel.stringValue = uiText("Could not request keyboard helper permission: \(error.localizedDescription)")
            }
        }
    }

    @objc private func quit() {
        commandServer?.stop()
        process?.terminate()
        transferProcess?.terminate()
        _ = cancelPromisedFileDrops()
        latestMacReceiveTimer?.invalidate()
        latestWindowsReceiveTimer?.invalidate()
        macFileClipboardFailureTimer?.invalidate()
        windowsFileClipboardFailureTimer?.invalidate()
        dropOverlayTimer?.invalidate()
        dropOverlayWindow?.close()
        dropStripWindow?.close()
        NSApp.terminate(nil)
    }
}

extension AppDelegate: FileDropViewDelegate {
    func fileDropViewDidReceive(_ urls: [URL], source: FileDropSource) {
        hideMoonlightDropOverlay()
        if queueFileDropIfBusy(urls, source: source) {
            return
        }
        sendFilesToWindows(urls, source: source)
    }

    func fileDropViewDidReceiveFilePromises(_ receivers: [NSFilePromiseReceiver], source: FileDropSource) {
        hideMoonlightDropOverlay()
        receivePromisedFilesToWindows(receivers, source: source)
    }
}

protocol FileDropViewDelegate: AnyObject {
    func fileDropViewDidReceive(_ urls: [URL], source: FileDropSource)
    func fileDropViewDidReceiveFilePromises(_ receivers: [NSFilePromiseReceiver], source: FileDropSource)
}

enum FileDropSource {
    case companion
    case moonlightSurface
}

enum FileDropReader {
    static let filenamesPasteboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    static let urlPasteboardTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        .URL
    ]
    static let fileReferenceTextPasteboardTypes: [NSPasteboard.PasteboardType] = [
        .string,
        NSPasteboard.PasteboardType("public.text")
    ]
    static let filePromisePasteboardTypes = NSFilePromiseReceiver.readableDraggedTypes.map {
        NSPasteboard.PasteboardType($0)
    }
    static let readablePasteboardTypes = urlPasteboardTypes + fileReferenceTextPasteboardTypes + [filenamesPasteboardType] + filePromisePasteboardTypes

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var urls: [URL] = []

        if let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) {
            urls.append(contentsOf: objects.compactMap { url(from: $0) })
        }

        if let items = pasteboard.pasteboardItems {
            urls.append(contentsOf: items.flatMap { item -> [URL] in
                for type in urlPasteboardTypes {
                    guard let value = item.string(forType: type),
                          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        continue
                    }
                    return fileURLs(fromPasteboardString: value, requireEveryLineToBeFile: false)
                }
                for type in fileReferenceTextPasteboardTypes {
                    guard let value = item.string(forType: type),
                          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        continue
                    }
                    return fileURLs(fromPasteboardString: value, requireEveryLineToBeFile: true)
                }
                return []
            })
        }

        urls.append(contentsOf: urlPasteboardTypes.flatMap { type -> [URL] in
            guard let value = pasteboard.string(forType: type) else {
                return []
            }
            return fileURLs(fromPasteboardString: value, requireEveryLineToBeFile: false)
        })

        urls.append(contentsOf: fileReferenceTextPasteboardTypes.flatMap { type -> [URL] in
            guard let value = pasteboard.string(forType: type) else {
                return []
            }
            return fileURLs(fromPasteboardString: value, requireEveryLineToBeFile: true)
        })

        if let paths = pasteboard.propertyList(forType: filenamesPasteboardType) as? [String] {
            urls.append(contentsOf: paths.map { URL(fileURLWithPath: $0) })
        }

        var seenPaths = Set<String>()
        return urls.compactMap { candidate in
            guard candidate.isFileURL else {
                return nil
            }
            let url = candidate.standardizedFileURL
            let path = url.path
            guard !seenPaths.contains(path) else {
                return nil
            }
            seenPaths.insert(path)
            return url
        }
    }

    private static func fileURLs(fromPasteboardString value: String, requireEveryLineToBeFile: Bool) -> [URL] {
        var urls: [URL] = []
        for part in value.split(whereSeparator: \.isNewline) {
            let line = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
            if requireEveryLineToBeFile && (line.isEmpty || line.hasPrefix("#")) {
                continue
            }
            guard let url = fileURL(fromSinglePasteboardString: line) else {
                if requireEveryLineToBeFile {
                    return []
                }
                continue
            }
            if requireEveryLineToBeFile {
                guard plainTextFileReferenceIsUsable(url) else {
                    return []
                }
            }
            urls.append(url)
        }
        return urls
    }

    private static func plainTextFileReferenceIsUsable(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              FileManager.default.isReadableFile(atPath: path) else {
            return false
        }
        return !isDirectory.boolValue || FileManager.default.isExecutableFile(atPath: path)
    }

    private static func fileURL(fromSinglePasteboardString value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsedURL = URL(string: trimmed), parsedURL.isFileURL {
            return parsedURL
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        return nil
    }

    static func fileURLs(from sender: NSDraggingInfo) -> [URL] {
        fileURLs(from: sender.draggingPasteboard)
    }

    static func filePromiseReceivers(from pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        pasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver] ?? []
    }

    static func hasFileDropContent(from pasteboard: NSPasteboard) -> Bool {
        if !fileURLs(from: pasteboard).isEmpty {
            return true
        }
        return !filePromiseReceivers(from: pasteboard).isEmpty
    }

    static func hasNewFileDropContent(from pasteboard: NSPasteboard, since changeCount: Int) -> Bool {
        pasteboard.changeCount != changeCount && hasFileDropContent(from: pasteboard)
    }

    static func filePromiseReceivers(from sender: NSDraggingInfo) -> [NSFilePromiseReceiver] {
        filePromiseReceivers(from: sender.draggingPasteboard)
    }

    static func dropSummary(for urls: [URL]) -> String {
        guard !urls.isEmpty else {
            return "No file selected"
        }

        let itemText = urls.count == 1 ? "1 item" : "\(urls.count) items"
        let names = urls.map { url in
            shortenedDisplayName(url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent)
        }
        let visibleNames = names.prefix(2).joined(separator: ", ")
        let remaining = names.count - min(names.count, 2)
        if remaining > 0 {
            return "\(itemText): \(visibleNames), +\(remaining) more"
        }
        return "\(itemText): \(visibleNames)"
    }

    static func dropSummary(forPromisedFileCount count: Int) -> String {
        count == 1 ? "1 promised item" : "\(count) promised items"
    }

    private static func shortenedDisplayName(_ name: String, maxCharacters: Int = 34) -> String {
        guard name.count > maxCharacters, maxCharacters >= 8 else {
            return name
        }

        let prefixCount = (maxCharacters - 1) / 2
        let suffixCount = maxCharacters - prefixCount - 1
        return "\(name.prefix(prefixCount))...\(name.suffix(suffixCount))"
    }

    private static func url(from object: Any) -> URL? {
        if let url = object as? URL, url.isFileURL {
            return url
        }
        if let nsURL = object as? NSURL {
            let url = nsURL as URL
            return url.isFileURL ? url : nil
        }
        return nil
    }
}

final class MoonlightDropOverlayView: NSView {
    weak var delegate: FileDropViewDelegate?
    private let defaultTitle = uiText("Drop to Windows")
    private let defaultDetail = uiText("Release files anywhere on the Moonlight screen")
    private let titleLabel = NSTextField(labelWithString: uiText("Drop to Windows"))
    private let detailLabel = NSTextField(labelWithString: uiText("Release files anywhere on the Moonlight screen"))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        setActiveDropURLs([])
        layer?.borderWidth = 3
        registerForDraggedTypes(FileDropReader.readablePasteboardTypes)

        titleLabel.font = NSFont.systemFont(ofSize: 28, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        detailLabel.textColor = NSColor.white.withAlphaComponent(0.82)
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.maximumNumberOfLines = 1
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32)
        ])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setActiveDropURLs([])
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        setActiveDropURLs([])
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = FileDropReader.fileURLs(from: sender)
        if !urls.isEmpty {
            setActiveDropURLs([])
            delegate?.fileDropViewDidReceive(urls, source: .moonlightSurface)
            return true
        }

        let receivers = FileDropReader.filePromiseReceivers(from: sender)
        guard !receivers.isEmpty else { return false }
        setActiveDropURLs([])
        delegate?.fileDropViewDidReceiveFilePromises(receivers, source: .moonlightSurface)
        return true
    }

    private func dropOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDropReader.fileURLs(from: sender)
        if !urls.isEmpty {
            setActiveDropURLs(urls)
            return .copy
        }

        let receivers = FileDropReader.filePromiseReceivers(from: sender)
        setActiveDropURLs([], promisedFileCount: receivers.count)
        return receivers.isEmpty ? [] : .copy
    }

    private func setActiveDropURLs(_ urls: [URL], promisedFileCount: Int = 0) {
        if urls.isEmpty && promisedFileCount == 0 {
            layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.10).cgColor
            layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.70).cgColor
            titleLabel.stringValue = defaultTitle
            detailLabel.stringValue = defaultDetail
        } else {
            layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.18).cgColor
            layer?.borderColor = NSColor.systemGreen.withAlphaComponent(0.85).cgColor
            titleLabel.stringValue = defaultTitle
            detailLabel.stringValue = urls.isEmpty
                ? FileDropReader.dropSummary(forPromisedFileCount: promisedFileCount)
                : FileDropReader.dropSummary(for: urls)
        }
    }
}

final class FileDropView: NSView {
    weak var delegate: FileDropViewDelegate?
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private let defaultTitle: String
    private let defaultDetail: String
    private let source: FileDropSource
    private let preferredSize: NSSize

    init(
        title: String = uiText("Drop files or folders"),
        detail: String = uiText("Sends to Windows clipboard and receive folder"),
        source: FileDropSource,
        width: CGFloat = 520,
        height: CGFloat = 96
    ) {
        titleLabel = NSTextField(labelWithString: title)
        detailLabel = NSTextField(labelWithString: detail)
        defaultTitle = title
        defaultDetail = detail
        self.source = source
        preferredSize = NSSize(width: width, height: height)
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        titleLabel = NSTextField(labelWithString: uiText("Drop files or folders"))
        detailLabel = NSTextField(labelWithString: uiText("Sends to Windows clipboard and receive folder"))
        defaultTitle = uiText("Drop files or folders")
        defaultDetail = uiText("Sends to Windows clipboard and receive folder")
        source = .companion
        preferredSize = NSSize(width: 520, height: 96)
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        setActiveDropURLs([])
        registerForDraggedTypes(FileDropReader.readablePasteboardTypes)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: preferredSize.width).isActive = true
        heightAnchor.constraint(equalToConstant: preferredSize.height).isActive = true

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = NSFont.systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.maximumNumberOfLines = 1
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16)
        ])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setActiveDropURLs([])
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        setActiveDropURLs([])
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(from: sender)
        if !urls.isEmpty {
            setActiveDropURLs([])
            delegate?.fileDropViewDidReceive(urls, source: source)
            return true
        }

        let receivers = FileDropReader.filePromiseReceivers(from: sender)
        guard !receivers.isEmpty else { return false }
        setActiveDropURLs([])
        delegate?.fileDropViewDidReceiveFilePromises(receivers, source: source)
        return true
    }

    private func dropOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        let urls = fileURLs(from: sender)
        if !urls.isEmpty {
            setActiveDropURLs(urls)
            return .copy
        }

        let receivers = FileDropReader.filePromiseReceivers(from: sender)
        setActiveDropURLs([], promisedFileCount: receivers.count)
        return receivers.isEmpty ? [] : .copy
    }

    private func setActiveDropURLs(_ urls: [URL], promisedFileCount: Int = 0) {
        if urls.isEmpty && promisedFileCount == 0 {
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            titleLabel.stringValue = defaultTitle
            detailLabel.stringValue = defaultDetail
            detailLabel.textColor = .secondaryLabelColor
        } else {
            layer?.borderColor = NSColor.systemGreen.cgColor
            layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.12).cgColor
            titleLabel.stringValue = uiText("Drop to Windows")
            detailLabel.stringValue = urls.isEmpty
                ? FileDropReader.dropSummary(forPromisedFileCount: promisedFileCount)
                : FileDropReader.dropSummary(for: urls)
            detailLabel.textColor = .labelColor
        }
    }

    private func fileURLs(from sender: NSDraggingInfo) -> [URL] {
        FileDropReader.fileURLs(from: sender)
    }
}

private func runFileDropReaderSelfTest() -> Int32 {
    let fm = FileManager.default
    let root = fm.temporaryDirectory
        .appendingPathComponent("moonlight-file-drop-reader-\(UUID().uuidString)", isDirectory: true)
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let first = root.appendingPathComponent("first file.txt")
        let second = root.appendingPathComponent("second file.txt")
        try "first".write(to: first, atomically: true, encoding: .utf8)
        try "second".write(to: second, atomically: true, encoding: .utf8)

        func withPasteboard(_ body: (NSPasteboard) -> Void) -> NSPasteboard {
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("moonlight-file-drop-reader-\(UUID().uuidString)"))
            pasteboard.clearContents()
            body(pasteboard)
            return pasteboard
        }

        func paths(from pasteboard: NSPasteboard) -> [String] {
            FileDropReader.fileURLs(from: pasteboard).map { $0.standardizedFileURL.path }
        }

        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() {
                throw NSError(domain: "MoonlightFileDropReaderSelfTest", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: message
                ])
            }
        }

        let urlListPasteboard = withPasteboard { pasteboard in
            pasteboard.setString(
                [first.absoluteString, second.absoluteString].joined(separator: "\n"),
                forType: .URL
            )
        }
        try expect(paths(from: urlListPasteboard) == [first.path, second.path], "public.url list was not parsed as two file URLs")
        urlListPasteboard.releaseGlobally()

        let plainTextPasteboard = withPasteboard { pasteboard in
            pasteboard.setString(
                "# Moonlight Companion self-test\r\n\(first.absoluteString)\r\n\(second.path)\r\n",
                forType: .string
            )
        }
        try expect(paths(from: plainTextPasteboard) == [first.path, second.path], "plain-text file reference list was not parsed as two file URLs")
        plainTextPasteboard.releaseGlobally()

        let plainTextItemPasteboard = withPasteboard { pasteboard in
            let item = NSPasteboardItem()
            item.setString(first.absoluteString, forType: .string)
            pasteboard.writeObjects([item])
        }
        try expect(paths(from: plainTextItemPasteboard) == [first.path], "item-level plain-text file URL was not parsed")
        plainTextItemPasteboard.releaseGlobally()

        let legacyPasteboard = withPasteboard { pasteboard in
            pasteboard.setPropertyList(
                [first.path, second.path, first.path],
                forType: FileDropReader.filenamesPasteboardType
            )
        }
        try expect(paths(from: legacyPasteboard) == [first.path, second.path], "legacy filename pasteboard list was not deduplicated")
        legacyPasteboard.releaseGlobally()

        let staleFileDragPasteboard = withPasteboard { pasteboard in
            pasteboard.setPropertyList([first.path], forType: FileDropReader.filenamesPasteboardType)
        }
        let previousDragChangeCount = staleFileDragPasteboard.changeCount
        try expect(FileDropReader.hasFileDropContent(from: staleFileDragPasteboard), "file content fixture was not recognized")
        try expect(
            !FileDropReader.hasNewFileDropContent(from: staleFileDragPasteboard, since: previousDragChangeCount),
            "stale drag pasteboard content was treated as a new drag"
        )
        staleFileDragPasteboard.clearContents()
        staleFileDragPasteboard.setPropertyList([second.path], forType: FileDropReader.filenamesPasteboardType)
        try expect(
            FileDropReader.hasNewFileDropContent(from: staleFileDragPasteboard, since: previousDragChangeCount),
            "new file drag pasteboard content was not recognized"
        )
        staleFileDragPasteboard.releaseGlobally()

        let mixedTextPasteboard = withPasteboard { pasteboard in
            pasteboard.setString("\(first.absoluteString)\nhttps://example.invalid/not-a-file", forType: .string)
        }
        try expect(!FileDropReader.hasFileDropContent(from: mixedTextPasteboard), "mixed plain text was treated as a file drop")
        mixedTextPasteboard.releaseGlobally()

        let missingTextPasteboard = withPasteboard { pasteboard in
            pasteboard.setString("\(first.absoluteString)\n\(root.appendingPathComponent("missing.txt").path)", forType: .string)
        }
        try expect(!FileDropReader.hasFileDropContent(from: missingTextPasteboard), "missing plain-text path was treated as a file drop")
        missingTextPasteboard.releaseGlobally()

        let unreadable = root.appendingPathComponent("unreadable.txt")
        try "unreadable".write(to: unreadable, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        let unreadableTextPasteboard = withPasteboard { pasteboard in
            pasteboard.setString(unreadable.path, forType: .string)
        }
        try expect(!FileDropReader.hasFileDropContent(from: unreadableTextPasteboard), "unreadable plain-text path was treated as a file drop")
        unreadableTextPasteboard.releaseGlobally()

        print("file-drop-reader self-test ok")
        return 0
    } catch {
        fputs("file-drop-reader self-test failed: \(error.localizedDescription)\n", stderr)
        return 1
    }
}


private func runWindowsReceiveSummarySelfTest() -> Int32 {
    func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw NSError(domain: "MoonlightWindowsReceiveSummarySelfTest", code: 1, userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }
    }

    do {
        let encodedNames = Data("alpha.txt\u{1f}beta folder\u{1f}gamma.png".utf8).base64EncodedString()
        try expect(
            moonlightWindowsImportSummary(
                importedNamesB64: encodedNames,
                importedPaths: ["C:\\Ignored\\fallback.txt"]
            ) == "alpha.txt, beta folder, +1 more",
            "encoded imported names were not summarized first"
        )
        try expect(
            moonlightWindowsImportSummary(
                importedNamesB64: "",
                importedPaths: [
                    "C:\\Users\\moon\\Downloads\\file one.txt",
                    "D:/Receive/folder"
                ]
            ) == "file one.txt, folder",
            "Windows path basename fallback did not summarize imported paths"
        )
        try expect(
            moonlightWindowsImportSummary(
                importedNamesB64: "not-base64",
                importedPaths: ["C:\\Temp\\fallback.txt"]
            ) == "fallback.txt",
            "invalid imported names did not fall back to path names"
        )
        try expect(
            moonlightWindowsImportSummary(importedNamesB64: "", importedPaths: []) == "",
            "empty import state should not produce a summary"
        )
        let firstPath = "C:\\Receive\\alpha.txt"
        let secondPath = "D:\\Receive Folder\\beta.png"
        let parsedCopyOutput = moonlightParseWindowsReceiveClipboardRestoreOutput(
            """
            asked Windows to put 2 of 3 latest received items on the clipboard; some received items were unavailable
            MOONLIGHT_COPY_PATH_2_B64=\(Data(secondPath.utf8).base64EncodedString())
            MOONLIGHT_COPY_PATH_1_B64=\(Data(firstPath.utf8).base64EncodedString())
            """,
            fallbackDetail: "fallback"
        )
        try expect(
            parsedCopyOutput.detail == "asked Windows to put 2 of 3 latest received items on the clipboard; some received items were unavailable",
            "clipboard restore parser leaked machine-readable copy state into detail"
        )
        try expect(
            parsedCopyOutput.remainingPaths == [firstPath, secondPath],
            "clipboard restore parser did not return remaining paths in index order"
        )
        let parsedOpenOutput = moonlightParseWindowsReceiveFolderOpenOutput(
            """
            asked Windows to open the receive folder; some received items were unavailable
            MOONLIGHT_OPEN_RESULT=folder-explicit-partial-missing
            MOONLIGHT_OPEN_PATH_1_B64=\(Data(firstPath.utf8).base64EncodedString())
            """,
            fallbackDetail: "fallback"
        )
        try expect(
            parsedOpenOutput.detail == "asked Windows to open the receive folder; some received items were unavailable",
            "Windows receive opener parser leaked machine-readable open state into detail"
        )
        try expect(
            parsedOpenOutput.remainingPaths == [firstPath],
            "Windows receive opener parser did not return remaining reveal paths"
        )
        try expect(
            moonlightWindowsReceiveDetailIsPartiallyMissing("asked Windows to open the receive folder; some received items were unavailable"),
            "partial Windows reveal detail was not recognized"
        )
        try expect(
            !moonlightWindowsReceiveDetailIsPartiallyMissing("asked Windows to open the containing folder for multiple received items"),
            "complete Windows reveal detail was treated as partial"
        )
        try expect(
            moonlightWindowsReceiveRevealResultDetail(
                summary: "alpha.txt",
                openerDetail: "asked Windows to select the received item",
                remainingPathCount: 1
            ) == "Selected alpha.txt in Windows.",
            "single Windows receive reveal detail was not explicit"
        )
        try expect(
            moonlightWindowsReceiveRevealResultDetail(
                summary: "alpha.txt, beta.png",
                openerDetail: "asked Windows to open the containing folder for multiple received items",
                remainingPathCount: 2
            ) == "Opened the containing folder for alpha.txt, beta.png in Windows.",
            "multi-item Windows receive containing-folder detail was not explicit"
        )
        try expect(
            moonlightWindowsReceiveRevealResultDetail(
                summary: "alpha.txt, beta.png",
                openerDetail: "asked Windows to open the receive folder for multiple received items in different folders",
                remainingPathCount: 2
            ) == "Opened the Windows receive folder for alpha.txt, beta.png because the received items are in different folders.",
            "multi-item Windows receive different-folder detail was not explicit"
        )
        try expect(
            moonlightWindowsReceiveRevealResultDetail(
                summary: "alpha.txt, beta.png, gamma.mov",
                openerDetail: "asked Windows to open the containing folder for remaining received items; some received items were unavailable",
                remainingPathCount: 2
            ) == "Opened the containing folder for the remaining Windows receive items from alpha.txt, beta.png, gamma.mov; some received items were unavailable.",
            "partial multi-item Windows receive containing-folder detail was not explicit"
        )
        try expect(
            moonlightWindowsReceiveRevealResultDetail(
                summary: "alpha.txt, beta.png, gamma.mov",
                openerDetail: "asked Windows to open the receive folder for remaining received items in different folders; some received items were unavailable",
                remainingPathCount: 2
            ) == "Opened the Windows receive folder for the remaining Windows receive items from alpha.txt, beta.png, gamma.mov because they are in different folders; some received items were unavailable.",
            "partial multi-item Windows receive different-folder detail was not explicit"
        )
        try expect(
            moonlightWindowsReceiveAutoRevealSuffix(
                summary: "alpha.txt, beta.png",
                openerDetail: "asked Windows to open the containing folder for multiple received items",
                remainingPathCount: 2,
                succeeded: true,
                expired: false
            ) == " Opened the containing folder for alpha.txt, beta.png in Windows.",
            "automatic Windows receive reveal suffix did not use the explicit reveal detail"
        )
        try expect(
            moonlightWindowsReceiveAutoRevealSuffix(
                summary: "alpha.txt",
                openerDetail: "asked Windows to open the receive folder; received item was unavailable",
                remainingPathCount: 0,
                succeeded: true,
                expired: true
            ) == " asked Windows to open the receive folder; received item was unavailable.",
            "automatic Windows receive expired reveal suffix did not preserve the opener detail"
        )
        try expect(
            moonlightWindowsReceiveAutoRevealSuffix(
                summary: "alpha.txt",
                openerDetail: "opener failed",
                remainingPathCount: 1,
                succeeded: false,
                expired: false
            ) == " Windows receive folder open failed: opener failed",
            "automatic Windows receive reveal failure suffix was not explicit"
        )
        try expect(
            moonlightWindowsReceiveAvailabilityDetail(summary: "", pathCount: 1) == "1 item is ready in the Windows receive folder.",
            "single Windows receive availability fallback detail was not explicit"
        )
        try expect(
            moonlightWindowsReceiveAvailabilityDetail(summary: "", pathCount: 2) == "2 items are ready in the Windows receive folder.",
            "multi-item Windows receive availability fallback detail was not explicit"
        )
        try expect(
            moonlightWindowsReceiveAvailabilityDetail(summary: "alpha.txt", pathCount: 1) == "alpha.txt is ready in the Windows receive folder.",
            "single Windows receive availability summary was not natural"
        )
        try expect(
            moonlightWindowsReceiveAvailabilityDetail(summary: "alpha.txt, beta.png", pathCount: 2) == "2 items are ready in the Windows receive folder: alpha.txt, beta.png.",
            "multi-item Windows receive availability summary was not count-aware"
        )
        let prunedRevealState = moonlightPrunedWindowsReceiveState(
            [
                "clipboard_ready": "no",
                "confirmation": "direct-ssh",
                "id": "files:partial-windows",
                "imported_names_b64": Data("alpha.txt\u{1f}missing.txt".utf8).base64EncodedString(),
                "imported_path_1": firstPath,
                "imported_path_2": "C:\\Receive\\missing.txt",
                "imported_path_2_b64": Data("C:\\Receive\\missing.txt".utf8).base64EncodedString(),
                "imported_paths": "2",
                "kind": "files"
            ],
            remainingPaths: [firstPath]
        )
        try expect(
            prunedRevealState["clipboard_ready"] == "no",
            "Windows receive reveal pruning changed clipboard readiness"
        )
        try expect(
            prunedRevealState["imported_paths"] == "1" &&
                prunedRevealState["imported_path_1"] == firstPath &&
                prunedRevealState["imported_path_2"] == nil &&
                prunedRevealState["imported_path_2_b64"] == nil &&
                prunedRevealState["imported_names_b64"] == "",
            "Windows receive pruning did not rewrite remaining imported paths"
        )
        let prunedCopyState = moonlightPrunedWindowsReceiveState(
            prunedRevealState,
            remainingPaths: [firstPath],
            clipboardReadyOverride: "yes"
        )
        try expect(
            prunedCopyState["clipboard_ready"] == "yes",
            "Windows receive copy pruning did not mark clipboard readiness"
        )
        try expect(
            moonlightWindowsImportConfirmed(
                id: "files:confirmed",
                confirmation: "tcp-ack",
                importedPaths: ["C:\\Receive\\file.txt"]
            ),
            "confirmed import with decoded paths was not accepted"
        )
        try expect(
            !moonlightWindowsImportConfirmed(
                id: "files:missing-paths",
                confirmation: "tcp-ack",
                importedPaths: []
            ),
            "confirmed import without decoded paths was accepted"
        )
        try expect(
            !moonlightWindowsImportConfirmed(
                id: "files:pending",
                confirmation: "pending",
                importedPaths: ["C:\\Receive\\file.txt"]
            ),
            "pending import was accepted"
        )
        print("windows-receive-summary self-test ok")
        return 0
    } catch {
        fputs("windows-receive-summary self-test failed: \(error.localizedDescription)\n", stderr)
        return 1
    }
}


private func runMacReceiveAvailabilitySelfTest() -> Int32 {
    func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw NSError(domain: "MoonlightMacReceiveAvailabilitySelfTest", code: 1, userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }
    }

    do {
        try expect(
            moonlightMacReceiveAvailabilityDetail(
                availableCount: 1,
                totalCount: 1,
                summary: "1 item: alpha.txt"
            ) == "alpha.txt is ready in the Mac receive folder.",
            "single complete receive availability summary was not natural"
        )
        try expect(
            moonlightMacReceiveAvailabilityDetail(
                availableCount: 2,
                totalCount: 2,
                summary: "2 items: alpha.txt, beta folder"
            ) == "2 received items are ready in the Mac receive folder: alpha.txt, beta folder.",
            "plural complete receive availability summary was not natural"
        )
        try expect(
            moonlightMacReceiveAvailabilityDetail(
                availableCount: 1,
                totalCount: 2,
                summary: "1 item: alpha.txt"
            ) == "1 of 2 received items is still available in the Mac receive folder: alpha.txt.",
            "partial receive availability summary was not explicit"
        )
        try expect(
            moonlightMacReceiveAvailabilityDetail(
                availableCount: 2,
                totalCount: 3,
                summary: "2 items: alpha.txt, beta folder"
            ) == "2 of 3 received items are still available in the Mac receive folder: alpha.txt, beta folder.",
            "plural partial receive availability summary was not explicit"
        )
        try expect(
            moonlightMacReceiveCopyDetail(
                availableCount: 1,
                totalCount: 1,
                summary: "1 item: alpha.txt"
            ) == "alpha.txt is ready to paste.",
            "singular complete receive copy summary was changed"
        )
        try expect(
            moonlightMacReceiveCopyDetail(
                availableCount: 2,
                totalCount: 2,
                summary: "2 items: alpha.txt, beta folder"
            ) == "2 received items are ready to paste: alpha.txt, beta folder.",
            "plural complete receive copy summary was not natural"
        )
        try expect(
            moonlightMacReceiveCopyDetail(
                availableCount: 1,
                totalCount: 2,
                summary: "1 item: alpha.txt"
            ) == "1 received item is ready to paste: alpha.txt. Some received items were unavailable.",
            "singular partial receive copy summary was not explicit"
        )
        try expect(
            moonlightMacReceiveCopyDetail(
                availableCount: 2,
                totalCount: 3,
                summary: "2 items: alpha.txt, beta folder"
            ) == "2 received items are ready to paste: alpha.txt, beta folder. Some received items were unavailable.",
            "plural partial receive copy summary was not explicit"
        )
        let remainingURL = URL(fileURLWithPath: "/tmp/Moonlight Companion/alpha.txt")
        let prunedState = moonlightPrunedMacReceiveState(
            [
                "archive_hash": "hash:original",
                "file_name_1": "old-alpha.txt",
                "file_name_2": "missing.txt",
                "file_name_2_b64": Data("missing.txt".utf8).base64EncodedString(),
                "file_path_1": "/tmp/Moonlight Companion/old-alpha.txt",
                "file_path_2": "/tmp/Moonlight Companion/missing.txt",
                "file_path_2_b64": Data("/tmp/Moonlight Companion/missing.txt".utf8).base64EncodedString(),
                "file_paths": "2",
                "files": "2",
                "kind": "files",
                "normalized_id": "mac:original",
                "windows_id": "windows:original"
            ],
            remainingURLs: [remainingURL]
        )
        try expect(
            prunedState["normalized_id"] == "mac:original" &&
                prunedState["windows_id"] == "windows:original" &&
                prunedState["archive_hash"] == "hash:original",
            "Mac receive pruning did not preserve receive identity fields"
        )
        try expect(
            prunedState["file_paths"] == "1" &&
                prunedState["files"] == "1" &&
                prunedState["file_path_1"] == remainingURL.path &&
                prunedState["file_name_1"] == "alpha.txt",
            "Mac receive pruning did not rewrite remaining file fields"
        )
        try expect(
            prunedState["file_path_2"] == nil &&
                prunedState["file_path_2_b64"] == nil &&
                prunedState["file_name_2"] == nil &&
                prunedState["file_name_2_b64"] == nil,
            "Mac receive pruning left stale missing-item fields behind"
        )
        try expect(
            Data(base64Encoded: prunedState["file_path_1_b64"] ?? "")
                .flatMap { String(data: $0, encoding: .utf8) } == remainingURL.path,
            "Mac receive pruning did not write a decodable remaining path"
        )
        print("mac-receive-availability self-test ok")
        return 0
    } catch {
        fputs("mac-receive-availability self-test failed: \(error.localizedDescription)\n", stderr)
        return 1
    }
}


private func runMoonlightStreamProbeSelfTest() -> Int32 {
    let activeLog = """
    00:00:04 - Qt Info: Executing request: "https://192.168.100.100:47984/resume?appid=1"
    00:00:04 - Qt Info: Launch response: "<root status_code=\"200\">"
    00:00:04 - SDL Info (0): Starting video stream...
    00:00:04 - SDL Info (0): Starting input stream...
    00:00:04 - SDL Info (0): done
    """
    let stoppedLog = activeLog + "\n00:10:00 - SDL Info (0): Quit event received\n"
    let launchLog = "00:00:04 - Qt Info: Executing request: \"https://[2409:8a38::100]:47984/launch?appid=1\"\n00:00:05 - SDL Info (0): Starting video stream...\n00:00:05 - SDL Info (0): Starting input stream...\n00:00:05 - SDL Info (0): done\n"

    let active = MoonlightStreamProbe.parse(log: activeLog)
    let stopped = MoonlightStreamProbe.parse(log: stoppedLog)
    let launched = MoonlightStreamProbe.parse(log: launchLog)
    guard active == MoonlightStreamProbe(isStreaming: true, host: "192.168.100.100"),
          stopped == MoonlightStreamProbe(isStreaming: false, host: nil),
          launched == MoonlightStreamProbe(isStreaming: true, host: "2409:8a38::100") else {
        fputs("active=\(active), stopped=\(stopped), launched=\(launched)\n", stderr)
        fputs("moonlight-stream-probe self-test failed\n", stderr)
        return 1
    }

    print("moonlight-stream-probe self-test ok")
    return 0
}


private func runLoginItemSelfTest() -> Int32 {
    let fileManager = FileManager.default
    let directory = fileManager.temporaryDirectory.appendingPathComponent("companion-login-item-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: directory) }
    let url = directory.appendingPathComponent("LaunchAgents/test.plist")
    let plist: [String: Any] = [
        "Label": "com.lunamana.moonlight-companion",
        "ProgramArguments": ["/Applications/Moonlight Companion.app/Contents/MacOS/Moonlight Companion", "--login-launch"],
        "RunAtLoad": true
    ]
    func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "LoginItemSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
    do {
        try expect(try writeLoginAgentIfChanged(plist, to: url), "initial login item was not created")
        // Binary and XML property lists with the same values must be treated
        // alike; byte comparison alone can rewrite a valid registration.
        let binary = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try binary.write(to: url)
        try fileManager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: url.path)
        let before = try fileManager.attributesOfItem(atPath: url.path)
        for _ in 0..<5 {
            try expect(try !writeLoginAgentIfChanged(plist, to: url), "unchanged login item was rewritten")
        }
        let after = try fileManager.attributesOfItem(atPath: url.path)
        try expect(try Data(contentsOf: url) == binary, "unchanged login item contents were replaced")
        try expect(before[.modificationDate] as? Date == after[.modificationDate] as? Date, "unchanged login item timestamp changed")
        try expect(before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber, "unchanged login item inode changed")
        var changed = plist
        changed["ProgramArguments"] = ["/Applications/New Location/Moonlight Companion", "--login-launch"]
        try expect(try writeLoginAgentIfChanged(changed, to: url), "changed executable was not saved")
        try expect(try !writeLoginAgentIfChanged(changed, to: url), "updated login item was rewritten")
        try Data("invalid plist".utf8).write(to: url)
        try expect(try writeLoginAgentIfChanged(plist, to: url), "invalid login item was not repaired")
        print("login-item self-test ok")
        return 0
    } catch {
        fputs("login-item self-test failed: \(error.localizedDescription)\n", stderr)
        return 1
    }
}


@main
private enum MoonlightCompanionMain {
    static func main() {
        if CommandLine.arguments.contains("--self-test-file-drop-reader") { exit(runFileDropReaderSelfTest()) }
        if CommandLine.arguments.contains("--self-test-windows-receive-summary") { exit(runWindowsReceiveSummarySelfTest()) }
        if CommandLine.arguments.contains("--self-test-mac-receive-availability") { exit(runMacReceiveAvailabilitySelfTest()) }
        if CommandLine.arguments.contains("--self-test-moonlight-stream-probe") { exit(runMoonlightStreamProbeSelfTest()) }
        if CommandLine.arguments.contains("--self-test-login-item") { exit(runLoginItemSelfTest()) }
        if CommandLine.arguments.contains("--self-test-system-ssh-config") { exit(SystemSSHConfiguration.selfTest()) }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
