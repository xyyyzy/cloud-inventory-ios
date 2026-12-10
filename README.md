# 云端库存 iOS 壳（1.0.0-ios.20）

WKWebView 套壳工程，行为对齐安卓 app.20：品牌闪屏、只走外网、切网自动重连、明暗主题跟随网页、单据打印委托原生。

业务数据、账号、权限全在服务器上，App 只负责承载与系统集成。

## 一眼看懂的结论

- 工程本身是完整的 Xcode 项目，`CloudInventory.xcodeproj` 可以直接打开。
- **IPA 必须在 macOS + Xcode 上编译**：iOS 的 `.app` 是可执行 Mach-O 二进制，只能由 Apple 工具链生产；Linux/Windows 无法离线产出可安装的 IPA。
- 本工程自带 `make_unsigned_ipa.sh`，在 Mac 上一条命令出未签名 IPA，丢给 Sideloadly / AltStore 自签即可。

## 在 Mac 上出 IPA（推荐路径）

1. 把整个 `ios-app` 目录拷到 Mac（或云 Mac）。
2. 终端执行：

```bash
cd ios-app
chmod +x make_unsigned_ipa.sh
./make_unsigned_ipa.sh
```

3. 得到 `build/云端库存-1.0.0-unsigned.ipa`。
4. 用 Sideloadly（Windows/Mac 均可）或 AltStore 用你的 Apple ID 签名安装。

免费 Apple ID 的签名 **7 天过期**，过期后重签一次即可；开发者账号（99 美元/年）为 1 年。

## 没有 Mac：用 GitHub Actions 出未签名 IPA

工程里已放好 `.github/workflows/build-unsigned-ipa.yml`（macOS 14 跑 `xcodebuild`，不做签名，直接打 Payload 成 IPA）。

1. 在 GitHub 建一个私有仓库，把 `ios-app` 里的内容放到仓库根目录（`.github`、`CloudInventory`、`CloudInventory.xcodeproj` 与仓库同级）。
2. push 后进 Actions，选 **Build unsigned IPA** → Run workflow。
3. 跑完在运行详情底部下载 `CloudInventory-unsigned-ipa`，得到 `CloudInventory-unsigned.ipa`。
4. 这个 IPA 是未签名的，拿爱思助手签（下面第 3 节）。

## 用爱思助手签名安装

爱思助手只做「重签名」——它需要一个已经编译好的 IPA，把原签名换成你自己 Apple ID 的证书。所以顺序是：**先出 IPA（Mac 或 GitHub Actions），再爱思签名**。

1. Windows 装 iTunes（爱思官网有「iTunes 与驱动」一键装），数据线连 iPhone，手机上点「信任此电脑」。
2. 打开爱思助手 →「工具箱」→「IPA 签名」（老版本叫「应用签名」）。
3. 添加 IPA：选 `CloudInventory-unsigned.ipa`。
4. 登录 Apple ID：填你的 Apple ID 和密码，双重认证的验证码会弹到你的其他苹果设备上，输进去。
5. 勾「使用 Apple ID 签名」→ 点「开始签名」，等 1～3 分钟，输出 `CloudInventory-unsigned_sign.ipa`。
   - 若提示 Bundle ID `com.yunduan.inventory` 已被占用，签名面板里把 Bundle ID 改成 `com.你的名字.inventory`。
6. 签名成功后点「安装到设备」（或把签名后的 ipa 拖到「我的设备 → 应用」里安装）。
7. 首次启动会闪退/提示未受信任：手机「设置 → 通用 → VPN与设备管理」→ 找到你的 Apple ID 描述文件 → 信任。
8. iOS 16 以上还要「设置 → 隐私与安全性 → 开发者模式」打开并重启一次。

注意：免费 Apple ID 同一账号最多 3 个自签应用、证书 7 天失效，失效后回到第 6 步重新签名安装即可（数据不丢，App 的 WebView 里没有本地业务数据）。

## 直接 Xcode 跑也行

1. 打开 `CloudInventory.xcodeproj`。
2. Signing & Capabilities 里选自己的 Team；`com.yunduan.inventory` 被占用就改成 `com.你的名字.inventory`。
3. 连上 iPhone → Run。首次运行到「设置 → 通用 → VPN与设备管理」信任证书。
4. iOS 16+ 还需要在「设置 → 隐私与安全性 → 开发者模式」打开开关并重启手机。

## 和安卓端对齐了什么

- **服务器**：内置 `https://31845956.xyz:8889`，只走外网；旧的局域网地址会被拒绝，提示「统一走外网连接」。
- **启动**：深色渐变（#0B1424 → #14335C → #091120）+ 白色圆角卡片，Logo / 品牌名 / 副标题从「系统设置 → 界面设置」的 `/api/system/public` 拉取并本地缓存，改完不用重装。
- **自动重连**：连不上时按 1.2 / 2.5 / 5 / 10 / 20 / 30 秒退避重试，最多 6 次；等待态只显示「正在重新连接服务器 · 第 n/6 次」，不弹选择网络。6 次失败才给「立即重试 / 手动输入地址」。
- **无网**：显示「等待网络连接」，等系统网络恢复后自动连。
- **切网**：WiFi ↔ 流量、换 WiFi、换卡都会触发检查；页面已正常时只做后台静默探测，不通才重连，不会刷掉正在填的表单。
- **明暗主题**：网页通过 `AndroidApp.setTheme` 回调，原生同步状态栏、顶栏和 WebView 背景色。
- **打印**：网页的 `AndroidApp.printHtml(html)` 交给 `UIPrintInteractionController` 出系统打印面板（AirPrint / 存 PDF）。
- **文件导入**：`<input type=file>` 走系统文件选择器与相机/相册，CSV 模板可直接选「文件」里的 records-template.csv。

## 已知限制

- 免费签名 7 天有效，到期需重签；无法像安卓那样应用内热更新。
- 纯 WebView 壳上架 App Store 容易触发 4.2（minimum functionality），建议 TestFlight 或自签自用。
- 打印走 UIMarkupTextPrintFormatter，样式与网页打印模板基本一致，但分页控制不如桌面浏览器精确，正式单据建议在电脑上打。
- 当前工程在 Linux 环境生成，未做 Xcode 编译验证；首次打开若提示签名相关错误，按上面第 2 步选择 Team 即可。
