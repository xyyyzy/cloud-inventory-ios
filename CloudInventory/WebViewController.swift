import UIKit
import WebKit
import Network
import LocalAuthentication

/// 云端库存 iOS 壳：WKWebView + 品牌闪屏 + 外网自动重连 + 缩放锁定 + 生物识别门禁。
final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate,
    WKScriptMessageHandler, UIScrollViewDelegate {

    private enum Const {
        static let defaultServer = "https://31845956.xyz:8889"
        static let serverKey = "server_url"
        static let publicKey = "public_url"
        static let probeTimeout: TimeInterval = 2.5
        static let maxRetries = 6
        static let retryDelays: [TimeInterval] = [1.2, 2.5, 5, 10, 20, 30]
        static let brandFile = "brand-logo.img"
        static let brandNameKey = "brand_name_cache"
        static let brandSubKey = "brand_sub_cache"
        static let versionNoticeKey = "version_notice_shown"
        static let faceIDKey = "faceid_enabled"
        static let configTTL: TimeInterval = 300
        static let silentProbeInterval: TimeInterval = 3
        static let relockInterval: TimeInterval = 60
        static let navy = UIColor(hex: "0B1424")
    }

    private struct PublicConfig {
        var name = ""
        var sub = ""
        var logo: Data?
        var iosVersion = ""
    }

    private let defaults = UserDefaults.standard
    private let prober = TrustProbeSession()

    private var webView: WKWebView!
    private var topBar: UIView!
    private var titleLabel: UILabel!
    private var backButton: UIButton!
    private var menuButton: UIButton!
    private var progressView: UIProgressView!
    private var refreshControl: UIRefreshControl!

    private var splash: SplashView?
    private var lockView: UIVisualEffectView?
    private var panel: UIView!
    private var panelTitle: UILabel!
    private var panelDetail: UILabel!
    private var panelActions: UIStackView!

    private var activeURL = ""
    private var attempted: [String] = []
    private var retryAttempt = 0
    private var lastErrorCode = 0
    private var retryWork: DispatchWorkItem?
    private var networkWork: DispatchWorkItem?
    private var probeToken = 0
    private var mainFrameFailed = false
    private var pageLoaded = false
    private var splashHidden = false
    private var darkTheme = false
    private var lastPathSignature = ""
    private var monitor: NWPathMonitor?
    private var progressObservation: NSKeyValueObservation?

    private var configCache: PublicConfig?
    private var lastConfigFetch: Date?
    private var pendingVersionNotice: String?
    private var lastSilentProbe: Date?
    private var authenticating = false
    private var lastUnlockedAt: Date?

    private var localVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    private var localBuild: String? {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        if !splashHidden { return .lightContent }
        return darkTheme ? .lightContent : .darkContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Const.navy
        buildInterface()
        buildWebView()
        buildPanel()
        buildLockView()
        buildSplashOverlay()
        registerNotifications()
        loadCachedBrand()
        startNetworkMonitor()
        autoConnect()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        progressObservation?.invalidate()
        monitor?.cancel()
        retryWork?.cancel()
        networkWork?.cancel()
        prober.session.invalidateAndCancel()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "bridge")
    }

    private func registerNotifications() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardChanged(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    // MARK: - 界面

    private func buildInterface() {
        topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = Const.navy
        view.addSubview(topBar)

        backButton = barButton("‹", size: 26)
        backButton.accessibilityLabel = "返回"
        backButton.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        topBar.addSubview(backButton)

        titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "云端库存"
        titleLabel.textColor = .white
        titleLabel.font = .boldSystemFont(ofSize: 18)
        titleLabel.isUserInteractionEnabled = true
        titleLabel.addGestureRecognizer(
            UILongPressGestureRecognizer(target: self, action: #selector(longPressTitle)))
        topBar.addSubview(titleLabel)

        menuButton = barButton("⋯", size: 22)
        menuButton.accessibilityLabel = "更多"
        menuButton.addTarget(self, action: #selector(showMenu(_:)), for: .touchUpInside)
        topBar.addSubview(menuButton)

        progressView = UIProgressView(progressViewStyle: .bar)
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progressTintColor = UIColor(hex: "38BDF8")
        progressView.trackTintColor = .clear
        view.addSubview(progressView)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 52),

            backButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 6),
            backButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 34),
            backButton.heightAnchor.constraint(equalToConstant: 44),

            titleLabel.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 2),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: menuButton.leadingAnchor, constant: -8),

            menuButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -4),
            menuButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            menuButton.widthAnchor.constraint(equalToConstant: 44),
            menuButton.heightAnchor.constraint(equalToConstant: 44),

            progressView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            progressView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    private func barButton(_ title: String, size: CGFloat) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: size, weight: size > 20 ? .regular : .medium)
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        return button
    }

    private func buildWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let controller = WKUserContentController()
        controller.add(WeakBridge(self), name: "bridge")
        controller.addUserScript(WKUserScript(
            source: Self.bridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        config.userContentController = controller

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.backgroundColor = .white
        webView.isOpaque = true
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // 固定缩放：关掉捏合手势并把 zoomScale 锁在 1.0，页面视觉比例不再被手势改变
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.scrollView.delegate = self
        webView.scrollView.alwaysBounceVertical = true
        view.addSubview(webView)

        refreshControl = UIRefreshControl()
        refreshControl.tintColor = UIColor(hex: "38BDF8")
        refreshControl.addTarget(self, action: #selector(onPullRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: progressView.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) {
            [weak self] webView, _ in
            guard let self = self else { return }
            self.progressView.progress = Float(webView.estimatedProgress)
            self.progressView.isHidden = webView.estimatedProgress >= 1.0
        }
    }

    private static let bridgeScript = """
    (function(){
      if (window.AndroidApp) return;
      window.AndroidApp = {
        setTheme: function(mode){
          try { window.webkit.messageHandlers.bridge.postMessage({type:'theme', mode: mode}); } catch (e) {}
        },
        printHtml: function(html){
          try { window.webkit.messageHandlers.bridge.postMessage({type:'print', html: html}); } catch (e) {}
        }
      };
    })();
    """

    private func buildPanel() {
        panel = UIView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.backgroundColor = .systemBackground
        panel.isHidden = true
        view.addSubview(panel)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        panel.addSubview(stack)

        panelTitle = UILabel()
        panelTitle.font = .boldSystemFont(ofSize: 18)
        panelTitle.textColor = .label
        panelTitle.textAlignment = .center
        panelTitle.numberOfLines = 0
        stack.addArrangedSubview(panelTitle)

        panelDetail = UILabel()
        panelDetail.font = .systemFont(ofSize: 13)
        panelDetail.textColor = .secondaryLabel
        panelDetail.textAlignment = .center
        panelDetail.numberOfLines = 0
        stack.addArrangedSubview(panelDetail)

        panelActions = UIStackView()
        panelActions.axis = .horizontal
        panelActions.spacing = 8
        panelActions.alignment = .center
        stack.addArrangedSubview(panelActions)

        let retry = UIButton(type: .system)
        retry.setTitle("立即重试", for: .normal)
        retry.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        retry.addTarget(self, action: #selector(onRetryTap), for: .touchUpInside)
        panelActions.addArrangedSubview(retry)

        let manual = UIButton(type: .system)
        manual.setTitle("手动输入地址", for: .normal)
        manual.titleLabel?.font = .systemFont(ofSize: 15)
        manual.addTarget(self, action: #selector(showServerSettings), for: .touchUpInside)
        panelActions.addArrangedSubview(manual)

        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: progressView.bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: panel.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: panel.trailingAnchor, constant: -28),
        ])
    }

    private func buildLockView() {
        let effect = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
        effect.translatesAutoresizingMaskIntoConstraints = false
        effect.isHidden = true
        view.addSubview(effect)
        lockView = effect

        let icon = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        effect.contentView.addSubview(icon)

        let tip = UILabel()
        tip.translatesAutoresizingMaskIntoConstraints = false
        tip.text = "云端库存已锁定"
        tip.textColor = .white
        tip.font = .boldSystemFont(ofSize: 17)
        tip.textAlignment = .center
        effect.contentView.addSubview(tip)

        let unlock = UIButton(type: .system)
        unlock.translatesAutoresizingMaskIntoConstraints = false
        unlock.setTitle("点击解锁", for: .normal)
        unlock.setTitleColor(.white, for: .normal)
        unlock.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        unlock.backgroundColor = UIColor(white: 1, alpha: 0.16)
        unlock.layer.cornerRadius = 20
        unlock.layer.cornerCurve = .continuous
        unlock.contentEdgeInsets = UIEdgeInsets(top: 0, left: 22, bottom: 0, right: 22)
        unlock.addTarget(self, action: #selector(unlockTapped), for: .touchUpInside)
        effect.contentView.addSubview(unlock)

        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: view.topAnchor),
            effect.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            effect.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            icon.centerXAnchor.constraint(equalTo: effect.contentView.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: effect.contentView.centerYAnchor, constant: -46),
            icon.widthAnchor.constraint(equalToConstant: 56),
            icon.heightAnchor.constraint(equalToConstant: 56),

            tip.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 14),
            tip.centerXAnchor.constraint(equalTo: effect.contentView.centerXAnchor),

            unlock.topAnchor.constraint(equalTo: tip.bottomAnchor, constant: 22),
            unlock.centerXAnchor.constraint(equalTo: effect.contentView.centerXAnchor),
            unlock.heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    private func buildSplashOverlay() {
        let splash = SplashView(frame: .zero)
        splash.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(splash)
        NSLayoutConstraint.activate([
            splash.topAnchor.constraint(equalTo: view.topAnchor),
            splash.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splash.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splash.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        splash.versionLabel.text = "v\(version)"
        self.splash = splash
    }

    private func hideSplash() {
        guard !splashHidden else { return }
        splashHidden = true
        setNeedsStatusBarAppearanceUpdate()
        flushVersionNotice()
        guard let splash = splash else { return }
        splash.spinner.stopAnimating()
        UIView.animate(withDuration: 0.25, animations: { splash.alpha = 0 }) { _ in
            splash.removeFromSuperview()
        }
    }

    // MARK: - 键盘避让

    @objc private func keyboardChanged(_ note: Notification) {
        guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?
            .cgRectValue else { return }
        let overlap = max(0, view.bounds.maxY - view.convert(frame, from: nil).minY)
        webView.scrollView.contentInset.bottom = overlap
        webView.scrollView.verticalScrollIndicatorInsets.bottom = overlap
    }

    // MARK: - 地址与探测

    private func normalize(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return Const.defaultServer }
        let lower = value.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            value = "https://" + value
        }
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    /// 只走外网：内网/回环地址一律不参与自动连接。
    private func isPrivate(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return true }
        if host == "localhost" || host.hasPrefix("127.") { return true }
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count > 1, let second = Int(parts[1]), (16...31).contains(second) { return true }
        }
        return false
    }

    private func candidates() -> [String] {
        var list: [String] = []
        func add(_ raw: String?) {
            guard let raw = raw else { return }
            let value = normalize(raw)
            guard !isPrivate(value), !list.contains(value) else { return }
            list.append(value)
        }
        add(Const.defaultServer)
        add(defaults.string(forKey: Const.publicKey))
        add(defaults.string(forKey: Const.serverKey))
        return list
    }

    /// 健康探测：并发执行，首个返回 200 的地址立即胜出，不再逐个串行等待。
    private func probe(_ base: String, completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: base + "/api/health") else { completion(false); return }
        var request = URLRequest(url: url)
        request.timeoutInterval = Const.probeTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        prober.session.dataTask(with: request) { _, response, _ in
            var healthy = false
            if let http = response as? HTTPURLResponse, http.statusCode == 200 { healthy = true }
            DispatchQueue.main.async { completion(healthy) }
        }.resume()
    }

    private func probeCandidates(_ list: [String], token: Int, completion: @escaping (String?) -> Void) {
        guard !list.isEmpty else { completion(nil); return }
        var pending = list.count
        var answered = false
        var winner: String?

        func finish(_ value: String?) {
            guard !answered else { return }
            answered = true
            guard token == probeToken else { return }
            completion(value)
        }

        for base in list {
            probe(base) { healthy in
                if healthy, winner == nil {
                    winner = base
                    finish(base)
                    return
                }
                pending -= 1
                if pending == 0, winner == nil {
                    finish(nil)
                }
            }
        }
    }

    private func autoConnect() {
        cancelRetry()
        attempted.removeAll()
        let list = candidates()
        probeToken += 1
        let token = probeToken
        if let splash = splash, !splashHidden { splash.statusLabel.text = "正在连接服务器…" }
        probeCandidates(list, token: token) { [weak self] hit in
            guard let self = self else { return }
            if let hit = hit {
                self.loadServer(hit)
            } else {
                self.attempted = list
                self.scheduleRetry()
            }
        }
    }

    private func loadServer(_ raw: String) {
        let value = normalize(raw)
        guard let url = URL(string: value), url.host != nil else { return }
        activeURL = value
        mainFrameFailed = false
        panel.isHidden = true
        progressView.isHidden = false
        progressView.progress = 0
        if let splash = splash, !splashHidden { splash.statusLabel.text = "正在连接服务器…" }
        webView.load(URLRequest(url: url, timeoutInterval: 20))
        fetchPublicConfig(base: value, force: configCache == nil)
    }

    private func onConnectFailed() {
        mainFrameFailed = true
        if !activeURL.isEmpty && !attempted.contains(activeURL) { attempted.append(activeURL) }
        for candidate in candidates() where !attempted.contains(candidate) {
            loadServer(candidate)
            return
        }
        scheduleRetry()
    }

    /// 失败后自动退避重连：1.2/2.5/5/10/20/30 秒，最多 6 次；期间不给用户弹选择网络的框。
    private func scheduleRetry() {
        if networkKind() == 0 {
            setPanel(title: "等待网络连接",
                     detail: "设备当前没有可用网络（飞行模式、信号弱或流量已关）。\n连上网后会自动连接，无需手动选择。",
                     showActions: false)
            return
        }
        if retryAttempt >= Const.maxRetries {
            showFinalPanel()
            return
        }
        let delay = Const.retryDelays[min(retryAttempt, Const.retryDelays.count - 1)]
        retryAttempt += 1
        setPanel(title: "正在重新连接服务器",
                 detail: "网络：\(networkLabel())\n第 \(retryAttempt)/\(Const.maxRetries) 次自动重试，"
                    + "\(Int(delay)) 秒后开始。",
                 showActions: false)
        if let splash = splash, !splashHidden {
            splash.statusLabel.text = "正在重试（\(retryAttempt)/\(Const.maxRetries)）…"
        }
        cancelRetry()
        let work = DispatchWorkItem { [weak self] in
            self?.autoConnect()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelRetry() {
        retryWork?.cancel()
        retryWork = nil
    }

    private func networkKind() -> Int {
        guard let path = monitor?.currentPath, path.status == .satisfied else { return 0 }
        if path.usesInterfaceType(.wifi) { return 1 }
        if path.usesInterfaceType(.cellular) { return 2 }
        return 3
    }

    private func networkLabel() -> String {
        switch networkKind() {
        case 1: return "WiFi"
        case 2: return "移动数据"
        case 3: return "其他网络"
        default: return "无网络"
        }
    }

    private func setPanel(title: String, detail: String, showActions: Bool) {
        panelTitle.text = title
        panelDetail.text = detail
        panelActions.isHidden = !showActions
        panel.isHidden = false
        progressView.isHidden = true
        hideSplash()
    }

    private func showFinalPanel() {
        var tried = ""
        for item in attempted {
            tried += (tried.isEmpty ? "" : "\n") + item
        }
        var detail = "当前网络：\(networkLabel())\n已尝试：\n\(tried.isEmpty ? activeURL : tried)"
        if retryAttempt > 0 { detail += "\n已自动重试 \(retryAttempt) 次仍未连通。" }
        switch lastErrorCode {
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid:
            detail += "\n\n服务器证书不受信任：请在 iPhone「设置 → 通用 → 关于本机 → 证书信任设置」"
                + "里信任服务器证书，或让管理员把服务端换成受信任的 HTTPS 证书。"
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            detail += "\n\n设备当前网络不通，请确认已连上可用网络。"
        case NSURLErrorTimedOut:
            detail += "\n\n连接超时：服务器可能未开机或当前网络访问不到外网地址。"
        default:
            detail += "\n\n请确认服务器已开机、设备能正常上网；当前版本统一走外网地址。"
        }
        setPanel(title: "连不上服务器", detail: detail, showActions: true)
    }

    // MARK: - 网络切换与前后台

    private func startNetworkMonitor() {
        monitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            let signature = "\(path.status)-\(path.usesInterfaceType(.wifi))-\(path.usesInterfaceType(.cellular))"
            DispatchQueue.main.async {
                guard signature != self.lastPathSignature else { return }
                let first = self.lastPathSignature.isEmpty
                self.lastPathSignature = signature
                guard !first, path.status == .satisfied else { return }
                self.handleNetworkSwitch()
            }
        }
        monitor.start(queue: DispatchQueue(label: "cloud.inventory.network"))
        self.monitor = monitor
    }

    /// 切网后：页面正常就只做后台静默探测（不刷掉正在填的表单），不通再自动重连。
    private func handleNetworkSwitch() {
        cancelRetry()
        retryAttempt = 0
        networkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.attempted.removeAll()
            if self.pageLoaded && self.panel.isHidden {
                self.silentProbe()
            } else {
                self.autoConnect()
            }
        }
        networkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func silentProbe() {
        // 节流：短时间内反复切网（地铁、电梯）不重复打探测请求，减少耗电与流量
        if let last = lastSilentProbe, Date().timeIntervalSince(last) < Const.silentProbeInterval {
            return
        }
        lastSilentProbe = Date()
        let list = candidates()
        probeToken += 1
        let token = probeToken
        probeCandidates(list, token: token) { [weak self] hit in
            guard let self = self, hit == nil else { return }
            self.attempted.removeAll()
            self.scheduleRetry()
        }
    }

    @objc private func appDidEnterBackground() {
        // 进后台不再做任何探测/重试，避免后台唤醒耗电；回前台重新建立监听
        cancelRetry()
        networkWork?.cancel()
        monitor?.cancel()
        monitor = nil
        splash?.spinner.stopAnimating()
    }

    @objc private func appWillEnterForeground() {
        startNetworkMonitor()
        lastSilentProbe = nil
        applyLockIfNeeded()
        if !pageLoaded || !panel.isHidden {
            if retryAttempt == 0 { autoConnect() }
        } else {
            silentProbe()
        }
    }

    // MARK: - 品牌与版本

    private func brandFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Const.brandFile)
    }

    private func loadCachedBrand() {
        if let name = defaults.string(forKey: Const.brandNameKey), !name.isEmpty {
            splash?.nameLabel.text = name
        }
        if let sub = defaults.string(forKey: Const.brandSubKey), !sub.isEmpty {
            splash?.subLabel.text = sub
            splash?.subLabel.isHidden = false
        }
        guard let file = brandFileURL(),
              let data = try? Data(contentsOf: file),
              let image = UIImage(data: data) else { return }
        splash?.logoView.image = image
    }

    /// 品牌信息与版本号合并成一次请求，并做 5 分钟缓存：重连时不再重复下载 base64 logo。
    private func fetchPublicConfig(base: String, force: Bool) {
        if !force, let cache = configCache, let stamp = lastConfigFetch,
           Date().timeIntervalSince(stamp) < Const.configTTL {
            applyPublicConfig(cache)
            return
        }
        guard let url = URL(string: base + "/api/system/public") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        request.cachePolicy = .reloadIgnoringLocalCacheData
        prober.session.dataTask(with: request) { [weak self] data, _, _ in
            guard let self = self else { return }
            var config = PublicConfig()
            if let data = data,
               let object = try? JSONSerialization.jsonObject(with: data),
               let root = object as? [String: Any] {
                config.name = (root["brand_name"] as? String) ?? ""
                config.sub = (root["brand_sub"] as? String) ?? ""
                if let logo = root["brand_logo"] as? String, let comma = logo.firstIndex(of: ",") {
                    config.logo = Data(base64Encoded: String(logo[logo.index(after: comma)...]))
                }
                for key in ["ios_version", "ios_latest_version", "app_ios_version"] {
                    if let raw = root[key] {
                        let value = (raw as? String) ?? ((raw as? NSNumber)?.stringValue ?? "")
                        if !value.isEmpty { config.iosVersion = value; break }
                    }
                }
            }
            DispatchQueue.main.async {
                self.configCache = config
                self.lastConfigFetch = Date()
                self.applyPublicConfig(config)
            }
        }.resume()
    }

    private func applyPublicConfig(_ config: PublicConfig) {
        if let data = config.logo, let file = brandFileURL() {
            try? data.write(to: file)
        }
        if !config.name.isEmpty { defaults.set(config.name, forKey: Const.brandNameKey) }
        if !config.sub.isEmpty { defaults.set(config.sub, forKey: Const.brandSubKey) }
        if let splash = splash, !splashHidden {
            if !config.name.isEmpty { splash.nameLabel.text = config.name }
            if !config.sub.isEmpty {
                splash.subLabel.text = config.sub
                splash.subLabel.isHidden = false
            }
            if let data = config.logo, let image = UIImage(data: data) {
                splash.logoView.image = image
            }
        }
        guard !config.iosVersion.isEmpty, let local = localVersion,
              isRemoteNewer(config.iosVersion, than: local) else { return }
        let shown = defaults.string(forKey: Const.versionNoticeKey) ?? ""
        if shown != config.iosVersion {
            defaults.set(config.iosVersion, forKey: Const.versionNoticeKey)
            pendingVersionNotice = config.iosVersion
            flushVersionNotice()
        }
    }

    private func isRemoteNewer(_ remote: String, than local: String) -> Bool {
        let remoteParts = remote.split(separator: ".").compactMap { Int($0) }
        let localParts = local.split(separator: ".").compactMap { Int($0) }
        guard !remoteParts.isEmpty else { return false }
        for index in 0..<max(remoteParts.count, localParts.count) {
            let left = index < remoteParts.count ? remoteParts[index] : 0
            let right = index < localParts.count ? localParts[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    private func flushVersionNotice() {
        guard splashHidden, let version = pendingVersionNotice,
              presentedViewController == nil else { return }
        pendingVersionNotice = nil
        let alert = UIAlertController(
            title: "发现新版本 \(version)",
            message: "当前安装的是 \(localVersion ?? "-")（build \(localBuild ?? "-")）。"
                + "iOS 版不支持应用内自动更新，请获取新包后重新签名安装。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    private func applyTheme(dark: Bool) {
        darkTheme = dark
        let barColor = dark ? Const.navy : UIColor.white
        topBar.backgroundColor = barColor
        let textColor = dark ? UIColor.white : UIColor(hex: "0F172A")
        titleLabel.textColor = textColor
        backButton.setTitleColor(textColor, for: .normal)
        menuButton.setTitleColor(textColor, for: .normal)
        webView.backgroundColor = dark ? UIColor(hex: "141414") : .white
        UIView.animate(withDuration: 0.2) { self.view.backgroundColor = barColor }
        setNeedsStatusBarAppearanceUpdate()
    }

    // MARK: - 菜单

    @objc private func showMenu(_ sender: UIView) {
        let sheet = UIAlertController(title: "更多操作", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "重新加载页面", style: .default) { [weak self] _ in
            self?.reloadPage()
        })
        sheet.addAction(UIAlertAction(title: "服务器地址", style: .default) { [weak self] _ in
            self?.showServerSettings()
        })
        sheet.addAction(UIAlertAction(title: "导出 PDF 分享", style: .default) { [weak self] _ in
            self?.exportPDF()
        })
        let faceTitle = defaults.bool(forKey: Const.faceIDKey) ? "关闭面容解锁" : "开启面容解锁"
        sheet.addAction(UIAlertAction(title: faceTitle, style: .default) { [weak self] _ in
            self?.toggleFaceLock()
        })
        sheet.addAction(UIAlertAction(title: "清除缓存与登录状态", style: .destructive) { [weak self] _ in
            self?.clearCacheAndReload()
        })
        sheet.addAction(UIAlertAction(title: "关于", style: .default) { [weak self] _ in
            self?.showAbout()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = sender
            popover.sourceRect = sender.bounds
            popover.permittedArrowDirections = [.up, .down]
        }
        present(sheet, animated: true)
    }

    @objc private func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
        refreshControl.endRefreshing()
    }

    @objc private func onPullRefresh() {
        if !panel.isHidden {
            retryAttempt = 0
            autoConnect()
            refreshControl.endRefreshing()
        } else {
            webView.reload()
        }
    }

    @objc private func onRefreshTapped() {
        reloadPage()
    }

    @objc private func reloadPage() {
        if !panel.isHidden {
            retryAttempt = 0
            autoConnect()
        } else {
            webView.reload()
        }
    }

    @objc private func onRetryTap() {
        retryAttempt = 0
        autoConnect()
    }

    @objc private func longPressTitle() {
        showServerSettings()
    }

    @objc private func showServerSettings() {
        let current = normalize(activeURL.isEmpty ? Const.defaultServer : activeURL)
        let alert = UIAlertController(
            title: "服务器地址",
            message: "只填写外网地址，例如 \(Const.defaultServer)。",
            preferredStyle: .alert)
        alert.addTextField { field in
            field.text = current
            field.placeholder = Const.defaultServer
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "恢复默认", style: .default) { [weak self] _ in
            guard let self = self else { return }
            self.defaults.set(Const.defaultServer, forKey: Const.serverKey)
            self.retryAttempt = 0
            self.loadServer(Const.defaultServer)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let raw = alert?.textFields?.first?.text ?? ""
            let value = self.normalize(raw)
            guard let url = URL(string: value), url.host != nil else {
                self.showSimpleAlert("地址格式不正确", "例如 \(Const.defaultServer)")
                return
            }
            if self.isPrivate(value) {
                self.showSimpleAlert("请填写外网地址", "内网/局域网地址已停用，统一走外网连接。")
                return
            }
            self.defaults.set(value, forKey: Const.serverKey)
            self.retryAttempt = 0
            self.loadServer(value)
        })
        present(alert, animated: true)
    }

    private func showSimpleAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    private func showAbout() {
        let version = localVersion ?? "-"
        let build = localBuild ?? "-"
        let server = activeURL.isEmpty ? Const.defaultServer : activeURL
        showSimpleAlert("关于云端库存",
                        "版本 \(version)（build \(build)）\n服务器：\(server)\n\n"
                            + "由 GitHub Actions 编译的未签名包，安装前需自行签名。")
    }

    private func clearCacheAndReload() {
        refreshControl.endRefreshing()
        let store = WKWebsiteDataStore.default()
        store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: Date(timeIntervalSince1970: 0)
        ) { [weak self] in
            URLCache.shared.removeAllCachedResponses()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.configCache = nil
                self.lastConfigFetch = nil
                self.retryAttempt = 0
                self.autoConnect()
            }
        }
    }

    // MARK: - 生物识别门禁

    @objc private func unlockTapped() {
        authenticate()
    }

    private func toggleFaceLock() {
        if defaults.bool(forKey: Const.faceIDKey) {
            defaults.set(false, forKey: Const.faceIDKey)
            lockView?.isHidden = true
            showSimpleAlert("已关闭面容解锁", "下次进入不再要求验证。")
            return
        }
        let context = LAContext()
        context.localizedFallbackTitle = "使用密码"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            showSimpleAlert("无法开启", "这台设备没有可用的面容、指纹或密码验证。")
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "开启面容解锁，保护库存数据") { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self = self, ok else { return }
                self.defaults.set(true, forKey: Const.faceIDKey)
                self.lastUnlockedAt = Date()
                self.showSimpleAlert("已开启面容解锁", "再次进入 App 需要面容验证。")
            }
        }
    }

    private func applyLockIfNeeded() {
        guard defaults.bool(forKey: Const.faceIDKey), let lock = lockView else { return }
        let elapsed = Date().timeIntervalSince(lastUnlockedAt ?? Date(timeIntervalSince1970: 0))
        guard elapsed > Const.relockInterval else { return }
        lock.isHidden = false
        authenticate()
    }

    private func authenticate() {
        guard !authenticating else { return }
        let context = LAContext()
        context.localizedFallbackTitle = "使用密码"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            lockView?.isHidden = true
            return
        }
        authenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "解锁云端库存") { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.authenticating = false
                guard ok else { return }
                self.lastUnlockedAt = Date()
                self.lockView?.isHidden = true
            }
        }
    }

    // MARK: - 打印与 PDF

    private func printHTML(_ html: String) {
        let formatter = UIMarkupTextPrintFormatter(markupText: html)
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = "云端库存"
        info.outputType = .general
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printFormatter = formatter
        controller.present(from: view.bounds, in: view, animated: true, completionHandler: nil)
    }

    private func exportPDF() {
        guard webView != nil, pageLoaded else {
            showSimpleAlert("暂时无法导出", "页面还没加载完成，稍后再试。")
            return
        }
        let config = WKPDFConfiguration()
        webView.createPDF(configuration: config) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let data):
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyyMMdd-HHmm"
                let name = "云端库存-\(formatter.string(from: Date())).pdf"
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                do {
                    try data.write(to: url)
                } catch {
                    self.showSimpleAlert("导出失败", error.localizedDescription)
                    return
                }
                let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                if let popover = activity.popoverPresentationController {
                    popover.sourceView = self.view
                    popover.sourceRect = CGRect(
                        x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0)
                    popover.permittedArrowDirections = []
                }
                self.present(activity, animated: true)
            case .failure(let error):
                self.showSimpleAlert("导出失败", error.localizedDescription)
            }
        }
    }

    // MARK: - 缩放锁定

    /// 返回 nil 表示内部滚动视图不允许任何缩放（双指捏合、双击放大一并失效）。
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { nil }

    /// 兜底：网页若通过脚本改过 zoomScale，立即拉回 1.0。
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView.zoomScale != 1.0 { scrollView.zoomScale = 1.0 }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        progressView.isHidden = false
        progressView.progress = 0
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        progressView.progress = 1
        progressView.isHidden = true
        refreshControl.endRefreshing()
        guard let current = webView.url?.absoluteString else { return }
        if !mainFrameFailed, !activeURL.isEmpty, current.hasPrefix(activeURL) {
            pageLoaded = true
            retryAttempt = 0
            cancelRetry()
            panel.isHidden = true
            defaults.set(activeURL, forKey: Const.publicKey)
            hideSplash()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        handleLoadError(error)
    }

    private func handleLoadError(_ error: Error) {
        progressView.isHidden = true
        refreshControl.endRefreshing()
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        pageLoaded = false
        lastErrorCode = nsError.code
        onConnectFailed()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            let host = url.host ?? ""
            let ownHost = URL(string: activeURL)?.host ?? ""
            if !ownHost.isEmpty && host != ownHost {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
            return
        }
        if scheme == "mailto" || scheme == "tel" {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, navigationAction.targetFrame == nil {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in field.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        present(alert, animated: true)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "bridge",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "theme":
            let mode = body["mode"] as? String ?? "light"
            applyTheme(dark: mode == "dark")
        case "print":
            if let html = body["html"] as? String { printHTML(html) }
        default:
            break
        }
    }
}

// MARK: - 弱引用桥接（避免 WKUserContentController 与控制器互相持有造成的泄漏）

private final class WeakBridge: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - 健康探测会话（自签证书也能判定服务器是否在线，避免把证书问题误报成"连不上"）

private final class TrustProbeSession: NSObject, URLSessionDelegate {
    lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition,
                                                  URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

// MARK: - 闪屏

final class SplashView: UIView {
    private let gradientLayer = CAGradientLayer()
    let logoView = UIImageView()
    let nameLabel = UILabel()
    let subLabel = UILabel()
    let statusLabel = UILabel()
    let spinner = UIActivityIndicatorView(style: .medium)
    let versionLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
    }

    private func build() {
        backgroundColor = UIColor(hex: "0B1424")
        gradientLayer.colors = [
            UIColor(hex: "0B1424").cgColor,
            UIColor(hex: "14335C").cgColor,
            UIColor(hex: "091120").cgColor,
        ]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0)
        gradientLayer.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(gradientLayer)

        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .white
        card.layer.cornerRadius = 26
        card.layer.cornerCurve = .continuous
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.28
        card.layer.shadowRadius = 18
        card.layer.shadowOffset = CGSize(width: 0, height: 12)
        addSubview(card)

        logoView.translatesAutoresizingMaskIntoConstraints = false
        logoView.contentMode = .scaleAspectFit
        logoView.clipsToBounds = true
        logoView.layer.cornerRadius = 18
        logoView.image = UIImage(systemName: "shippingbox.fill")
        logoView.tintColor = UIColor(hex: "CBD5E1")

        let column = UIStackView(arrangedSubviews: [logoView, nameLabel, subLabel])
        column.translatesAutoresizingMaskIntoConstraints = false
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 10
        card.addSubview(column)

        nameLabel.text = "云端库存"
        nameLabel.font = .boldSystemFont(ofSize: 20)
        nameLabel.textColor = UIColor(hex: "0F172A")
        nameLabel.textAlignment = .center

        subLabel.text = "材料库存与供应商对账"
        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = UIColor(hex: "64748B")
        subLabel.textAlignment = .center
        subLabel.isHidden = true

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.startAnimating()
        addSubview(spinner)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "正在连接服务器…"
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = UIColor(hex: "7E9DC4")
        statusLabel.textAlignment = .center
        addSubview(statusLabel)

        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        versionLabel.text = "v1.0.0"
        versionLabel.font = .systemFont(ofSize: 11)
        versionLabel.textColor = UIColor(hex: "5B6B85")
        versionLabel.textAlignment = .center
        addSubview(versionLabel)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -40),
            card.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.64),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 320),

            column.topAnchor.constraint(equalTo: card.topAnchor, constant: 22),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -22),

            logoView.widthAnchor.constraint(equalToConstant: 88),
            logoView.heightAnchor.constraint(equalToConstant: 88),

            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 26),

            statusLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 10),
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),

            versionLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            versionLabel.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -18),
        ])
    }
}

// MARK: - 颜色

extension UIColor {
    convenience init(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: text).scanHexInt64(&value)
        let red = CGFloat((value & 0xFF0000) >> 16) / 255.0
        let green = CGFloat((value & 0x00FF00) >> 8) / 255.0
        let blue = CGFloat(value & 0x0000FF) / 255.0
        self.init(red: red, green: green, blue: blue, alpha: 1.0)
    }
}
